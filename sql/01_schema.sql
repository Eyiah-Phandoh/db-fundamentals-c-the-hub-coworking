-- =====================================================================
-- The Hub Coworking: physical schema (PostgreSQL 17+)
--
-- Builds the `hub` schema from scratch. Safe to re-run: it drops and
-- recreates ONLY the `hub` schema, never `public`.
--
-- Run:  psql -h localhost -U postgres -d hub_coworking -v ON_ERROR_STOP=1 -f sql/01_schema.sql
--
-- Design decisions referenced as A-xx are in MODEL.md (ambiguity log).
-- =====================================================================

\set ON_ERROR_STOP on

BEGIN;

-- btree_gist lets an exclusion constraint combine "=" on an integer
-- column with "&&" (overlaps) on a range column.
CREATE EXTENSION IF NOT EXISTS btree_gist SCHEMA public;

DROP SCHEMA IF EXISTS hub CASCADE;
CREATE SCHEMA hub;
COMMENT ON SCHEMA hub IS 'The Hub Coworking: members, plans, bookings and invoices';

SET LOCAL search_path = hub, public;

-- ---------------------------------------------------------------------
-- Reference entities
-- ---------------------------------------------------------------------

CREATE TABLE staff (
    staff_id      integer GENERATED ALWAYS AS IDENTITY,
    display_name  text    NOT NULL,
    role          text    NOT NULL,
    CONSTRAINT staff_pk                 PRIMARY KEY (staff_id),
    CONSTRAINT staff_display_name_uk    UNIQUE (display_name),
    CONSTRAINT staff_display_name_ck    CHECK (btrim(display_name) <> ''),
    CONSTRAINT staff_role_ck            CHECK (role IN ('MANAGER', 'STAFF'))
);
COMMENT ON TABLE staff IS 'People who record plan changes, set prices and write notes (A-13, A-19)';

CREATE TABLE company (
    company_id  integer GENERATED ALWAYS AS IDENTITY,
    name        text    NOT NULL,
    CONSTRAINT company_pk       PRIMARY KEY (company_id),
    CONSTRAINT company_name_uk  UNIQUE (name),
    CONSTRAINT company_name_ck  CHECK (btrim(name) <> '')
);

CREATE TABLE plan (
    plan_id  integer GENERATED ALWAYS AS IDENTITY,
    code     text    NOT NULL,
    name     text    NOT NULL,
    CONSTRAINT plan_pk       PRIMARY KEY (plan_id),
    CONSTRAINT plan_code_uk  UNIQUE (code),
    CONSTRAINT plan_code_ck  CHECK (code ~ '^[A-Z][A-Z_]*$'),
    CONSTRAINT plan_name_ck  CHECK (btrim(name) <> '')
);
COMMENT ON TABLE plan IS 'A membership product. Prices live in plan_price; entitlements in plan_feature';

CREATE TABLE feature (
    feature_code  text NOT NULL,
    description   text NOT NULL,
    CONSTRAINT feature_pk               PRIMARY KEY (feature_code),
    CONSTRAINT feature_code_ck          CHECK (feature_code ~ '^[A-Z][A-Z_]*$'),
    CONSTRAINT feature_description_ck   CHECK (btrim(description) <> '')
);
COMMENT ON TABLE feature IS 'Entitlements a plan can include. New membership kinds (e.g. virtual office) are new rows, not new columns (A-11)';

CREATE TABLE resource (
    resource_id    integer GENERATED ALWAYS AS IDENTITY,
    name           text    NOT NULL,
    resource_type  text    NOT NULL,
    CONSTRAINT resource_pk       PRIMARY KEY (resource_id),
    CONSTRAINT resource_name_uk  UNIQUE (name),
    CONSTRAINT resource_name_ck  CHECK (btrim(name) <> ''),
    CONSTRAINT resource_type_ck  CHECK (resource_type IN ('ROOM', 'DESK'))
);
COMMENT ON TABLE resource IS 'Bookable rooms and desks (inventory: A-22)';

-- ---------------------------------------------------------------------
-- Core entities
-- ---------------------------------------------------------------------

