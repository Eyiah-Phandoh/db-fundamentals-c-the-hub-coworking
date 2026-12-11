-- =====================================================================
-- The Hub Coworking: audit trail tests
--
-- Proves that every change to a booking or a price is recorded with who
-- and when, that a change without a valid actor is refused, and that
-- the audit log cannot be rewritten.
--
-- Works on an empty or a seeded database: every statement touches only
-- the test's own rows, and only audit entries written during this run
-- are counted.
--
-- Runs in one transaction that is ROLLED BACK. Run after
-- sql/01_schema.sql and sql/02_audit.sql:
--   psql -h localhost -U postgres -d hub_coworking -v ON_ERROR_STOP=1 -f sql/tests/audit_tests.sql
-- =====================================================================

\set ON_ERROR_STOP on
\set QUIET on
\pset tuples_only on
\pset format unaligned

BEGIN;
SET LOCAL search_path = hub, public;
SET LOCAL client_min_messages = notice;

-- ---------------------------------------------------------------------
-- Test helpers (temporary)
-- ---------------------------------------------------------------------

CREATE FUNCTION pg_temp.expect_error(p_label text, p_sql text, p_state text, p_constraint text DEFAULT NULL)
RETURNS void LANGUAGE plpgsql AS $$
DECLARE
    v_state       text;
    v_constraint  text;
    v_message     text;
BEGIN
    BEGIN
        EXECUTE p_sql;
    EXCEPTION WHEN OTHERS THEN
        GET STACKED DIAGNOSTICS v_state = RETURNED_SQLSTATE,
                                v_constraint = CONSTRAINT_NAME,
                                v_message = MESSAGE_TEXT;
        IF v_state <> p_state OR (p_constraint IS NOT NULL AND v_constraint IS DISTINCT FROM p_constraint) THEN
            RAISE EXCEPTION 'FAIL  %: expected % / %, got % / % (%)',
                            p_label, p_state, coalesce(p_constraint, '-'), v_state, coalesce(v_constraint, '-'), v_message;
        END IF;
        RAISE NOTICE 'PASS  % [% %]', p_label, v_state, v_message;
        RETURN;
    END;
    RAISE EXCEPTION 'FAIL  %: statement was accepted but should have been refused', p_label;
END;
$$;

CREATE FUNCTION pg_temp.expect_ok(p_label text, p_sql text)
RETURNS void LANGUAGE plpgsql AS $$
BEGIN
    EXECUTE p_sql;
    RAISE NOTICE 'PASS  %', p_label;
EXCEPTION WHEN OTHERS THEN
    RAISE EXCEPTION 'FAIL  %: % (%)', p_label, SQLERRM, SQLSTATE;
END;
$$;

CREATE FUNCTION pg_temp.expect_true(p_label text, p_condition boolean)
RETURNS void LANGUAGE plpgsql AS $$
BEGIN
    IF p_condition IS NOT TRUE THEN
        RAISE EXCEPTION 'FAIL  %: condition was not true', p_label;
    END IF;
    RAISE NOTICE 'PASS  %', p_label;
END;
$$;

-- Set the actor for the rest of this transaction ('' clears it).
CREATE FUNCTION pg_temp.act_as(p_actor text) RETURNS void LANGUAGE plpgsql AS
    $$ BEGIN PERFORM set_config('app.user', p_actor, true); END $$;

CREATE FUNCTION pg_temp.audit_count() RETURNS bigint LANGUAGE sql AS
    $$ SELECT count(*) FROM hub.audit_log $$;

-- The most recent audit entry.
CREATE FUNCTION pg_temp.last_audit() RETURNS hub.audit_log LANGUAGE sql AS
    $$ SELECT * FROM hub.audit_log ORDER BY audit_id DESC LIMIT 1 $$;

-- Test-scoped lookups.
CREATE FUNCTION pg_temp.tp() RETURNS integer LANGUAGE sql AS
    $$ SELECT plan_id FROM hub.plan WHERE code = 'T_PHYS' $$;
CREATE FUNCTION pg_temp.tb() RETURNS integer LANGUAGE sql AS
    $$ SELECT b.booking_id FROM hub.booking b JOIN hub.member m USING (member_id) WHERE m.email = 'ama@test.example' $$;

CREATE FUNCTION pg_temp.m(p_email text) RETURNS integer LANGUAGE sql AS
    $$ SELECT member_id FROM hub.member WHERE email = p_email $$;
