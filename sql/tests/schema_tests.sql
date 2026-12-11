-- =====================================================================
-- The Hub Coworking: schema constraint tests
--
-- Proves that the rules in MODEL.md section 5 are enforced by the
-- database. Each negative test attempts a forbidden change and passes
-- only if PostgreSQL refuses it with the expected SQLSTATE and
-- constraint name. Positive tests prove that legitimate changes still
-- work.
--
-- Everything runs in one transaction that is ROLLED BACK, so the tests
-- leave no data behind. Run after sql/01_schema.sql:
--   psql -h localhost -U postgres -d hub_coworking -v ON_ERROR_STOP=1 -f sql/tests/schema_tests.sql
-- Any failing test raises an exception and stops the run.
-- =====================================================================

\set ON_ERROR_STOP on
\set QUIET on
\pset tuples_only on
\pset format unaligned

BEGIN;
SET LOCAL search_path = hub, public;
SET LOCAL client_min_messages = notice;
-- Actor for audited tables (sql/02_audit.sql), for this transaction only.
DO $$ BEGIN PERFORM set_config('app.user', 'system:schema-tests', true); END $$;

-- ---------------------------------------------------------------------
-- Test helpers (temporary, dropped with the session)
-- ---------------------------------------------------------------------

-- Passes if p_sql fails with SQLSTATE p_state (and constraint p_constraint, if given).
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
        RAISE NOTICE 'PASS  % [% %]', p_label, v_state, coalesce(v_constraint, '');
        RETURN;
    END;
    RAISE EXCEPTION 'FAIL  %: statement was accepted but should have been refused', p_label;
END;
$$;

-- Passes if p_sql succeeds.
CREATE FUNCTION pg_temp.expect_ok(p_label text, p_sql text)
RETURNS void LANGUAGE plpgsql AS $$
BEGIN
    EXECUTE p_sql;
    RAISE NOTICE 'PASS  %', p_label;
EXCEPTION WHEN OTHERS THEN
    RAISE EXCEPTION 'FAIL  %: % (%)', p_label, SQLERRM, SQLSTATE;
END;
$$;

-- Passes if p_condition is true.
CREATE FUNCTION pg_temp.expect_true(p_label text, p_condition boolean)
RETURNS void LANGUAGE plpgsql AS $$
BEGIN
    IF p_condition IS NOT TRUE THEN
        RAISE EXCEPTION 'FAIL  %: condition was not true', p_label;
    END IF;
    RAISE NOTICE 'PASS  %', p_label;
END;
$$;

-- Lookups by natural key, so test SQL stays readable.
CREATE FUNCTION pg_temp.m(p_email text) RETURNS integer LANGUAGE sql AS
    $$ SELECT member_id FROM hub.member WHERE email = p_email $$;
CREATE FUNCTION pg_temp.r(p_name text) RETURNS integer LANGUAGE sql AS
    $$ SELECT resource_id FROM hub.resource WHERE name = p_name $$;
CREATE FUNCTION pg_temp.pp(p_code text) RETURNS integer LANGUAGE sql AS
    $$ SELECT pp.plan_price_id FROM hub.plan_price pp JOIN hub.plan p USING (plan_id) WHERE p.code = p_code $$;
CREATE FUNCTION pg_temp.s() RETURNS integer LANGUAGE sql AS
    $$ SELECT staff_id FROM hub.staff WHERE display_name = 'Test Manager' $$;

-- ---------------------------------------------------------------------
-- Fixture data (test-only; rolled back at the end)
-- ---------------------------------------------------------------------

INSERT INTO staff (display_name, role) VALUES ('Test Manager', 'MANAGER');
INSERT INTO company (name) VALUES ('Test Co');

INSERT INTO plan (code, name) VALUES ('T_PHYS', 'Test physical plan'), ('T_VIRT', 'Test virtual office');
INSERT INTO plan_feature (plan_id, feature_code)
SELECT plan_id, f FROM plan, unnest(ARRAY['DESK_ACCESS', 'ROOM_ACCESS']) f WHERE code = 'T_PHYS'
UNION ALL
SELECT plan_id, f FROM plan, unnest(ARRAY['BUSINESS_ADDRESS', 'MAIL_HANDLING']) f WHERE code = 'T_VIRT';

