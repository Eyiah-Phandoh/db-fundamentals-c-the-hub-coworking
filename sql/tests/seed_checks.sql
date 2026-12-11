-- =====================================================================
-- The Hub Coworking: seed reconciliation checks
--
-- Proves the seeded data matches the CSV exports and the decisions in
-- MODEL.md. Expected values were worked out by hand from data/*.csv.
-- Read-only; runs in a transaction that is rolled back.
--   psql -h localhost -U postgres -d hub_coworking -v ON_ERROR_STOP=1 -f sql/tests/seed_checks.sql
-- =====================================================================

\set ON_ERROR_STOP on
\set QUIET on
\pset tuples_only on
\pset format unaligned

BEGIN;
SET LOCAL search_path = hub, public;
SET LOCAL client_min_messages = notice;

CREATE FUNCTION pg_temp.check(p_label text, p_actual anyelement, p_expected anyelement)
RETURNS void LANGUAGE plpgsql AS $$
BEGIN
    IF p_actual IS DISTINCT FROM p_expected THEN
        RAISE EXCEPTION 'FAIL  %: expected %, got %', p_label, p_expected, p_actual;
    END IF;
    RAISE NOTICE 'PASS  % (= %)', p_label, p_actual;
END;
$$;

-- Plan code a member held on a date.
CREATE FUNCTION pg_temp.plan_on(p_email text, p_day date) RETURNS text LANGUAGE sql AS $$
    SELECT p.code
    FROM hub.member_plan mp
    JOIN hub.member m USING (member_id)
    JOIN hub.plan p ON p.plan_id = mp.plan_id
    WHERE m.email = p_email AND mp.valid_during @> p_day
$$;

\echo '--- Row counts reconcile with the CSVs ------------------------------'

SELECT pg_temp.check('S01 members (8 distinct emails, case-insensitive)', (SELECT count(*) FROM member), 8::bigint);
SELECT pg_temp.check('S02 companies ("Freelance" and blank are not companies)', (SELECT count(*) FROM company), 5::bigint);
SELECT pg_temp.check('S03 staff (Manager)', (SELECT string_agg(display_name || '/' || role, ',') FROM staff), 'Manager/MANAGER'::text);
SELECT pg_temp.check('S04 plans', (SELECT string_agg(code, ',' ORDER BY code) FROM plan), 'FLEX,RESIDENT,STUDIO'::text);
SELECT pg_temp.check('S05 every plan has DESK_ACCESS and ROOM_ACCESS', (SELECT count(*) FROM plan_feature), 6::bigint);
SELECT pg_temp.check('S06 price versions match plans.csv',
    (SELECT string_agg(p.code || ':' || pp.monthly_fee || '/' || pp.included_room_hours || '/' || pp.extra_room_hour_fee, ',' ORDER BY p.code)
     FROM plan_price pp JOIN plan p USING (plan_id)),
    'FLEX:300.00/4/60.00,RESIDENT:900.00/10/50.00,STUDIO:2000.00/30/40.00'::text);
SELECT pg_temp.check('S07 resources (2 rooms, 3 desks)',
    (SELECT string_agg(name || ':' || resource_type, ',' ORDER BY name) FROM resource),
    'Desk 1:DESK,Desk 2:DESK,Desk 3:DESK,Room A:ROOM,Room B:ROOM'::text);
SELECT pg_temp.check('S08 plan periods (8 first plans + 2 changes)', (SELECT count(*) FROM member_plan), 10::bigint);
SELECT pg_temp.check('S09 bookings loaded (46 source rows - 1 rejected)', (SELECT count(*) FROM booking), 45::bigint);
SELECT pg_temp.check('S10 invoices', (SELECT count(*) FROM invoice), 16::bigint);
SELECT pg_temp.check('S11 notes (one per member who had one)', (SELECT count(*) FROM note), 5::bigint);

\echo '--- The double booking ------------------------------------------------'

SELECT pg_temp.check('S12 exactly booking 45 was rejected, conflicting with 44',
    (SELECT string_agg(booking_id || '->' || conflicts_with, ',') FROM staging.rejected_booking), '45->44'::text);
SELECT pg_temp.check('S13 booking 44 (Nii, Room A, 2025-02-20 11:00) was kept',
    (SELECT m.email || ' ' || r.name || ' ' || lower(b.booked_during)
     FROM booking b JOIN member m USING (member_id) JOIN resource r USING (resource_id) WHERE b.booking_id = 44),
    'nii@armahdigital.com Room A 2025-02-20 11:00:00'::text);
SELECT pg_temp.check('S14 original booking ids kept: 1..46 without 45',
    (SELECT array_agg(booking_id ORDER BY booking_id) FROM booking),
    (SELECT array_agg(i) FROM generate_series(1, 46) i WHERE i <> 45));
-- Sequences are not rolled back by tests, so check the property that
-- matters: the next id can never collide with a kept id (47 right after a build).
SELECT pg_temp.check('S15 booking id sequence is past every kept id',
    (SELECT last_value >= (SELECT max(booking_id) FROM hub.booking)
     FROM pg_sequences WHERE schemaname = 'hub' AND sequencename = 'booking_booking_id_seq'), true);
SELECT pg_temp.check('S16 every booking is exactly one hour',
    (SELECT count(*) FROM booking WHERE upper(booked_during) - lower(booked_during) <> interval '1 hour'), 0::bigint);

\echo '--- Members cleaned ---------------------------------------------------'

SELECT pg_temp.check('S17 Linda is one member with her company, billed to it',
    (SELECT count(*) || ' ' || max(c.name) || ' ' || bool_and(m.bills_to_company)
     FROM member m LEFT JOIN company c USING (company_id) WHERE m.email = 'linda@owusuco.com'),
    '1 Owusu & Co true'::text);
SELECT pg_temp.check('S18 Linda''s 7 bookings (incl. the LINDA@ row #46) are all hers',
    (SELECT count(*) FROM booking b JOIN member m USING (member_id) WHERE m.email = 'linda@owusuco.com'), 7::bigint);
SELECT pg_temp.check('S19 all emails are stored lower-case', (SELECT count(*) FROM member WHERE email <> lower(email)), 0::bigint);
SELECT pg_temp.check('S20 Efua: first name only, no company (A-05)',
    (SELECT first_name || '|' || coalesce(last_name, '-') || '|' || coalesce(company_id::text, '-') FROM member WHERE email = 'efua@greenghana.org'),
    'Efua|-|-'::text);
SELECT pg_temp.check('S21 freelancers have no company',
    (SELECT string_agg(first_name, ',' ORDER BY first_name) FROM member WHERE company_id IS NULL), 'Efua,Kojo,Naa'::text);
SELECT pg_temp.check('S22 only Linda bills to her company', (SELECT count(*) FROM member WHERE bills_to_company), 1::bigint);

\echo '--- Plan history ------------------------------------------------------'

SELECT pg_temp.check('S23 Zainab on 2025-01-31 (January invoice date)', pg_temp.plan_on('zainab@sahelfoods.com', '2025-01-31'), 'RESIDENT'::text);
SELECT pg_temp.check('S24 Zainab on 2025-02-01 (change date)',          pg_temp.plan_on('zainab@sahelfoods.com', '2025-02-01'), 'FLEX'::text);
SELECT pg_temp.check('S25 Bright on 2025-01-10 (Q5 example)',          pg_temp.plan_on('bright@voltalabs.com', '2025-01-10'), 'RESIDENT'::text);
SELECT pg_temp.check('S26 Bright on 2025-01-15 (change date)',         pg_temp.plan_on('bright@voltalabs.com', '2025-01-15'), 'STUDIO'::text);
SELECT pg_temp.check('S27 Efua is STUDIO (inferred, A-21)',            pg_temp.plan_on('efua@greenghana.org', '2025-02-28'), 'STUDIO'::text);
SELECT pg_temp.check('S28 every member has a plan on every day from 2024-12-01 to 2025-02-28',
    (SELECT count(*) FROM member m CROSS JOIN generate_series(date '2024-12-01', date '2025-02-28', interval '1 day') d
     WHERE NOT EXISTS (SELECT 1 FROM member_plan mp WHERE mp.member_id = m.member_id AND mp.valid_during @> d::date)),
    0::bigint);
SELECT pg_temp.check('S29 February plan = the CSV''s "current_plan" for every member with bookings',
    (SELECT count(*) FROM (
        SELECT DISTINCT lower(sb.member_email) AS email, sb.current_plan FROM staging.bookings sb) s
     WHERE pg_temp.plan_on(s.email, '2025-02-28') IS DISTINCT FROM s.current_plan),
    0::bigint);
SELECT pg_temp.check('S30 plan changes are recorded by Manager',
    (SELECT count(*) FROM member_plan mp JOIN staff s ON s.staff_id = mp.recorded_by_staff_id WHERE s.display_name <> 'Manager'), 0::bigint);

\echo '--- Invoices ----------------------------------------------------------'

SELECT pg_temp.check('S31 invoices are issued on the last day of their month (A-06)',
    (SELECT count(*) FROM invoice WHERE issued_on <> (billing_month + interval '1 month - 1 day')::date), 0::bigint);
SELECT pg_temp.check('S32 every invoice amount equals its price version''s fee (no overage, F8)',
    (SELECT count(*) FROM invoice i JOIN plan_price pp USING (plan_price_id) WHERE i.amount <> pp.monthly_fee), 0::bigint);
SELECT pg_temp.check('S33 invoice amounts match invoices.csv exactly',
    (SELECT count(*) FROM invoice i JOIN staging.invoices s ON s.invoice_no = i.invoice_no
     WHERE i.amount <> s.amount_ghs::numeric OR i.status <> s.status), 0::bigint);
SELECT pg_temp.check('S34 Zainab: January on RESIDENT 900, February on FLEX 300 (Q4)',
    (SELECT string_agg(i.invoice_no || ':' || p.code || ':' || i.amount, ',' ORDER BY i.invoice_no)
     FROM invoice i JOIN member m USING (member_id) JOIN plan_price pp USING (plan_price_id) JOIN plan p ON p.plan_id = pp.plan_id
     WHERE m.email = 'zainab@sahelfoods.com'),
    'INV-003:RESIDENT:900.00,INV-004:FLEX:300.00'::text);
SELECT pg_temp.check('S35 statuses: January PAID, February ISSUED',
    (SELECT string_agg(DISTINCT to_char(billing_month, 'YYYY-MM') || ':' || status, ',') FROM invoice),
    '2025-01:PAID,2025-02:ISSUED'::text);

\echo '--- Notes and audit ---------------------------------------------------'

SELECT pg_temp.check('S36 notes are verbatim {text, source} objects',
    (SELECT count(*) FROM note WHERE body ?& ARRAY['text', 'source'] AND body ->> 'source' = 'bookings.csv'), 5::bigint);
SELECT pg_temp.check('S37 Linda keeps her note ("attention accounts")',
    (SELECT n.body ->> 'text' FROM note n JOIN member m USING (member_id) WHERE m.email = 'linda@owusuco.com'),
    'Invoice to the company, attention accounts'::text);
-- Only the seed's own entries: later runs (e.g. the Java demo) add audit rows of their own.
SELECT pg_temp.check('S38 audit: the seed recorded 45 booking + 3 price inserts as system:seed',
    (SELECT count(*) FILTER (WHERE table_name = 'booking') || '+' || count(*) FILTER (WHERE table_name = 'plan_price')
            || ' ' || string_agg(DISTINCT action, ',')
     FROM audit_log
     WHERE changed_by = 'system:seed'),
    '45+3 INSERT'::text);

\echo '--- All seed checks passed --------------------------------------------'

ROLLBACK;
