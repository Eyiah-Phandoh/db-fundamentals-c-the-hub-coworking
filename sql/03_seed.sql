-- =====================================================================
-- The Hub Coworking: seed data from the CSV exports
--
-- Loads data/*.csv unchanged into the `staging` schema, then cleans and
-- transforms them into the `hub` schema. Every cleaning rule is a
-- finding (F#) or decision (A-##) in MODEL.md.
--
-- Expects a freshly built hub schema (01_schema.sql + 02_audit.sql).
-- Run from the REPOSITORY ROOT (the \copy paths are relative to it),
-- normally via sql/build.sql:
--   psql -h localhost -U postgres -d hub_coworking -v ON_ERROR_STOP=1 -f sql/build.sql
-- =====================================================================

\set ON_ERROR_STOP on

BEGIN;

-- Every audited change in this script is attributed to the seed job (A-25).
SELECT set_config('app.user', 'system:seed', true) AS actor \gset

DO $$
BEGIN
    IF EXISTS (SELECT 1 FROM hub.member) OR EXISTS (SELECT 1 FROM hub.booking) THEN
        RAISE EXCEPTION 'hub already contains data: rebuild with sql/build.sql instead of re-running the seed';
    END IF;
END;
$$;

-- ---------------------------------------------------------------------
-- 1. Staging: the exports exactly as given (all text, nothing cleaned)
-- ---------------------------------------------------------------------

DROP SCHEMA IF EXISTS staging CASCADE;
CREATE SCHEMA staging;
COMMENT ON SCHEMA staging IS 'Raw CSV exports as loaded, plus seed rejections. Rebuilt by every seed run';

CREATE TABLE staging.plans (
    plan                 text,
    monthly_fee_ghs      text,
    included_room_hours  text,
    extra_room_hour_ghs  text
);

CREATE TABLE staging.plan_changes (
    member_email  text,
    old_plan      text,
    new_plan      text,
    changed_on    text,
    changed_by    text
);

CREATE TABLE staging.invoices (
    invoice_no    text,
    member_email  text,
    month         text,
    amount_ghs    text,
    status        text
);

CREATE TABLE staging.bookings (
    booking_id     text,
    member_name    text,
    company        text,
    member_email   text,
    current_plan   text,
    resource       text,
    resource_type  text,
    hour_starting  text,
    member_notes   text
);

CREATE TABLE staging.rejected_booking (
    booking_id      integer PRIMARY KEY,
    reason          text    NOT NULL,
    conflicts_with  integer,
    detail          text    NOT NULL
);
COMMENT ON TABLE staging.rejected_booking IS 'Source bookings the database refused during the seed (A-02), for the manager to resolve';

\copy staging.plans        FROM 'data/plans.csv'        WITH (FORMAT csv, HEADER true)
\copy staging.plan_changes FROM 'data/plan_changes.csv' WITH (FORMAT csv, HEADER true)
\copy staging.invoices     FROM 'data/invoices.csv'     WITH (FORMAT csv, HEADER true)
\copy staging.bookings     FROM 'data/bookings.csv'     WITH (FORMAT csv, HEADER true)

-- One cleaned row per person, keyed by lower-cased email (F2: Linda's
-- "LINDA@owusuco.com" row is the same member). Name and company are the
-- most frequent non-blank values; "Freelance" means no company (A-14).
CREATE VIEW staging.member_source AS
WITH emails AS (
    SELECT lower(btrim(member_email)) AS email FROM staging.bookings
    UNION SELECT lower(btrim(member_email)) FROM staging.invoices
    UNION SELECT lower(btrim(member_email)) FROM staging.plan_changes
)
SELECT e.email,
       (SELECT mode() WITHIN GROUP (ORDER BY btrim(b.member_name))
          FROM staging.bookings b
         WHERE lower(btrim(b.member_email)) = e.email AND nullif(btrim(b.member_name), '') IS NOT NULL) AS full_name,
       (SELECT mode() WITHIN GROUP (ORDER BY btrim(b.company))
          FROM staging.bookings b
         WHERE lower(btrim(b.member_email)) = e.email
           AND nullif(btrim(b.company), '') IS NOT NULL
           AND btrim(b.company) <> 'Freelance') AS company
FROM emails e;

-- ---------------------------------------------------------------------
-- 2. Reference data
-- ---------------------------------------------------------------------

-- The only identity the data gives for whoever made changes (A-19).
INSERT INTO hub.staff (display_name, role)
SELECT DISTINCT btrim(changed_by), 'MANAGER' FROM staging.plan_changes;

INSERT INTO hub.company (name)
SELECT DISTINCT company FROM staging.member_source WHERE company IS NOT NULL ORDER BY company;

INSERT INTO hub.plan (code, name)
SELECT upper(btrim(plan)), initcap(btrim(plan)) FROM staging.plans ORDER BY monthly_fee_ghs::numeric;

-- Every current plan is a physical membership: desk and room access (A-11).
INSERT INTO hub.plan_feature (plan_id, feature_code)
SELECT p.plan_id, f.feature_code
FROM hub.plan p
CROSS JOIN (VALUES ('DESK_ACCESS'), ('ROOM_ACCESS')) AS f (feature_code);

-- Today's prices, valid from the assumed start of records (A-04, A-10).
INSERT INTO hub.plan_price (plan_id, monthly_fee, included_room_hours, extra_room_hour_fee, valid_during, set_by_staff_id)
SELECT p.plan_id,
       s.monthly_fee_ghs::numeric,
       s.included_room_hours::integer,
       s.extra_room_hour_ghs::numeric,
       daterange('2024-12-01', NULL),
       (SELECT staff_id FROM hub.staff WHERE display_name = 'Manager')
FROM staging.plans s
JOIN hub.plan p ON p.code = upper(btrim(s.plan));

-- The resource inventory as evidenced by the bookings (A-22).
INSERT INTO hub.resource (name, resource_type)
SELECT DISTINCT btrim(resource), upper(btrim(resource_type))
FROM staging.bookings
ORDER BY 1;

-- ---------------------------------------------------------------------
-- 3. Members
-- ---------------------------------------------------------------------

-- Names split at the first space. A member with no recorded name (Efua,
-- F6) gets the first name from her email and no surname (A-05).
-- Everyone joined on the assumed start date (A-04).
INSERT INTO hub.member (first_name, last_name, email, company_id, joined_on)
SELECT coalesce(split_part(ms.full_name, ' ', 1), initcap(split_part(ms.email, '@', 1))),
       nullif(btrim(substr(ms.full_name, length(split_part(ms.full_name, ' ', 1)) + 1)), ''),
       ms.email,
       c.company_id,
       date '2024-12-01'
FROM staging.member_source ms
LEFT JOIN hub.company c ON c.name = ms.company
ORDER BY ms.email;

-- The billing rule hidden in a free-form note, promoted to a column (F9).
UPDATE hub.member m
SET bills_to_company = true
WHERE EXISTS (SELECT 1 FROM staging.bookings b
              WHERE lower(btrim(b.member_email)) = m.email
                AND b.member_notes ILIKE 'Invoice to the company%');

-- ---------------------------------------------------------------------
-- 4. Plan history (F4)
-- ---------------------------------------------------------------------

-- Each member's first plan: the old plan of their earliest logged change
-- if they have one; otherwise the plan whose fee matches their earliest
-- invoice (Efua: STUDIO, A-21). It starts on 2024-12-01 (A-04); every
-- logged change starts a new period, which closes the previous one.
WITH first_plan AS (
    SELECT ms.email,
           coalesce(
               (SELECT upper(btrim(pc.old_plan)) FROM staging.plan_changes pc
                 WHERE lower(btrim(pc.member_email)) = ms.email
                 ORDER BY pc.changed_on::date LIMIT 1),
               (SELECT upper(btrim(sp.plan))
                  FROM staging.invoices i
                  JOIN staging.plans sp ON sp.monthly_fee_ghs::numeric = i.amount_ghs::numeric
                 WHERE lower(btrim(i.member_email)) = ms.email
                 ORDER BY i.month LIMIT 1)
           ) AS plan_code
    FROM staging.member_source ms
),
events AS (
    SELECT email, plan_code, date '2024-12-01' AS starts_on FROM first_plan
    UNION ALL
    SELECT lower(btrim(member_email)), upper(btrim(new_plan)), changed_on::date FROM staging.plan_changes
)
INSERT INTO hub.member_plan (member_id, plan_id, valid_during, recorded_by_staff_id)
SELECT m.member_id,
       p.plan_id,
       daterange(e.starts_on, lead(e.starts_on) OVER (PARTITION BY e.email ORDER BY e.starts_on)),
       (SELECT staff_id FROM hub.staff WHERE display_name = 'Manager')
FROM events e
JOIN hub.member m ON m.email = e.email
JOIN hub.plan p ON p.code = e.plan_code;

-- ---------------------------------------------------------------------
-- 5. Bookings: one at a time, so the database itself refuses a double
--    booking (F1, A-02). The original booking ids are kept.
-- ---------------------------------------------------------------------

DO $$
DECLARE
    b           record;
    v_conflict  integer;
    v_detail    text;
BEGIN
    FOR b IN
        SELECT sb.booking_id::integer AS booking_id,
               m.member_id,
               r.resource_id,
               sb.hour_starting::timestamp AS starts_at
        FROM staging.bookings sb
        JOIN hub.member   m ON m.email = lower(btrim(sb.member_email))
        JOIN hub.resource r ON r.name  = btrim(sb.resource)
        ORDER BY sb.booking_id::integer
    LOOP
        BEGIN
            INSERT INTO hub.booking (booking_id, member_id, resource_id, booked_during)
            OVERRIDING SYSTEM VALUE
            VALUES (b.booking_id, b.member_id, b.resource_id,
                    tsrange(b.starts_at, b.starts_at + interval '1 hour'));
        EXCEPTION WHEN exclusion_violation THEN
            GET STACKED DIAGNOSTICS v_detail = MESSAGE_TEXT;
            SELECT bk.booking_id INTO v_conflict
            FROM hub.booking bk
            WHERE bk.resource_id = b.resource_id
              AND bk.booked_during && tsrange(b.starts_at, b.starts_at + interval '1 hour')
            LIMIT 1;
            INSERT INTO staging.rejected_booking (booking_id, reason, conflicts_with, detail)
            VALUES (b.booking_id, 'double booking (booking_no_double_booking)', v_conflict, v_detail);
            RAISE NOTICE 'Rejected booking %: resource already booked by booking %', b.booking_id, v_conflict;
        END;
    END LOOP;
END;
$$;

-- Keep the sequence ahead of the kept ids: the next new booking is max + 1.
SELECT setval(pg_get_serial_sequence('hub.booking', 'booking_id'), (SELECT max(booking_id) FROM hub.booking)) \gset

-- ---------------------------------------------------------------------
-- 6. Invoices: raised on the last day of the billing month (A-06), at
--    the price of the plan the member held that day (A-08). The invoice
--    trigger checks that consistency for every row (A-23).
-- ---------------------------------------------------------------------

WITH src AS (
    SELECT btrim(i.invoice_no)                                         AS invoice_no,
           m.member_id,
           to_date(i.month, 'YYYY-MM')                                 AS billing_month,
           (to_date(i.month, 'YYYY-MM') + interval '1 month - 1 day')::date AS issued_on,
           i.amount_ghs::numeric                                       AS amount,
           upper(btrim(i.status))                                      AS status
    FROM staging.invoices i
    JOIN hub.member m ON m.email = lower(btrim(i.member_email))
)
INSERT INTO hub.invoice (invoice_no, member_id, billing_month, issued_on, plan_price_id, amount, status)
SELECT s.invoice_no, s.member_id, s.billing_month, s.issued_on, pp.plan_price_id, s.amount, s.status
FROM src s
JOIN hub.member_plan mp ON mp.member_id = s.member_id AND mp.valid_during @> s.issued_on
JOIN hub.plan_price  pp ON pp.plan_id = mp.plan_id    AND pp.valid_during @> s.issued_on
ORDER BY s.invoice_no;

-- ---------------------------------------------------------------------
-- 7. Notes: one per member, verbatim, instead of repeated on every
--    booking (F3, F9, A-09)
-- ---------------------------------------------------------------------

INSERT INTO hub.note (member_id, body, written_by_staff_id)
SELECT DISTINCT
       m.member_id,
       jsonb_build_object('text', btrim(b.member_notes), 'source', 'bookings.csv'),
       (SELECT staff_id FROM hub.staff WHERE display_name = 'Manager')
FROM staging.bookings b
JOIN hub.member m ON m.email = lower(btrim(b.member_email))
WHERE nullif(btrim(b.member_notes), '') IS NOT NULL;

COMMIT;

-- ---------------------------------------------------------------------
-- Summary
-- ---------------------------------------------------------------------

\echo ''
\echo 'Seed loaded:'
SELECT 'members'      AS what, count(*) AS rows FROM hub.member
UNION ALL SELECT 'companies',    count(*) FROM hub.company
UNION ALL SELECT 'plan periods', count(*) FROM hub.member_plan
UNION ALL SELECT 'bookings',     count(*) FROM hub.booking
UNION ALL SELECT 'invoices',     count(*) FROM hub.invoice
UNION ALL SELECT 'notes',        count(*) FROM hub.note
UNION ALL SELECT 'audit entries', count(*) FROM hub.audit_log;

\echo 'Rejected source bookings (for the manager):'
SELECT booking_id, reason, conflicts_with FROM staging.rejected_booking ORDER BY booking_id;