INSERT INTO plan_price (plan_id, monthly_fee, included_room_hours, extra_room_hour_fee, valid_during, set_by_staff_id)
SELECT plan_id, 500, 5, 50, daterange('2025-01-01', NULL), pg_temp.s() FROM plan WHERE code = 'T_PHYS'
UNION ALL
SELECT plan_id, 150, 0, 80, daterange('2025-01-01', NULL), pg_temp.s() FROM plan WHERE code = 'T_VIRT';

INSERT INTO member (first_name, last_name, email, company_id, joined_on) VALUES
    ('Ama',  'Physical', 'ama@test.example',  NULL, '2025-01-01'),
    ('Kofi', 'Virtual',  'kofi@test.example', NULL, '2025-01-01'),
    ('Esi',  'Notes',    'esi@test.example',  NULL, '2025-01-01');

INSERT INTO member_plan (member_id, plan_id, valid_during, recorded_by_staff_id)
SELECT pg_temp.m('ama@test.example'),  plan_id, daterange('2025-01-01', NULL), pg_temp.s() FROM plan WHERE code = 'T_PHYS'
UNION ALL
SELECT pg_temp.m('kofi@test.example'), plan_id, daterange('2025-01-01', NULL), pg_temp.s() FROM plan WHERE code = 'T_VIRT';

INSERT INTO resource (name, resource_type) VALUES ('Test Room', 'ROOM'), ('Test Desk', 'DESK');

INSERT INTO booking (member_id, resource_id, booked_during)
VALUES (pg_temp.m('ama@test.example'), pg_temp.r('Test Room'), tsrange('2025-02-03 11:00', '2025-02-03 12:00'));

\echo '--- Double booking (the business rule) -------------------------------'

SELECT pg_temp.expect_error('T01 same resource, same hour is refused',
    $q$ INSERT INTO hub.booking (member_id, resource_id, booked_during)
        VALUES (pg_temp.m('ama@test.example'), pg_temp.r('Test Room'), tsrange('2025-02-03 11:00', '2025-02-03 12:00')) $q$,
    '23P01', 'booking_no_double_booking');

SELECT pg_temp.expect_error('T02 multi-hour booking overlapping an existing hour is refused',
    $q$ INSERT INTO hub.booking (member_id, resource_id, booked_during)
        VALUES (pg_temp.m('ama@test.example'), pg_temp.r('Test Room'), tsrange('2025-02-03 10:00', '2025-02-03 13:00')) $q$,
    '23P01', 'booking_no_double_booking');

SELECT pg_temp.expect_ok('T03 back-to-back bookings (10-11 then 12-13) are allowed',
    $q$ INSERT INTO hub.booking (member_id, resource_id, booked_during) VALUES
        (pg_temp.m('ama@test.example'), pg_temp.r('Test Room'), tsrange('2025-02-03 10:00', '2025-02-03 11:00')),
        (pg_temp.m('ama@test.example'), pg_temp.r('Test Room'), tsrange('2025-02-03 12:00', '2025-02-03 13:00')) $q$);

SELECT pg_temp.expect_ok('T04 same hour on a different resource is allowed',
    $q$ INSERT INTO hub.booking (member_id, resource_id, booked_during)
        VALUES (pg_temp.m('ama@test.example'), pg_temp.r('Test Desk'), tsrange('2025-02-03 11:00', '2025-02-03 12:00')) $q$);

SELECT pg_temp.expect_error('T05 moving a booking onto a taken hour (UPDATE) is refused',
    $q$ UPDATE hub.booking SET booked_during = tsrange('2025-02-03 11:00', '2025-02-03 12:00')
        WHERE resource_id = pg_temp.r('Test Room') AND booked_during = tsrange('2025-02-03 12:00', '2025-02-03 13:00') $q$,
    '23P01', 'booking_no_double_booking');

