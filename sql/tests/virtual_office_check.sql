-- =====================================================================
-- The Hub Coworking: the virtual-office change, without a rebuild
--
-- The brief's coming change: a virtual-office membership (business
-- address and mail handling, no desk). This script launches it with
-- ordinary INSERTs and UPDATEs only (no CREATE, ALTER or DROP) and proves
-- the existing rules apply to it unchanged (MODEL.md A-11, A-12).
-- The schema's shape is compared before and after. Everything is
-- ROLLED BACK.
--
-- Run from the repository root after sql/build.sql:
--   psql -h localhost -U postgres -d hub_coworking -v ON_ERROR_STOP=1 -f sql/tests/virtual_office_check.sql
-- =====================================================================

\set ON_ERROR_STOP on
\set QUIET on
\pset tuples_only on
\pset format unaligned

BEGIN;
SET LOCAL client_min_messages = notice;
SET LOCAL search_path = hub, public;
DO $$ BEGIN PERFORM set_config('app.user', 'Manager', true); END $$;

CREATE FUNCTION pg_temp.check(p_label text, p_actual anyelement, p_expected anyelement)
RETURNS void LANGUAGE plpgsql AS $$
BEGIN
    IF p_actual IS DISTINCT FROM p_expected THEN
        RAISE EXCEPTION 'FAIL  %: expected %, got %', p_label, p_expected, p_actual;
    END IF;
    RAISE NOTICE 'PASS  % (= %)', p_label, p_actual;
END;
$$;

-- Runs a statement that must be refused, and returns the rule that refused it.
CREATE FUNCTION pg_temp.refused_by(p_sql text) RETURNS text LANGUAGE plpgsql AS $$
DECLARE
    v_constraint text;
BEGIN
    EXECUTE p_sql;
    RETURN 'ACCEPTED';
EXCEPTION WHEN OTHERS THEN
    GET STACKED DIAGNOSTICS v_constraint = CONSTRAINT_NAME;
    RETURN coalesce(nullif(v_constraint, ''), SQLSTATE);
END;
$$;

-- The schema's shape: tables, columns, constraints, triggers and indexes in hub.
CREATE FUNCTION pg_temp.schema_shape() RETURNS text LANGUAGE sql AS $$
    SELECT (SELECT count(*) FROM information_schema.tables  WHERE table_schema = 'hub') || ' tables, '
        || (SELECT count(*) FROM information_schema.columns WHERE table_schema = 'hub') || ' columns, '
        || (SELECT count(*) FROM pg_constraint c JOIN pg_namespace n ON n.oid = c.connamespace WHERE n.nspname = 'hub') || ' constraints, '
        || (SELECT count(*) FROM pg_trigger t JOIN pg_class r ON r.oid = t.tgrelid JOIN pg_namespace n ON n.oid = r.relnamespace
            WHERE n.nspname = 'hub' AND NOT t.tgisinternal) || ' triggers, '
        || (SELECT count(*) FROM pg_indexes WHERE schemaname = 'hub') || ' indexes'
$$;

CREATE TEMP TABLE shape_before AS SELECT pg_temp.schema_shape() AS shape;

\echo '--- Launch the virtual office: rows only ---------------------------'

-- 1. The product: a plan whose features are address and mail, nothing physical.
INSERT INTO plan (code, name) VALUES ('VIRTUAL', 'Virtual Office');
INSERT INTO plan_feature (plan_id, feature_code)
SELECT plan_id, f FROM plan, unnest(ARRAY['BUSINESS_ADDRESS', 'MAIL_HANDLING']) AS f WHERE code = 'VIRTUAL';

-- 2. Its price from 1 March 2025 (audited, like any price change).
INSERT INTO plan_price (plan_id, monthly_fee, included_room_hours, extra_room_hour_fee, valid_during, set_by_staff_id)
SELECT p.plan_id, 150.00, 0, 80.00, daterange('2025-03-01', NULL), s.staff_id
FROM plan p, staff s WHERE p.code = 'VIRTUAL' AND s.display_name = 'Manager';

-- 3. Kojo moves from FLEX to the virtual office on 1 March: his FLEX
--    period is closed and a new period starts. History is kept (F4).
UPDATE member_plan mp SET valid_during = daterange(lower(mp.valid_during), '2025-03-01')
FROM member m WHERE m.member_id = mp.member_id AND m.email = 'kojo.anane@example.com' AND upper_inf(mp.valid_during);
INSERT INTO member_plan (member_id, plan_id, valid_during, recorded_by_staff_id)
SELECT m.member_id, p.plan_id, daterange('2025-03-01', NULL), s.staff_id
FROM member m, plan p, staff s
WHERE m.email = 'kojo.anane@example.com' AND p.code = 'VIRTUAL' AND s.display_name = 'Manager';

SELECT pg_temp.check('V01 Kojo''s plan history: FLEX until March, then VIRTUAL',
    (SELECT string_agg(p.code || ' ' || mp.valid_during, ', ' ORDER BY lower(mp.valid_during))
     FROM member_plan mp JOIN plan p USING (plan_id) JOIN member m USING (member_id)
     WHERE m.email = 'kojo.anane@example.com'),
    'FLEX [2024-12-01,2025-03-01), VIRTUAL [2025-03-01,)'::text);

\echo '--- The existing rules apply to it unchanged -----------------------'

