-- =====================================================================
-- The Hub Coworking: evidence for booking_member_period_ix (IMPROVEMENT.md)
--
-- With 45 seeded bookings any plan is instant, so this script generates a
-- realistic volume inside a transaction:
--   200 members on FLEX, 100 desks, 100,000 one-hour bookings over 100 days
--   (each still checked by the access trigger and audited, as in real use)
-- then times two queries WITHOUT the index and WITH it:
--   A. one member's bookings in February 2025  (findByMember, narrowed to a month)
--   B. the whole invoice reconciliation view   (kept to show it does NOT gain:
--      it looks only at the two rooms, which booking_no_double_booking already finds)
-- Everything, the dropped index included, is ROLLED BACK.
--
-- Run from the repository root after sql/build.sql (takes ~a minute):
--   psql -h localhost -U postgres -d hub_coworking -v ON_ERROR_STOP=1 -f sql/perf/booking_member_index.sql
-- =====================================================================

\set ON_ERROR_STOP on
\pset pager off
\timing off

BEGIN;
SET LOCAL search_path = hub, public;
SELECT set_config('app.user', 'system:perf-evidence', true) AS actor \gset

\echo '== Generating 200 members, 100 desks and 100,000 bookings (rolled back at the end)'

INSERT INTO member (first_name, last_name, email, joined_on)
SELECT 'Perf', 'Member ' || n, 'perf-' || n || '@test.example', DATE '2024-11-01'
FROM generate_series(1, 200) AS n;

INSERT INTO member_plan (member_id, plan_id, valid_during, recorded_by_staff_id)
SELECT m.member_id, p.plan_id, daterange('2024-11-01', NULL), s.staff_id
FROM member m, plan p, staff s
WHERE m.email LIKE 'perf-%@test.example' AND p.code = 'FLEX' AND s.display_name = 'Manager';

INSERT INTO resource (name, resource_type)
SELECT 'Perf Desk ' || n, 'DESK' FROM generate_series(1, 100) AS n;

-- Desk d, day k (from 2024-12-01), hour h (08:00-17:00): no two bookings
-- share a desk and hour, so the exclusion constraint is satisfied. The
-- member rotates so each of the 200 members gets ~500 bookings.
INSERT INTO booking (member_id, resource_id, booked_during)
SELECT pm.member_id,
       pd.resource_id,
       tsrange(TIMESTAMP '2024-12-01 08:00' + k * interval '1 day' + h * interval '1 hour',
               TIMESTAMP '2024-12-01 09:00' + k * interval '1 day' + h * interval '1 hour')
FROM (SELECT resource_id, row_number() OVER (ORDER BY resource_id) - 1 AS d
      FROM resource WHERE name LIKE 'Perf Desk %') pd
CROSS JOIN generate_series(0, 99) AS k
CROSS JOIN generate_series(0, 9)  AS h
JOIN (SELECT member_id, row_number() OVER (ORDER BY member_id) - 1 AS n
      FROM member WHERE email LIKE 'perf-%@test.example') pm
  ON pm.n = (pd.d * 7 + k * 3 + h) % 200;

SELECT count(*) AS bookings_now FROM booking;

-- The member queried in A: the first generated member.
SELECT member_id AS perf_member FROM member WHERE email = 'perf-1@test.example' \gset

\echo ''
\echo '========== WITHOUT booking_member_period_ix =========='
DROP INDEX booking_member_period_ix;
ANALYZE booking;

-- Each query runs once to warm the cache, then once under EXPLAIN ANALYZE.
SELECT count(*) AS warm_a FROM booking WHERE member_id = :perf_member AND booked_during && tsrange('2025-02-01', '2025-03-01') \gset
\echo '-- A. one member''s bookings in February 2025'
EXPLAIN (ANALYZE, BUFFERS, COSTS OFF)
SELECT * FROM booking WHERE member_id = :perf_member AND booked_during && tsrange('2025-02-01', '2025-03-01');

SELECT count(*) AS warm_b FROM invoice_reconciliation \gset
\echo '-- B. the whole invoice reconciliation view'
EXPLAIN (ANALYZE, BUFFERS, COSTS OFF)
SELECT * FROM invoice_reconciliation;

\echo ''
\echo '========== WITH booking_member_period_ix =========='
CREATE INDEX booking_member_period_ix ON booking USING gist (member_id, booked_during);
ANALYZE booking;

SELECT count(*) AS warm_a FROM booking WHERE member_id = :perf_member AND booked_during && tsrange('2025-02-01', '2025-03-01') \gset
\echo '-- A. one member''s bookings in February 2025'
EXPLAIN (ANALYZE, BUFFERS, COSTS OFF)
SELECT * FROM booking WHERE member_id = :perf_member AND booked_during && tsrange('2025-02-01', '2025-03-01');

SELECT count(*) AS warm_b FROM invoice_reconciliation \gset
\echo '-- B. the whole invoice reconciliation view'
EXPLAIN (ANALYZE, BUFFERS, COSTS OFF)
SELECT * FROM invoice_reconciliation;

\echo ''
\echo '== Rolling back: generated rows removed, index restored'
ROLLBACK;
