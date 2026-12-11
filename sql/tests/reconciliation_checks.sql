-- =====================================================================
-- The Hub Coworking: checks for the improvement (sql/05_improvement.sql)
--
-- R01-R04 check the reconciliation on the seed data. R05-R10 change data
-- inside this transaction to prove it catches what it should; R11 checks
-- the planner uses the new index. Everything is ROLLED BACK.
--
-- Run from the repository root after sql/build.sql:
--   psql -h localhost -U postgres -d hub_coworking -v ON_ERROR_STOP=1 -f sql/tests/reconciliation_checks.sql
-- =====================================================================

\set ON_ERROR_STOP on
\set QUIET on
\pset tuples_only on
\pset format unaligned

BEGIN;
SET LOCAL client_min_messages = notice;
SET LOCAL search_path = hub, public;

CREATE FUNCTION pg_temp.check(p_label text, p_actual anyelement, p_expected anyelement)
RETURNS void LANGUAGE plpgsql AS $$
BEGIN
    IF p_actual IS DISTINCT FROM p_expected THEN
        RAISE EXCEPTION 'FAIL  %: expected %, got %', p_label, p_expected, p_actual;
    END IF;
    RAISE NOTICE 'PASS  % (= %)', p_label, p_actual;
END;
$$;

CREATE FUNCTION pg_temp.row_of(p_invoice_no text) RETURNS text LANGUAGE sql AS $$
    SELECT room_hours_booked || 'h, overage ' || overage_hours || 'h, expected ' || expected_amount
           || ', invoiced ' || invoiced_amount || ', diff ' || difference || ', ' || verdict
    FROM invoice_reconciliation WHERE invoice_no = p_invoice_no
$$;

\echo '--- Reconciliation on the seed data --------------------------------'

SELECT pg_temp.check('R01 one reconciliation row per invoice',
    (SELECT count(*) FROM invoice_reconciliation), (SELECT count(*) FROM invoice));

SELECT pg_temp.check('R02 every seeded invoice is OK: no overage was charged or owed (F8)',
    (SELECT string_agg(DISTINCT verdict, ',') || ' x' || count(*) FROM invoice_reconciliation), 'OK x16'::text);

SELECT pg_temp.check('R03 February room hours match Q3 (Nii 3, Zainab 1, Kojo 2, Linda 5, Bright 4, Naa 4, Tunde 1, Efua 0)',
    (SELECT string_agg(member || ':' || room_hours_booked, ', ' ORDER BY member)
     FROM invoice_reconciliation WHERE billing_month = '2025-02-01'),
    'Bright Asare:4, Efua:0, Kojo Anane:2, Linda Owusu:5, Naa Dedei:4, Nii Armah:3, Tunde Bello:1, Zainab Musah:1'::text);

SELECT pg_temp.check('R04 Zainab''s February invoice is checked against FLEX, the plan on its issue date',
    (SELECT plan || ' ' || included_room_hours || 'h ' || monthly_fee FROM invoice_reconciliation WHERE invoice_no = 'INV-004'),
    'FLEX 4h 300.00'::text);

\echo '--- What it catches (test changes, rolled back) --------------------'

DO $$ BEGIN PERFORM set_config('app.user', 'system:reconciliation-checks', true); END $$;

-- Naa (FLEX: 4 included hours, 60.00 per extra hour) has already used 4
-- room hours in February. Two more make 2 hours of overage.
INSERT INTO booking (member_id, resource_id, booked_during)
SELECT m.member_id, r.resource_id, tsrange('2025-02-27 06:00', '2025-02-27 08:00')
FROM member m, resource r
WHERE m.email = 'naa.dedei@example.com' AND r.name = 'Room B';

SELECT pg_temp.check('R05 room hours above the allowance make the invoice a MISMATCH, short by 2 x 60.00',
    pg_temp.row_of('INV-012'),
    '6h, overage 2h, expected 420.00, invoiced 300.00, diff -120.00, MISMATCH'::text);

SELECT pg_temp.check('R06 only that invoice is affected (January and other members stay OK)',
    (SELECT count(*) FROM invoice_reconciliation WHERE verdict = 'MISMATCH'), 1::bigint);

UPDATE invoice SET amount = 420.00 WHERE invoice_no = 'INV-012';

SELECT pg_temp.check('R07 a corrected amount reconciles again',
    pg_temp.row_of('INV-012'),
    '6h, overage 2h, expected 420.00, invoiced 420.00, diff 0.00, OK'::text);

-- Desk hours are not part of the room allowance (A-03).
INSERT INTO booking (member_id, resource_id, booked_during)
SELECT m.member_id, r.resource_id, tsrange('2025-02-27 06:00', '2025-02-27 14:00')
FROM member m, resource r
WHERE m.email = 'kojo.anane@example.com' AND r.name = 'Desk 1';

SELECT pg_temp.check('R08 desk bookings do not count as room hours',
    pg_temp.row_of('INV-006'),
    '2h, overage 0h, expected 300.00, invoiced 300.00, diff 0.00, OK'::text);

-- A booking that crosses midnight into March counts only its February hours.
INSERT INTO booking (member_id, resource_id, booked_during)
SELECT m.member_id, r.resource_id, tsrange('2025-02-28 22:00', '2025-03-01 02:00')
FROM member m, resource r
WHERE m.email = 'tunde@bellologistics.com' AND r.name = 'Room A';

SELECT pg_temp.check('R09 only the part of a booking inside the billing month counts (1 + 2 = 3)',
    (SELECT room_hours_booked FROM invoice_reconciliation WHERE invoice_no = 'INV-014'), 3);

UPDATE invoice SET amount = 950.00 WHERE invoice_no = 'INV-001';

SELECT pg_temp.check('R10 a wrong amount on an otherwise normal invoice is a MISMATCH',
    pg_temp.row_of('INV-001'),
    '0h, overage 0h, expected 900.00, invoiced 950.00, diff 50.00, MISMATCH'::text);

\echo '--- The index ----------------------------------------------------'

SELECT pg_temp.check('R11 booking_member_period_ix exists as a GiST index on (member_id, booked_during)',
    (SELECT am.amname || ' ' || pg_get_indexdef(i.indexrelid, 1, true) || ',' || pg_get_indexdef(i.indexrelid, 2, true)
     FROM pg_index i JOIN pg_class c ON c.oid = i.indexrelid JOIN pg_am am ON am.oid = c.relam
     WHERE c.relname = 'booking_member_period_ix'),
    'gist member_id,booked_during'::text);

-- With 45 rows the planner rightly prefers a sequential scan, so it is
-- switched off here to see which index it would choose; the timing
-- evidence on realistic volume is in sql/perf/booking_member_index.sql.
SET LOCAL enable_seqscan = off;
CREATE FUNCTION pg_temp.plan_uses(p_sql text, p_index text) RETURNS boolean LANGUAGE plpgsql AS $$
DECLARE
    v_line text;
BEGIN
    FOR v_line IN EXECUTE 'EXPLAIN ' || p_sql LOOP
        IF v_line LIKE '%' || p_index || '%' THEN
            RETURN true;
        END IF;
    END LOOP;
    RETURN false;
END;
$$;

SELECT pg_temp.check('R12 a member-and-month lookup is answered by booking_member_period_ix',
    pg_temp.plan_uses($q$SELECT * FROM hub.booking
                         WHERE member_id = 6 AND booked_during && tsrange('2025-02-01', '2025-03-01')$q$,
                      'booking_member_period_ix'),
    true);

\echo '--- All reconciliation checks passed; rolling back -----------------'

ROLLBACK;