\echo '--- Whole hours ------------------------------------------------------'

SELECT pg_temp.expect_error('T06 booking not on the hour (10:30-11:30) is refused',
    $q$ INSERT INTO hub.booking (member_id, resource_id, booked_during)
        VALUES (pg_temp.m('ama@test.example'), pg_temp.r('Test Desk'), tsrange('2025-02-04 10:30', '2025-02-04 11:30')) $q$,
    '23514', 'booking_whole_hours_ck');

SELECT pg_temp.expect_error('T07 zero-length (empty) booking is refused',
    $q$ INSERT INTO hub.booking (member_id, resource_id, booked_during)
        VALUES (pg_temp.m('ama@test.example'), pg_temp.r('Test Desk'), tsrange('2025-02-04 10:00', '2025-02-04 10:00')) $q$,
    '23514', 'booking_whole_hours_ck');

SELECT pg_temp.expect_error('T08 inclusive end bound [10:00, 11:00] is refused',
    $q$ INSERT INTO hub.booking (member_id, resource_id, booked_during)
        VALUES (pg_temp.m('ama@test.example'), pg_temp.r('Test Desk'), tsrange('2025-02-04 10:00', '2025-02-04 11:00', '[]')) $q$,
    '23514', 'booking_whole_hours_ck');

SELECT pg_temp.expect_error('T09 open-ended booking is refused',
    $q$ INSERT INTO hub.booking (member_id, resource_id, booked_during)
        VALUES (pg_temp.m('ama@test.example'), pg_temp.r('Test Desk'), tsrange('2025-02-04 10:00', NULL)) $q$,
    '23514', 'booking_whole_hours_ck');

\echo '--- Plan entitlements (virtual office) -------------------------------'

SELECT pg_temp.expect_error('T10 virtual-office member booking a desk is refused',
    $q$ INSERT INTO hub.booking (member_id, resource_id, booked_during)
        VALUES (pg_temp.m('kofi@test.example'), pg_temp.r('Test Desk'), tsrange('2025-02-05 10:00', '2025-02-05 11:00')) $q$,
    '23514', 'booking_requires_feature');

SELECT pg_temp.expect_error('T11 booking on a date with no plan in force is refused',
    $q$ INSERT INTO hub.booking (member_id, resource_id, booked_during)
        VALUES (pg_temp.m('ama@test.example'), pg_temp.r('Test Desk'), tsrange('2024-12-15 10:00', '2024-12-15 11:00')) $q$,
    '23514', 'booking_requires_plan');

SELECT pg_temp.expect_error('T12 member with no plan at all cannot book',
    $q$ INSERT INTO hub.booking (member_id, resource_id, booked_during)
        VALUES (pg_temp.m('esi@test.example'), pg_temp.r('Test Room'), tsrange('2025-02-05 10:00', '2025-02-05 11:00')) $q$,
    '23514', 'booking_requires_plan');

\echo '--- Plan and price history -------------------------------------------'

SELECT pg_temp.expect_error('T13 two plans for one member on the same date is refused',
    $q$ INSERT INTO hub.member_plan (member_id, plan_id, valid_during, recorded_by_staff_id)
        SELECT pg_temp.m('ama@test.example'), plan_id, daterange('2025-03-01', NULL), pg_temp.s()
        FROM hub.plan WHERE code = 'T_VIRT' $q$,
    '23P01', 'member_plan_no_overlap');

SELECT pg_temp.expect_ok('T14 plan change by closing the old period then opening a new one is allowed',
    $q$ UPDATE hub.member_plan SET valid_during = daterange('2025-01-01', '2025-03-01')
        WHERE member_id = pg_temp.m('ama@test.example');
        INSERT INTO hub.member_plan (member_id, plan_id, valid_during, recorded_by_staff_id)
        SELECT pg_temp.m('ama@test.example'), plan_id, daterange('2025-03-01', NULL), pg_temp.s()
        FROM hub.plan WHERE code = 'T_VIRT' $q$);

