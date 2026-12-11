-- =====================================================================
-- The Hub Coworking: checks for the business-question answers
--
-- Runs sql/04_business_questions.sql (default inputs) and asserts each
-- answer against values worked out by hand from data/*.csv. Then adds
-- test rows to prove the tricky cases: a room nobody booked, a member
-- with no invoices, and a booking outside available hours.
--
-- Everything runs in a transaction that is ROLLED BACK. Run from the
-- repository root on a freshly seeded database (sql/build.sql):
--   psql -h localhost -U postgres -d hub_coworking -v ON_ERROR_STOP=1 -f sql/tests/query_checks.sql
-- =====================================================================

\set ON_ERROR_STOP on
\set QUIET on

BEGIN;
SET LOCAL client_min_messages = notice;

-- The answers, exactly as submitted (their output is shown here too).
\ir ../04_business_questions.sql

\pset tuples_only on
\pset format unaligned

CREATE FUNCTION pg_temp.check(p_label text, p_actual anyelement, p_expected anyelement)
RETURNS void LANGUAGE plpgsql AS $$
BEGIN
    IF p_actual IS DISTINCT FROM p_expected THEN
        RAISE EXCEPTION 'FAIL  %: expected %, got %', p_label, p_expected, p_actual;
    END IF;
    RAISE NOTICE 'PASS  % (= %)', p_label, p_actual;
END;
$$;

\echo ''
\echo '--- Answers match the hand-computed values -------------------------'

SELECT pg_temp.check('C01 Q1: Room A 6/160 = 3.75%, Room B 14/160 = 8.75%',
    (SELECT string_agg(room || ':' || booked_hours || '/' || available_hours || '=' || utilisation_pct, ', ' ORDER BY room)
     FROM q1_room_utilisation),
    'Room A:6/160=3.75, Room B:14/160=8.75'::text);

SELECT pg_temp.check('C02 Q2: Jan | Feb | total for all 8 members, highest first',
    (SELECT string_agg(member || ':' || previous_month_ghs::int || '|' || month_ghs::int || '|' || total_ghs::int, ', ')
     FROM q2_member_revenue),
    'Bright Asare:2000|2000|4000, Efua:2000|2000|4000, Linda Owusu:900|900|1800, Nii Armah:900|900|1800, Tunde Bello:900|900|1800, Zainab Musah:900|300|1200, Kojo Anane:300|300|600, Naa Dedei:300|300|600'::text);

SELECT pg_temp.check('C03 Q2: grand total equals every January and February invoice (8200 + 7600)',
    (SELECT sum(total_ghs) FROM q2_member_revenue), 15800.00::numeric);

SELECT pg_temp.check('C04 Q3: 7 members under their allowance, Efua included with 0 hours',
    (SELECT string_agg(member || ':' || booked_room_hours || '/' || included_room_hours, ', ')
     FROM q3_under_used_plans),
    'Efua:0/30, Bright Asare:4/30, Tunde Bello:1/10, Nii Armah:3/10, Linda Owusu:5/10, Zainab Musah:1/4, Kojo Anane:2/4'::text);

SELECT pg_temp.check('C05 Q3: Naa (4 of 4 hours used) is not listed',
    (SELECT count(*) FROM q3_under_used_plans WHERE member = 'Naa Dedei'), 0::bigint);

SELECT pg_temp.check('C15 Q3 also shows desk and all hours (room/desk/all), for both readings of "hours"',
    (SELECT string_agg(member || ':' || booked_room_hours || '/' || booked_desk_hours || '/' || booked_all_hours, ', ')
     FROM q3_under_used_plans),
    'Efua:0/0/0, Bright Asare:4/2/6, Tunde Bello:1/0/1, Nii Armah:3/6/9, Linda Owusu:5/2/7, Zainab Musah:1/5/6, Kojo Anane:2/3/5'::text);

SELECT pg_temp.check('C06 Q4: January RESIDENT 900, February FLEX 300 after the 2025-02-01 change',
    (SELECT string_agg(invoice_no || ' ' || issued_on || ' ' || status || ' ' || plan_on_issue_date || ' from ' || plan_held_from
                       || ' until ' || coalesce(plan_held_until::text, 'now') || ' fee ' || monthly_fee || ' amount ' || amount
                       || ' change ' || coalesce(change_from_previous::text, '-'), ' / ' ORDER BY billing_month)
     FROM q4_invoice_reconstruction),
    'INV-003 2025-01-31 PAID RESIDENT from 2024-12-01 until 2025-02-01 fee 900.00 amount 900.00 change - / INV-004 2025-02-28 ISSUED FLEX from 2025-02-01 until now fee 300.00 amount 300.00 change -600.00'::text);

SELECT pg_temp.check('C07 Q5: Bright on 2025-01-10 was on RESIDENT (2024-12-01 until 2025-01-15)',
    (SELECT plan || ' ' || held_from || ' ' || held_until FROM q5_plan_on_date),
    'RESIDENT 2024-12-01 2025-01-15'::text);

\echo ''
\echo '--- Tricky cases, with test rows (rolled back) ---------------------'

-- Changes to bookings are audited, so name the actor for this transaction.
SELECT set_config('app.user', 'system:query-checks', true) \gset

INSERT INTO hub.resource (name, resource_type) VALUES ('Test Room Z', 'ROOM');

SELECT pg_temp.check('C08 Q1 lists a room nobody booked, at 0 hours and 0%',
    (SELECT booked_hours || '/' || available_hours || '=' || utilisation_pct FROM q1_room_utilisation WHERE room = 'Test Room Z'),
    '0/160=0.00'::text);

SELECT pg_temp.check('C09 Q1 still lists Room A and Room B alongside it',
    (SELECT count(*) FROM q1_room_utilisation), 3::bigint);

-- A Saturday booking is outside the available hours, so it must not count.
INSERT INTO hub.booking (member_id, resource_id, booked_during)
SELECT m.member_id, r.resource_id, tsrange('2025-02-22 10:00', '2025-02-22 12:00')
FROM hub.member m, hub.resource r
WHERE m.email = 'nii@armahdigital.com' AND r.name = 'Room A';

SELECT pg_temp.check('C10 Q1 ignores hours booked outside weekdays 09:00-17:00 (Room A stays 6)',
    (SELECT booked_hours FROM q1_room_utilisation WHERE room = 'Room A'), 6::bigint);

SELECT pg_temp.check('C11 Q3 does count that Saturday booking towards Nii''s used hours (3 + 2 = 5)',
    (SELECT booked_room_hours FROM q3_under_used_plans WHERE member = 'Nii Armah'), 5);

INSERT INTO hub.member (first_name, last_name, email, joined_on)
VALUES ('Test', 'Newcomer', 'newcomer@test.example', '2025-02-15');

SELECT pg_temp.check('C12 Q2 lists a member with no invoices, at 0',
    (SELECT previous_month_ghs || '|' || month_ghs || '|' || total_ghs FROM q2_member_revenue WHERE email = 'newcomer@test.example'),
    '0|0|0'::text);

-- Tunde leaves on 10 February: his plan period closes then (A-29), so he
-- holds no plan at month end and is not "paying for" anything in Q3.
UPDATE hub.member SET left_on = '2025-02-10' WHERE email = 'tunde@bellologistics.com';

SELECT pg_temp.check('C13 Q3 leaves out a member who left during the month',
    (SELECT count(*) FROM q3_under_used_plans WHERE member = 'Tunde Bello'), 0::bigint);

SELECT pg_temp.check('C14 his plan history is kept up to 9 Feb, with no plan from 10 Feb',
    (SELECT count(*) FROM hub.member_plan mp JOIN hub.member m USING (member_id)
      WHERE m.email = 'tunde@bellologistics.com' AND mp.valid_during @> date '2025-02-09')
    || '|' ||
    (SELECT count(*) FROM hub.member_plan mp JOIN hub.member m USING (member_id)
      WHERE m.email = 'tunde@bellologistics.com' AND mp.valid_during @> date '2025-02-10'),
    '1|0'::text);

\echo ''
\echo '--- All query checks passed; rolling back test rows ----------------'

ROLLBACK;