CREATE TABLE member (
    member_id         integer GENERATED ALWAYS AS IDENTITY,
    first_name        text    NOT NULL,
    last_name         text,
    email             text    NOT NULL,
    company_id        integer,
    bills_to_company  boolean NOT NULL DEFAULT false,
    joined_on         date    NOT NULL,
    left_on           date,
    -- Derived from left_on, never set on its own, so the two cannot
    -- disagree (3NF; A-29).
    status            text    GENERATED ALWAYS AS
                          (CASE WHEN left_on IS NULL THEN 'ACTIVE' ELSE 'LEFT' END) STORED,
    CONSTRAINT member_pk                 PRIMARY KEY (member_id),
    CONSTRAINT member_company_fk         FOREIGN KEY (company_id)
        REFERENCES company (company_id) ON DELETE RESTRICT,
    CONSTRAINT member_first_name_ck      CHECK (btrim(first_name) <> ''),
    CONSTRAINT member_last_name_ck       CHECK (last_name IS NULL OR btrim(last_name) <> ''),
    CONSTRAINT member_email_format_ck    CHECK (email ~ '^[^@[:space:]]+@[^@[:space:]]+\.[^@[:space:]]+$'),
    CONSTRAINT member_bills_company_ck   CHECK (NOT bills_to_company OR company_id IS NOT NULL),
    CONSTRAINT member_left_after_join_ck CHECK (left_on IS NULL OR left_on >= joined_on)
);
-- One identity per email, regardless of case (F2, A-17).
CREATE UNIQUE INDEX member_email_lower_uk ON member (lower(email));
COMMENT ON COLUMN member.company_id IS 'NULL = freelancer, no company (A-14)';
COMMENT ON COLUMN member.bills_to_company IS 'Billing rule promoted out of free-form notes (F9)';
COMMENT ON COLUMN member.left_on IS 'First day no longer a member; half-open like every period here (A-29)';

CREATE TABLE plan_feature (
    plan_id       integer NOT NULL,
    feature_code  text    NOT NULL,
    CONSTRAINT plan_feature_pk          PRIMARY KEY (plan_id, feature_code),
    CONSTRAINT plan_feature_plan_fk     FOREIGN KEY (plan_id)
        REFERENCES plan (plan_id) ON DELETE RESTRICT,
    CONSTRAINT plan_feature_feature_fk  FOREIGN KEY (feature_code)
        REFERENCES feature (feature_code) ON DELETE RESTRICT
);

CREATE TABLE plan_price (
    plan_price_id        integer       GENERATED ALWAYS AS IDENTITY,
    plan_id              integer       NOT NULL,
    monthly_fee          numeric(10,2) NOT NULL,
    included_room_hours  integer       NOT NULL,
    extra_room_hour_fee  numeric(10,2) NOT NULL,
    valid_during         daterange     NOT NULL,
    set_by_staff_id      integer       NOT NULL,
    set_at               timestamp(0)  NOT NULL DEFAULT localtimestamp(0),
    CONSTRAINT plan_price_pk               PRIMARY KEY (plan_price_id),
    CONSTRAINT plan_price_plan_fk          FOREIGN KEY (plan_id)
        REFERENCES plan (plan_id) ON DELETE RESTRICT,
    CONSTRAINT plan_price_staff_fk         FOREIGN KEY (set_by_staff_id)
        REFERENCES staff (staff_id) ON DELETE RESTRICT,
    CONSTRAINT plan_price_fee_ck           CHECK (monthly_fee >= 0),
    CONSTRAINT plan_price_hours_ck         CHECK (included_room_hours >= 0),
    CONSTRAINT plan_price_extra_fee_ck     CHECK (extra_room_hour_fee >= 0),
    CONSTRAINT plan_price_period_ck        CHECK (NOT isempty(valid_during) AND NOT lower_inf(valid_during)),
    -- One price per plan on any date (A-10).
    CONSTRAINT plan_price_no_overlap       EXCLUDE USING gist (plan_id WITH =, valid_during WITH &&)
);
COMMENT ON TABLE plan_price IS 'Versioned plan prices. An old invoice stays explainable after a price change (A-10)';