SELECT pg_temp.expect_true('T15 plan on a date: old plan before the change, new plan after',
    (SELECT p.code FROM hub.member_plan mp JOIN hub.plan p USING (plan_id)
     WHERE mp.member_id = pg_temp.m('ama@test.example') AND mp.valid_during @> date '2025-02-15') = 'T_PHYS'
    AND
    (SELECT p.code FROM hub.member_plan mp JOIN hub.plan p USING (plan_id)
     WHERE mp.member_id = pg_temp.m('ama@test.example') AND mp.valid_during @> date '2025-03-15') = 'T_VIRT');

SELECT pg_temp.expect_error('T16 two prices for one plan on the same date is refused',
    $q$ INSERT INTO hub.plan_price (plan_id, monthly_fee, included_room_hours, extra_room_hour_fee, valid_during, set_by_staff_id)
        SELECT plan_id, 600, 5, 50, daterange('2025-06-01', NULL), pg_temp.s()
        FROM hub.plan WHERE code = 'T_PHYS' $q$,
    '23P01', 'plan_price_no_overlap');

SELECT pg_temp.expect_error('T17 negative monthly fee is refused',
    $q$ INSERT INTO hub.plan_price (plan_id, monthly_fee, included_room_hours, extra_room_hour_fee, valid_during, set_by_staff_id)
        SELECT plan_id, -1, 5, 50, daterange('2030-01-01', NULL), pg_temp.s()
        FROM hub.plan WHERE code = 'T_PHYS' $q$,
    '23514', 'plan_price_fee_ck');

\echo '--- Invoices -----------------------------------------------------------'

SELECT pg_temp.expect_ok('T18 invoice priced at the member''s plan on the issue date is allowed',
    $q$ INSERT INTO hub.invoice (invoice_no, member_id, billing_month, issued_on, plan_price_id, amount)
        VALUES ('T-INV-1', pg_temp.m('ama@test.example'), '2025-01-01', '2025-01-31', pg_temp.pp('T_PHYS'), 500) $q$);

SELECT pg_temp.expect_error('T19 invoice priced at a different plan than the member held is refused',
    $q$ INSERT INTO hub.invoice (invoice_no, member_id, billing_month, issued_on, plan_price_id, amount)
        VALUES ('T-INV-2', pg_temp.m('ama@test.example'), '2025-02-01', '2025-02-28', pg_temp.pp('T_VIRT'), 150) $q$,
    '23514', 'invoice_price_matches_plan');

SELECT pg_temp.expect_error('T20 invoice whose price version is not valid on the issue date is refused',
    $q$ INSERT INTO hub.invoice (invoice_no, member_id, billing_month, issued_on, plan_price_id, amount)
        VALUES ('T-INV-3', pg_temp.m('ama@test.example'), '2024-12-01', '2024-12-31', pg_temp.pp('T_PHYS'), 500) $q$,
    '23514', 'invoice_price_valid_on_issue');

SELECT pg_temp.expect_error('T21 second invoice for the same member and month is refused',
    $q$ INSERT INTO hub.invoice (invoice_no, member_id, billing_month, issued_on, plan_price_id, amount)
        VALUES ('T-INV-4', pg_temp.m('ama@test.example'), '2025-01-01', '2025-01-31', pg_temp.pp('T_PHYS'), 500) $q$,
    '23505', 'invoice_member_month_uk');

SELECT pg_temp.expect_error('T22 billing month that is not the 1st is refused',
    $q$ INSERT INTO hub.invoice (invoice_no, member_id, billing_month, issued_on, plan_price_id, amount)
        VALUES ('T-INV-5', pg_temp.m('ama@test.example'), '2025-02-15', '2025-02-28', pg_temp.pp('T_PHYS'), 500) $q$,
    '23514', 'invoice_billing_month_ck');

SELECT pg_temp.expect_error('T23 unknown invoice status is refused',
    $q$ UPDATE hub.invoice SET status = 'LOST' WHERE invoice_no = 'T-INV-1' $q$,
    '23514', 'invoice_status_ck');