SELECT pg_temp.check('V02 a virtual-office member cannot book a desk',
    pg_temp.refused_by($q$
        INSERT INTO hub.booking (member_id, resource_id, booked_during)
        SELECT m.member_id, r.resource_id, tsrange('2025-03-05 10:00', '2025-03-05 12:00')
        FROM hub.member m, hub.resource r WHERE m.email = 'kojo.anane@example.com' AND r.name = 'Desk 1'$q$),
    'booking_requires_feature'::text);

SELECT pg_temp.check('V03 nor a room, while the plan does not include ROOM_ACCESS',
    pg_temp.refused_by($q$
        INSERT INTO hub.booking (member_id, resource_id, booked_during)
        SELECT m.member_id, r.resource_id, tsrange('2025-03-05 10:00', '2025-03-05 11:00')
        FROM hub.member m, hub.resource r WHERE m.email = 'kojo.anane@example.com' AND r.name = 'Room A'$q$),
    'booking_requires_feature'::text);

SELECT pg_temp.check('V04 his February bookings, made under FLEX, are untouched by the plan change (A-24)',
    (SELECT count(*) FROM booking b JOIN member m USING (member_id) WHERE m.email = 'kojo.anane@example.com'
       AND lower(b.booked_during) < '2025-03-01'),
    (SELECT count(*) FROM booking b JOIN member m USING (member_id) WHERE m.email = 'kojo.anane@example.com'));

-- The Hub decides virtual members may book rooms by the hour (A-11):
-- that business decision is one more row, not a schema change.
INSERT INTO plan_feature (plan_id, feature_code)
SELECT plan_id, 'ROOM_ACCESS' FROM plan WHERE code = 'VIRTUAL';

SELECT pg_temp.check('V05 with ROOM_ACCESS added as a row, the room booking is accepted',
    pg_temp.refused_by($q$
        INSERT INTO hub.booking (member_id, resource_id, booked_during)
        SELECT m.member_id, r.resource_id, tsrange('2025-03-05 10:00', '2025-03-05 11:00')
        FROM hub.member m, hub.resource r WHERE m.email = 'kojo.anane@example.com' AND r.name = 'Room A'$q$),
    'ACCEPTED'::text);

SELECT pg_temp.check('V06 desks are still refused',
    pg_temp.refused_by($q$
        INSERT INTO hub.booking (member_id, resource_id, booked_during)
        SELECT m.member_id, r.resource_id, tsrange('2025-03-06 10:00', '2025-03-06 12:00')
        FROM hub.member m, hub.resource r WHERE m.email = 'kojo.anane@example.com' AND r.name = 'Desk 1'$q$),
    'booking_requires_feature'::text);

\echo '--- Billing and reporting work for it unchanged --------------------'

SELECT pg_temp.check('V07 an invoice priced at FLEX for March is refused: the plan on the issue date is VIRTUAL',
    pg_temp.refused_by($q$
        INSERT INTO hub.invoice (invoice_no, member_id, billing_month, issued_on, plan_price_id, amount)
        SELECT 'INV-TEST-V1', m.member_id, '2025-03-01', '2025-03-31', pp.plan_price_id, 300.00
        FROM hub.member m, hub.plan_price pp JOIN hub.plan p USING (plan_id)
        WHERE m.email = 'kojo.anane@example.com' AND p.code = 'FLEX'$q$),
    'invoice_price_matches_plan'::text);

-- 150.00 fee + 1 room hour over a 0-hour allowance at 80.00 = 230.00
INSERT INTO invoice (invoice_no, member_id, billing_month, issued_on, plan_price_id, amount)
SELECT 'INV-TEST-V2', m.member_id, '2025-03-01', '2025-03-31', pp.plan_price_id, 230.00
FROM member m, plan_price pp JOIN plan p USING (plan_id)
WHERE m.email = 'kojo.anane@example.com' AND p.code = 'VIRTUAL';

SELECT pg_temp.check('V08 the VIRTUAL invoice is accepted and reconciles: 150 + 1 h x 80 = 230',
    (SELECT plan || ' ' || room_hours_booked || 'h ' || expected_amount || ' ' || verdict
     FROM invoice_reconciliation WHERE invoice_no = 'INV-TEST-V2'),
    'VIRTUAL 1h 230.00 OK'::text);

SELECT pg_temp.check('V09 Q5''s query reports the plan on any date: FLEX on 10 Feb, VIRTUAL on 10 Mar',
    (SELECT string_agg(d || ' ' || p.code, ', ' ORDER BY d)
     FROM unnest(ARRAY[DATE '2025-02-10', DATE '2025-03-10']) AS d
     JOIN member m ON m.email = 'kojo.anane@example.com'
     JOIN member_plan mp ON mp.member_id = m.member_id AND mp.valid_during @> d
     JOIN plan p ON p.plan_id = mp.plan_id),
    '2025-02-10 FLEX, 2025-03-10 VIRTUAL'::text);

SELECT pg_temp.check('V10 the price was audited under the staff member who set it',
    (SELECT changed_by || ' ' || action FROM audit_log
     WHERE table_name = 'plan_price' AND new_row ->> 'monthly_fee' = '150.00'),
    'Manager INSERT'::text);

\echo '--- No rebuild ---------------------------------------------------'

SELECT pg_temp.check('V11 the schema''s shape is exactly as before',
    pg_temp.schema_shape(), (SELECT shape FROM shape_before));

\echo '--- Virtual office launched with rows only; rolling back ----------'

ROLLBACK;