-- ---------------------------------------------------------------------
-- History and activity
-- ---------------------------------------------------------------------

CREATE TABLE member_plan (
    member_plan_id        integer      GENERATED ALWAYS AS IDENTITY,
    member_id             integer      NOT NULL,
    plan_id               integer      NOT NULL,
    valid_during          daterange    NOT NULL,
    recorded_by_staff_id  integer      NOT NULL,
    recorded_at           timestamp(0) NOT NULL DEFAULT localtimestamp(0),
    CONSTRAINT member_plan_pk            PRIMARY KEY (member_plan_id),
    CONSTRAINT member_plan_member_fk     FOREIGN KEY (member_id)
        REFERENCES member (member_id) ON DELETE RESTRICT,
    CONSTRAINT member_plan_plan_fk       FOREIGN KEY (plan_id)
        REFERENCES plan (plan_id) ON DELETE RESTRICT,
    CONSTRAINT member_plan_staff_fk      FOREIGN KEY (recorded_by_staff_id)
        REFERENCES staff (staff_id) ON DELETE RESTRICT,
    CONSTRAINT member_plan_period_ck     CHECK (NOT isempty(valid_during) AND NOT lower_inf(valid_during)),
    -- One plan per member on any date: the old plan is never lost (F4).
    CONSTRAINT member_plan_no_overlap    EXCLUDE USING gist (member_id WITH =, valid_during WITH &&)
);
COMMENT ON TABLE member_plan IS 'Plan history: one row per period a member held a plan (resolves Member-Plan M:N)';

CREATE TABLE booking (
    booking_id     integer      GENERATED ALWAYS AS IDENTITY,
    member_id      integer      NOT NULL,
    resource_id    integer      NOT NULL,
    booked_during  tsrange      NOT NULL,
    created_at     timestamp(0) NOT NULL DEFAULT localtimestamp(0),
    CONSTRAINT booking_pk            PRIMARY KEY (booking_id),
    CONSTRAINT booking_member_fk     FOREIGN KEY (member_id)
        REFERENCES member (member_id) ON DELETE RESTRICT,
    CONSTRAINT booking_resource_fk   FOREIGN KEY (resource_id)
        REFERENCES resource (resource_id) ON DELETE RESTRICT,
    -- Whole hours, half-open [start, end), non-empty and bounded (A-01).
    CONSTRAINT booking_whole_hours_ck CHECK (
            NOT isempty(booked_during)
        AND NOT lower_inf(booked_during) AND NOT upper_inf(booked_during)
        AND lower_inc(booked_during)     AND NOT upper_inc(booked_during)
        AND lower(booked_during) = date_trunc('hour', lower(booked_during))
        AND upper(booked_during) = date_trunc('hour', upper(booked_during))
    ),
    -- THE business rule: a room or desk can never be booked twice for
    -- the same hour. Any overlap on the same resource is refused (F1).
    CONSTRAINT booking_no_double_booking EXCLUDE USING gist (resource_id WITH =, booked_during WITH &&)
);
COMMENT ON TABLE booking IS 'One row per booking; booked_during is a whole-hour [start, end) range (A-01, A-18)';