\echo '--- Members ------------------------------------------------------------'

SELECT pg_temp.expect_error('T24 same email in different case is refused (LINDA@ vs linda@)',
    $q$ INSERT INTO hub.member (first_name, email, joined_on) VALUES ('Ama', 'AMA@TEST.EXAMPLE', '2025-01-01') $q$,
    '23505', 'member_email_lower_uk');

SELECT pg_temp.expect_error('T25 malformed email is refused',
    $q$ INSERT INTO hub.member (first_name, email, joined_on) VALUES ('Bad', 'not-an-email', '2025-01-01') $q$,
    '23514', 'member_email_format_ck');

SELECT pg_temp.expect_error('T26 billing to a company without a company is refused',
    $q$ INSERT INTO hub.member (first_name, email, bills_to_company, joined_on) VALUES ('Bill', 'bill@test.example', true, '2025-01-01') $q$,
    '23514', 'member_bills_company_ck');

SELECT pg_temp.expect_error('T27 status cannot be set directly; it is derived from left_on',
    $q$ UPDATE hub.member SET status = 'LEFT' WHERE email = 'esi@test.example' $q$,
    '428C9');  -- generated_always

SELECT pg_temp.expect_error('T28 deleting a member with history (plan, bookings, invoice) is refused',
    $q$ DELETE FROM hub.member WHERE email = 'ama@test.example' $q$,
    '23001');  -- restrict_violation: ON DELETE RESTRICT (first FK hit may be member_plan, booking or invoice)

SELECT pg_temp.expect_error('T29 deleting a resource with bookings is refused',
    $q$ DELETE FROM hub.resource WHERE name = 'Test Room' $q$,
    '23001', 'booking_resource_fk');

SELECT pg_temp.expect_error('T30 supplying a manual id is refused (GENERATED ALWAYS)',
    $q$ INSERT INTO hub.company (company_id, name) VALUES (999, 'Manual Id Co') $q$,
    '428C9');

\echo '--- Notes --------------------------------------------------------------'

SELECT pg_temp.expect_error('T31 note with no subject is refused',
    $q$ INSERT INTO hub.note (body, written_by_staff_id) VALUES ('{"text": "orphan"}', pg_temp.s()) $q$,
    '23514', 'note_exactly_one_subject_ck');

SELECT pg_temp.expect_error('T32 note about both a member and a company is refused',
    $q$ INSERT INTO hub.note (member_id, company_id, body, written_by_staff_id)
        VALUES (pg_temp.m('esi@test.example'), (SELECT company_id FROM hub.company WHERE name = 'Test Co'),
                '{"text": "two subjects"}', pg_temp.s()) $q$,
    '23514', 'note_exactly_one_subject_ck');

SELECT pg_temp.expect_error('T33 note body that is not a JSON object is refused',
    $q$ INSERT INTO hub.note (member_id, body, written_by_staff_id) VALUES (pg_temp.m('esi@test.example'), '["a", "list"]', pg_temp.s()) $q$,
    '23514', 'note_body_object_ck');

SELECT pg_temp.expect_ok('T34 deleting a member with only notes cascades to the notes',
    $q$ INSERT INTO hub.note (member_id, body, written_by_staff_id)
        VALUES (pg_temp.m('esi@test.example'), '{"preference": "window desk"}', pg_temp.s());
        DELETE FROM hub.member WHERE email = 'esi@test.example' $q$);

SELECT pg_temp.expect_true('T35 the deleted member''s notes are gone',
    NOT EXISTS (SELECT 1 FROM hub.note WHERE body ->> 'preference' = 'window desk'));

\echo '--- Resources ----------------------------------------------------------'

SELECT pg_temp.expect_error('T36 unknown resource type is refused',
    $q$ INSERT INTO hub.resource (name, resource_type) VALUES ('Phone Booth', 'BOOTH') $q$,
    '23514', 'resource_type_ck');