CREATE FUNCTION pg_temp.r(p_name text) RETURNS integer LANGUAGE sql AS
    $$ SELECT resource_id FROM hub.resource WHERE name = p_name $$;
CREATE FUNCTION pg_temp.s() RETURNS integer LANGUAGE sql AS
    $$ SELECT staff_id FROM hub.staff WHERE display_name = 'Test Manager' $$;

-- ---------------------------------------------------------------------
-- Fixture data (rolled back at the end)
-- ---------------------------------------------------------------------

-- Audit entries before the tests start: later counts are relative to this.
CREATE TEMP TABLE baseline ON COMMIT DROP AS SELECT coalesce(max(audit_id), 0) AS audit_id FROM hub.audit_log;

SELECT pg_temp.act_as('system:audit-tests');

INSERT INTO staff (display_name, role) VALUES ('Test Manager', 'MANAGER');
INSERT INTO plan (code, name) VALUES ('T_PHYS', 'Test physical plan');
INSERT INTO plan_feature (plan_id, feature_code)
SELECT plan_id, f FROM plan, unnest(ARRAY['DESK_ACCESS', 'ROOM_ACCESS']) f WHERE code = 'T_PHYS';
INSERT INTO plan_price (plan_id, monthly_fee, included_room_hours, extra_room_hour_fee, valid_during, set_by_staff_id)
SELECT plan_id, 500, 5, 50, daterange('2025-01-01', NULL), pg_temp.s() FROM plan WHERE code = 'T_PHYS';
INSERT INTO member (first_name, last_name, email, joined_on) VALUES ('Ama', 'Tester', 'ama@test.example', '2025-01-01');
INSERT INTO member_plan (member_id, plan_id, valid_during, recorded_by_staff_id)
SELECT pg_temp.m('ama@test.example'), plan_id, daterange('2025-01-01', NULL), pg_temp.s() FROM plan WHERE code = 'T_PHYS';
INSERT INTO resource (name, resource_type) VALUES ('Test Room', 'ROOM');

\echo '--- Changes are recorded with who and when ---------------------------'

SELECT pg_temp.act_as('Test Manager');

SELECT pg_temp.expect_ok('A01 staff member creates a booking',
    $q$ INSERT INTO hub.booking (member_id, resource_id, booked_during)
        VALUES (pg_temp.m('ama@test.example'), pg_temp.r('Test Room'), tsrange('2025-02-03 10:00', '2025-02-03 11:00')) $q$);

SELECT pg_temp.expect_true('A02 the INSERT is logged: table, key, actor, new row, no old row, time',
    (SELECT a.table_name = 'booking'
        AND a.action = 'INSERT'
        AND a.changed_by = 'Test Manager'
        AND a.old_row IS NULL
        AND a.row_pk = pg_temp.tb()::text
        AND a.new_row ->> 'booked_during' = '["2025-02-03 10:00:00","2025-02-03 11:00:00")'
        AND a.changed_at IS NOT NULL
     FROM pg_temp.last_audit() a));

SELECT pg_temp.expect_ok('A03 the booking is moved an hour later',
    $q$ UPDATE hub.booking SET booked_during = tsrange('2025-02-03 11:00', '2025-02-03 12:00') WHERE booking_id = pg_temp.tb() $q$);

SELECT pg_temp.expect_true('A04 the UPDATE is logged with the old and the new time',
    (SELECT a.action = 'UPDATE'
        AND a.old_row ->> 'booked_during' = '["2025-02-03 10:00:00","2025-02-03 11:00:00")'
        AND a.new_row ->> 'booked_during' = '["2025-02-03 11:00:00","2025-02-03 12:00:00")'
     FROM pg_temp.last_audit() a));

DO $$
DECLARE v_before bigint := pg_temp.audit_count();
BEGIN
    UPDATE hub.booking SET booked_during = booked_during WHERE booking_id = pg_temp.tb();  -- touches the row, changes nothing
    PERFORM pg_temp.expect_true('A05 an UPDATE that changes nothing is not logged', pg_temp.audit_count() = v_before);
END;
$$;

SELECT pg_temp.expect_ok('A06 a price is changed by staff',
    $q$ UPDATE hub.plan_price SET monthly_fee = 550 WHERE plan_id = pg_temp.tp() $q$);