CREATE TABLE invoice (
    invoice_id      integer       GENERATED ALWAYS AS IDENTITY,
    invoice_no      text          NOT NULL,
    member_id       integer       NOT NULL,
    billing_month   date          NOT NULL,
    issued_on       date          NOT NULL,
    plan_price_id   integer       NOT NULL,
    amount          numeric(10,2) NOT NULL,
    status          text          NOT NULL DEFAULT 'ISSUED',
    CONSTRAINT invoice_pk                PRIMARY KEY (invoice_id),
    CONSTRAINT invoice_no_uk             UNIQUE (invoice_no),
    CONSTRAINT invoice_member_month_uk   UNIQUE (member_id, billing_month),
    CONSTRAINT invoice_member_fk         FOREIGN KEY (member_id)
        REFERENCES member (member_id) ON DELETE RESTRICT,
    CONSTRAINT invoice_plan_price_fk     FOREIGN KEY (plan_price_id)
        REFERENCES plan_price (plan_price_id) ON DELETE RESTRICT,
    CONSTRAINT invoice_no_ck             CHECK (btrim(invoice_no) <> ''),
    CONSTRAINT invoice_billing_month_ck  CHECK (billing_month = date_trunc('month', billing_month)::date),
    CONSTRAINT invoice_issued_ck         CHECK (issued_on >= billing_month),
    CONSTRAINT invoice_amount_ck         CHECK (amount >= 0),
    CONSTRAINT invoice_status_ck         CHECK (status IN ('ISSUED', 'PAID'))
);
COMMENT ON COLUMN invoice.amount IS 'Amount as issued: a legal fact, deliberately stored (A-08)';
COMMENT ON COLUMN invoice.plan_price_id IS 'Price version the invoice was raised under; plan comes from plan_price.plan_id';

CREATE TABLE note (
    note_id              integer      GENERATED ALWAYS AS IDENTITY,
    member_id            integer,
    company_id           integer,
    body                 jsonb        NOT NULL,
    written_by_staff_id  integer      NOT NULL,
    written_at           timestamp(0) NOT NULL DEFAULT localtimestamp(0),
    CONSTRAINT note_pk                    PRIMARY KEY (note_id),
    CONSTRAINT note_member_fk             FOREIGN KEY (member_id)
        REFERENCES member (member_id) ON DELETE CASCADE,
    CONSTRAINT note_company_fk            FOREIGN KEY (company_id)
        REFERENCES company (company_id) ON DELETE CASCADE,
    CONSTRAINT note_staff_fk              FOREIGN KEY (written_by_staff_id)
        REFERENCES staff (staff_id) ON DELETE RESTRICT,
    CONSTRAINT note_exactly_one_subject_ck CHECK (num_nonnulls(member_id, company_id) = 1),
    CONSTRAINT note_body_object_ck        CHECK (jsonb_typeof(body) = 'object')
);
COMMENT ON TABLE note IS 'Free-form notes about a member or a company, as JSON documents (A-09)';

CREATE TABLE audit_log (
    audit_id    bigint       GENERATED ALWAYS AS IDENTITY,
    table_name  text         NOT NULL,
    row_pk      text         NOT NULL,
    action      text         NOT NULL,
    old_row     jsonb,
    new_row     jsonb,
    changed_by  text         NOT NULL,
    changed_at  timestamp(0) NOT NULL DEFAULT localtimestamp(0),
    CONSTRAINT audit_log_pk         PRIMARY KEY (audit_id),
    CONSTRAINT audit_log_action_ck  CHECK (action IN ('INSERT', 'UPDATE', 'DELETE')),
    CONSTRAINT audit_log_rows_ck    CHECK (
           (action = 'INSERT' AND old_row IS NULL     AND new_row IS NOT NULL)
        OR (action = 'UPDATE' AND old_row IS NOT NULL AND new_row IS NOT NULL)
        OR (action = 'DELETE' AND old_row IS NOT NULL AND new_row IS NULL)
    )
);
COMMENT ON TABLE audit_log IS 'Who changed a booking or price, and when. No FKs: entries outlive the rows they describe (A-16). Filled by triggers (sql/02_audit.sql)';

-- ---------------------------------------------------------------------
-- Rules a constraint cannot express (date-dependent lookups)
-- ---------------------------------------------------------------------

-- A member may book a resource only if the plan in force on the booking
-- date includes the matching feature; no plan on that date = refused
-- (A-12). Checked on booking insert/update only (A-24).
CREATE FUNCTION booking_check_access() RETURNS trigger
LANGUAGE plpgsql
SET search_path = hub, pg_temp
AS $$
DECLARE
    v_resource_type  text;
    v_plan_id        integer;
    v_required       text;
    v_booking_date   date := lower(NEW.booked_during)::date;
    v_left_on        date;