\echo '--- Leaving (A-29) ---------------------------------------------------'

-- Lea holds the physical plan from 1 January and has a room booked for
-- 10 March. Ren held two plans, the second from 1 February.
INSERT INTO member (first_name, last_name, email, joined_on) VALUES
    ('Lea', 'Leaver', 'lea@test.example', '2025-01-01'),
    ('Ren', 'Later',  'ren@test.example', '2025-01-01');
INSERT INTO member_plan (member_id, plan_id, valid_during, recorded_by_staff_id)
SELECT pg_temp.m('lea@test.example'), plan_id, daterange('2025-01-01', NULL), pg_temp.s() FROM plan WHERE code = 'T_PHYS'
UNION ALL
SELECT pg_temp.m('ren@test.example'), plan_id, daterange('2025-01-01', '2025-02-01'), pg_temp.s() FROM plan WHERE code = 'T_PHYS'
UNION ALL
SELECT pg_temp.m('ren@test.example'), plan_id, daterange('2025-02-01', NULL), pg_temp.s() FROM plan WHERE code = 'T_VIRT';
INSERT INTO booking (member_id, resource_id, booked_during)
VALUES (pg_temp.m('lea@test.example'), pg_temp.r('Test Room'), tsrange('2025-03-10 09:00', '2025-03-10 10:00'));

SELECT pg_temp.expect_ok('T37 a member leaves by setting left_on (first day no longer a member)',
    $q$ UPDATE hub.member SET left_on = '2025-03-01' WHERE email = 'lea@test.example' $q$);

SELECT pg_temp.expect_true('T38 status is derived as LEFT',
    (SELECT status FROM member WHERE email = 'lea@test.example') = 'LEFT');

SELECT pg_temp.expect_true('T39 leaving closes the open plan period at left_on; history before it is kept',
    (SELECT string_agg(valid_during::text, ',') FROM member_plan WHERE member_id = pg_temp.m('lea@test.example'))
    = '[2025-01-01,2025-03-01)');

SELECT pg_temp.expect_error('T40 a booking on left_on is refused',
    $q$ INSERT INTO hub.booking (member_id, resource_id, booked_during)
        VALUES (pg_temp.m('lea@test.example'), pg_temp.r('Test Room'), tsrange('2025-03-01 09:00', '2025-03-01 10:00')) $q$,
    '23514', 'booking_member_left');

SELECT pg_temp.expect_ok('T41 a booking ending exactly when membership ends is allowed',
    $q$ INSERT INTO hub.booking (member_id, resource_id, booked_during)
        VALUES (pg_temp.m('lea@test.example'), pg_temp.r('Test Desk'), tsrange('2025-02-28 23:00', '2025-03-01 00:00')) $q$);

SELECT pg_temp.expect_true('T42 a booking made before leaving, for after it, is kept for staff to review (A-24)',
    EXISTS (SELECT 1 FROM booking WHERE member_id = pg_temp.m('lea@test.example')
                                    AND booked_during = tsrange('2025-03-10 09:00', '2025-03-10 10:00')));

SELECT pg_temp.expect_error('T43 reopening a plan period past left_on is refused',
    $q$ UPDATE hub.member_plan SET valid_during = daterange('2025-01-01', NULL)
        WHERE member_id = pg_temp.m('lea@test.example') $q$,
    '23514', 'member_plan_within_membership');

SELECT pg_temp.expect_error('T44 leaving before a plan that starts on or after left_on is refused',
    $q$ UPDATE hub.member SET left_on = '2025-02-01' WHERE email = 'ren@test.example' $q$,
    '23514', 'member_plan_within_membership');

SELECT pg_temp.expect_true('T45 a refused leave changes nothing',
    (SELECT status FROM member WHERE email = 'ren@test.example') = 'ACTIVE'
    AND (SELECT count(*) FROM member_plan WHERE member_id = pg_temp.m('ren@test.example') AND upper_inf(valid_during)) = 1);

\echo '--- All tests passed; rolling back test data -------------------------'

ROLLBACK;