SELECT pg_temp.expect_true('A07 the price change is logged with old fee 500 and new fee 550',
    (SELECT a.table_name = 'plan_price'
        AND a.action = 'UPDATE'
        AND a.changed_by = 'Test Manager'
        AND (a.old_row ->> 'monthly_fee')::numeric = 500
        AND (a.new_row ->> 'monthly_fee')::numeric = 550
     FROM pg_temp.last_audit() a));

SELECT pg_temp.expect_ok('A08 the booking is deleted',
    $q$ DELETE FROM hub.booking WHERE booking_id = pg_temp.tb() $q$);

SELECT pg_temp.expect_true('A09 the DELETE is logged with the old row and no new row',
    (SELECT a.action = 'DELETE' AND a.old_row IS NOT NULL AND a.new_row IS NULL
     FROM pg_temp.last_audit() a));

\echo '--- No change without a valid actor -----------------------------------'

SELECT pg_temp.act_as('');

SELECT pg_temp.expect_error('A10 a booking with no app.user set is refused',
    $q$ INSERT INTO hub.booking (member_id, resource_id, booked_during)
        VALUES (pg_temp.m('ama@test.example'), pg_temp.r('Test Room'), tsrange('2025-02-04 10:00', '2025-02-04 11:00')) $q$,
    '42501');

SELECT pg_temp.expect_true('A11 ...and the refused booking was not saved',
    pg_temp.tb() IS NULL);

SELECT pg_temp.act_as('Manger');

SELECT pg_temp.expect_error('A12 a misspelled staff name ("Manger") is refused',
    $q$ UPDATE hub.plan_price SET monthly_fee = 600 WHERE plan_id = pg_temp.tp() $q$,
    '42501');

SELECT pg_temp.act_as('system:');

SELECT pg_temp.expect_error('A13 "system:" with no job name is refused',
    $q$ UPDATE hub.plan_price SET monthly_fee = 600 WHERE plan_id = pg_temp.tp() $q$,
    '42501');

SELECT pg_temp.act_as('system:seed');

SELECT pg_temp.expect_ok('A14 an automated job named "system:seed" is accepted',
    $q$ INSERT INTO hub.booking (member_id, resource_id, booked_during)
        VALUES (pg_temp.m('ama@test.example'), pg_temp.r('Test Room'), tsrange('2025-02-05 10:00', '2025-02-05 11:00')) $q$);

SELECT pg_temp.expect_true('A15 ...and it is logged as "system:seed"',
    (SELECT changed_by = 'system:seed' FROM pg_temp.last_audit()));

SELECT pg_temp.act_as('');

SELECT pg_temp.expect_ok('A16 tables that are not audited (member) need no actor',
    $q$ UPDATE hub.member SET last_name = 'Renamed' WHERE email = 'ama@test.example' $q$);

\echo '--- Refused changes leave no trace ------------------------------------'

SELECT pg_temp.act_as('Test Manager');

DO $$
DECLARE v_before bigint := pg_temp.audit_count();
BEGIN
    PERFORM pg_temp.expect_error('A17 double booking is refused',
        $q$ INSERT INTO hub.booking (member_id, resource_id, booked_during)
            VALUES (pg_temp.m('ama@test.example'), pg_temp.r('Test Room'), tsrange('2025-02-05 10:00', '2025-02-05 11:00')) $q$,
        '23P01', 'booking_no_double_booking');
    PERFORM pg_temp.expect_true('A18 ...and wrote no audit entry', pg_temp.audit_count() = v_before);
END;
$$;

\echo '--- The audit log is append-only --------------------------------------'

SELECT pg_temp.expect_error('A19 editing an audit entry is refused',
    $q$ UPDATE hub.audit_log SET changed_by = 'Someone else' $q$,
    '42501');

SELECT pg_temp.expect_error('A20 deleting an audit entry is refused',
    $q$ DELETE FROM hub.audit_log $q$,
    '42501');

SELECT pg_temp.expect_error('A21 truncating the audit log is refused',
    $q$ TRUNCATE hub.audit_log $q$,
    '42501');

SELECT pg_temp.expect_true('A22 the trail is intact: 6 entries (2 price + 4 booking changes)',
    (SELECT count(*) = 6
        AND count(*) FILTER (WHERE table_name = 'plan_price') = 2
        AND count(*) FILTER (WHERE table_name = 'booking') = 4
     FROM hub.audit_log WHERE audit_id > (SELECT audit_id FROM baseline)));

\echo '--- All audit tests passed; rolling back test data -------------------'

ROLLBACK;