BEGIN
    -- BEFORE triggers run ahead of CHECK constraints. A malformed range
    -- (empty or unbounded start) is left for booking_whole_hours_ck to
    -- report, rather than producing a misleading "no plan" error here.
    IF NEW.booked_during IS NULL OR isempty(NEW.booked_during) OR lower_inf(NEW.booked_during) THEN
        RETURN NEW;
    END IF;

    SELECT r.resource_type INTO v_resource_type
    FROM resource r
    WHERE r.resource_id = NEW.resource_id;

    IF NOT FOUND THEN
        RETURN NEW;  -- unknown resource: booking_resource_fk reports it
    END IF;

    -- A member who has left cannot hold any booked time on or after
    -- left_on, the first day they are no longer a member (A-29).
    SELECT m.left_on INTO v_left_on
    FROM member m
    WHERE m.member_id = NEW.member_id;

    IF v_left_on IS NOT NULL AND upper(NEW.booked_during) > v_left_on THEN
        RAISE EXCEPTION 'Member % left on %, so cannot book %', NEW.member_id, v_left_on, NEW.booked_during
            USING ERRCODE = 'check_violation', CONSTRAINT = 'booking_member_left',
                  TABLE = 'booking', SCHEMA = 'hub';
    END IF;

    SELECT mp.plan_id INTO v_plan_id
    FROM member_plan mp
    WHERE mp.member_id = NEW.member_id
      AND mp.valid_during @> v_booking_date;

    IF NOT FOUND THEN
        RAISE EXCEPTION 'Member % has no plan in force on %, so cannot book', NEW.member_id, v_booking_date
            USING ERRCODE = 'check_violation', CONSTRAINT = 'booking_requires_plan',
                  TABLE = 'booking', SCHEMA = 'hub';
    END IF;

    v_required := CASE v_resource_type WHEN 'DESK' THEN 'DESK_ACCESS' ELSE 'ROOM_ACCESS' END;

    IF NOT EXISTS (SELECT 1 FROM plan_feature pf
                   WHERE pf.plan_id = v_plan_id AND pf.feature_code = v_required) THEN
        RAISE EXCEPTION 'Member %''s plan on % does not include %', NEW.member_id, v_booking_date, v_required
            USING ERRCODE = 'check_violation', CONSTRAINT = 'booking_requires_feature',
                  TABLE = 'booking', SCHEMA = 'hub';
    END IF;

    RETURN NEW;
END;
$$;

CREATE TRIGGER booking_check_access
    BEFORE INSERT OR UPDATE OF member_id, resource_id, booked_during ON booking
    FOR EACH ROW EXECUTE FUNCTION booking_check_access();

-- An invoice's price version must be valid on the issue date and belong
-- to the plan the member held on that date (A-23).
CREATE FUNCTION invoice_check_price() RETURNS trigger
LANGUAGE plpgsql
SET search_path = hub, pg_temp
AS $$
DECLARE
    v_price_plan_id   integer;
    v_price_valid     daterange;
    v_member_plan_id  integer;
BEGIN
    SELECT pp.plan_id, pp.valid_during INTO v_price_plan_id, v_price_valid
    FROM plan_price pp
    WHERE pp.plan_price_id = NEW.plan_price_id;

    IF NOT FOUND THEN
        RETURN NEW;  -- unknown price: invoice_plan_price_fk reports it
    END IF;

    IF NOT v_price_valid @> NEW.issued_on THEN
        RAISE EXCEPTION 'Price version % is not valid on issue date %', NEW.plan_price_id, NEW.issued_on
            USING ERRCODE = 'check_violation', CONSTRAINT = 'invoice_price_valid_on_issue',
                  TABLE = 'invoice', SCHEMA = 'hub';
    END IF;

    SELECT mp.plan_id INTO v_member_plan_id
    FROM member_plan mp
    WHERE mp.member_id = NEW.member_id
      AND mp.valid_during @> NEW.issued_on;

    IF NOT FOUND THEN
        RAISE EXCEPTION 'Member % has no plan in force on issue date %', NEW.member_id, NEW.issued_on
            USING ERRCODE = 'check_violation', CONSTRAINT = 'invoice_requires_plan',
                  TABLE = 'invoice', SCHEMA = 'hub';
    END IF;

    IF v_member_plan_id <> v_price_plan_id THEN
        RAISE EXCEPTION 'Price version % is for plan %, but member % held plan % on %',
                        NEW.plan_price_id, v_price_plan_id, NEW.member_id, v_member_plan_id, NEW.issued_on
            USING ERRCODE = 'check_violation', CONSTRAINT = 'invoice_price_matches_plan',
                  TABLE = 'invoice', SCHEMA = 'hub';
    END IF;

    RETURN NEW;
END;
$$;

CREATE TRIGGER invoice_check_price
    BEFORE INSERT OR UPDATE OF member_id, issued_on, plan_price_id ON invoice
    FOR EACH ROW EXECUTE FUNCTION invoice_check_price();

-- A member holds plans only while they are a member: every plan period
-- must end by left_on (A-29). Two triggers keep this true from both
-- sides: a plan period that runs past left_on is refused, and setting
-- left_on closes the open period at that date. Bookings already made
-- for after left_on are kept for staff to review, not cancelled (A-24).
CREATE FUNCTION member_plan_check_membership() RETURNS trigger
LANGUAGE plpgsql
SET search_path = hub, pg_temp
AS $$
DECLARE
    v_left_on  date;
BEGIN
    SELECT m.left_on INTO v_left_on
    FROM member m
    WHERE m.member_id = NEW.member_id;

    IF v_left_on IS NOT NULL
       AND (upper_inf(NEW.valid_during) OR upper(NEW.valid_during) > v_left_on) THEN
        RAISE EXCEPTION 'Member % left on %, so cannot hold a plan during %', NEW.member_id, v_left_on, NEW.valid_during
            USING ERRCODE = 'check_violation', CONSTRAINT = 'member_plan_within_membership',
                  TABLE = 'member_plan', SCHEMA = 'hub';
    END IF;

    RETURN NEW;
END;
$$;

CREATE TRIGGER member_plan_check_membership
    BEFORE INSERT OR UPDATE OF member_id, valid_during ON member_plan
    FOR EACH ROW EXECUTE FUNCTION member_plan_check_membership();

CREATE FUNCTION member_close_plans_on_leaving() RETURNS trigger
LANGUAGE plpgsql
SET search_path = hub, pg_temp
AS $$
BEGIN
    -- A plan that only starts on or after the leaving date cannot be
    -- shortened into a period; staff must remove it first.
    IF EXISTS (SELECT 1 FROM member_plan mp
               WHERE mp.member_id = NEW.member_id
                 AND lower(mp.valid_during) >= NEW.left_on) THEN
        RAISE EXCEPTION 'Member % has a plan starting on or after %, the leaving date', NEW.member_id, NEW.left_on
            USING ERRCODE = 'check_violation', CONSTRAINT = 'member_plan_within_membership',
                  TABLE = 'member', SCHEMA = 'hub';
    END IF;

    -- Close any period still running on the leaving date. History before
    -- it is untouched (F4).
    UPDATE member_plan mp
       SET valid_during = daterange(lower(mp.valid_during), NEW.left_on)
     WHERE mp.member_id = NEW.member_id
       AND (upper_inf(mp.valid_during) OR upper(mp.valid_during) > NEW.left_on);

    RETURN NULL;
END;
$$;

CREATE TRIGGER member_close_plans_on_leaving
    AFTER INSERT OR UPDATE OF left_on ON member
    FOR EACH ROW WHEN (NEW.left_on IS NOT NULL)
    EXECUTE FUNCTION member_close_plans_on_leaving();

-- ---------------------------------------------------------------------
-- Schema vocabulary: feature codes the triggers depend on
-- ---------------------------------------------------------------------

INSERT INTO feature (feature_code, description) VALUES
    ('DESK_ACCESS',      'Use of a physical desk'),
    ('ROOM_ACCESS',      'Booking meeting rooms by the hour'),
    ('BUSINESS_ADDRESS', 'Use of The Hub as a registered business address'),
    ('MAIL_HANDLING',    'Receiving and handling the member''s mail');

COMMIT;
