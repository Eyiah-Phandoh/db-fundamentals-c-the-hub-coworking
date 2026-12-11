-- =====================================================================
-- The Hub Coworking: answers to BUSINESS_QUESTIONS.md
--
-- "Today" is 2025-02-28 and "last month" is February 2025. Inputs are
-- psql variables that default to the brief's examples; override any of
-- them with -v, e.g.  -v month=2025-01-01  -v member_email=nii@armahdigital.com
-- Values are interpolated with :'name', which psql quotes as a literal,
-- so input is never pasted raw into the SQL.
--
-- Each answer is a named temporary view, shown straight after it is
-- defined. sql/tests/query_checks.sql reads the same views, so the
-- checks always test exactly these queries.
--
-- Run (from the repository root, after sql/build.sql):
--   psql -h localhost -U postgres -d hub_coworking -f sql/04_business_questions.sql
--
-- This file is for psql: it uses psql variables, \if and \echo. To run a
-- query in another client (IntelliJ, DBeaver, pgAdmin), copy its SELECT
-- and replace :'month', :'member_email', :'plan_email' and :'on_date' with
-- quoted literals, e.g. '2025-02-01'. The defaults are set just below.
-- =====================================================================

\set ON_ERROR_STOP on

\if :{?month}
\else
    \set month '2025-02-01'
\endif
\if :{?member_email}
\else
    \set member_email 'zainab@sahelfoods.com'
\endif
\if :{?plan_email}
\else
    \set plan_email 'bright@voltalabs.com'
\endif
\if :{?on_date}
\else
    \set on_date '2025-01-10'
\endif

-- ---------------------------------------------------------------------
-- Q1. How well is each room used?
-- Note: every room, including unbooked ones: hours booked in the month / weekday 09:00-17:00 hours.
-- ---------------------------------------------------------------------
CREATE OR REPLACE TEMP VIEW q1_room_utilisation AS
WITH available_hour AS (          -- every bookable hour in the month
    SELECT tsrange(h, h + interval '1 hour') AS slot
    FROM generate_series(:'month'::date::timestamp,
                         (:'month'::date + interval '1 month' - interval '1 hour'),
                         interval '1 hour') AS h
    WHERE extract(isodow FROM h) BETWEEN 1 AND 5
      AND h::time >= time '09:00'
      AND h::time <  time '17:00'
)
SELECT r.name                                                            AS room,
       (SELECT count(*) FROM available_hour)                             AS available_hours,
       count(a.slot)                                                     AS booked_hours,
       round(100.0 * count(a.slot) / (SELECT count(*) FROM available_hour), 2) AS utilisation_pct
FROM hub.resource r              -- starts from rooms, so a room nobody booked shows 0
LEFT JOIN hub.booking b
       ON b.resource_id = r.resource_id
LEFT JOIN available_hour a
       ON a.slot && b.booked_during  -- only booked hours inside available hours count
WHERE r.resource_type = 'ROOM'
GROUP BY r.resource_id, r.name
ORDER BY r.name;

\echo ''
\echo 'Q1. Room utilisation (month starting' :'month' ')'
TABLE q1_room_utilisation;

-- ---------------------------------------------------------------------
-- Q2. How much revenue does each member bring?
-- Note: invoiced amount per member for the previous month, the month and in total; 0 when none.
-- ---------------------------------------------------------------------
CREATE OR REPLACE TEMP VIEW q2_member_revenue AS
SELECT concat_ws(' ', m.first_name, m.last_name)                                         AS member,
       m.email,
       coalesce(sum(i.amount) FILTER (WHERE i.billing_month < :'month'::date), 0)         AS previous_month_ghs,
       coalesce(sum(i.amount) FILTER (WHERE i.billing_month = :'month'::date), 0)         AS month_ghs,
       coalesce(sum(i.amount), 0)                                                         AS total_ghs
FROM hub.member m                -- every member; invoices of any status (ISSUED or PAID) count
LEFT JOIN hub.invoice i
       ON i.member_id = m.member_id
      AND i.billing_month IN ((:'month'::date - interval '1 month')::date, :'month'::date)
GROUP BY m.member_id, m.first_name, m.last_name, m.email
ORDER BY total_ghs DESC, member;

\echo ''
\echo 'Q2. Revenue per member: previous month, month (' :'month' '), total'
TABLE q2_member_revenue;

-- ---------------------------------------------------------------------
-- Q3. Which members are barely using what they pay for?
-- Note: members whose room hours in the month fall below their plan's included room hours (desk and all hours shown too).
-- ---------------------------------------------------------------------
CREATE OR REPLACE TEMP VIEW q3_under_used_plans AS
WITH period AS (
    SELECT tsrange(:'month'::date, (:'month'::date + interval '1 month')::date) AS month_range,
           (:'month'::date + interval '1 month - 1 day')::date                  AS last_day
),
booked AS (                       -- hours each member booked inside the month, clipped to it
    SELECT b.member_id,
           r.resource_type,
           extract(epoch FROM upper(b.booked_during * p.month_range)
                            - lower(b.booked_during * p.month_range)) / 3600 AS hours
    FROM hub.booking b
    JOIN hub.resource r ON r.resource_id = b.resource_id
    CROSS JOIN period p
    WHERE b.booked_during && p.month_range
),
member_hours AS (
    SELECT member_id,
           coalesce(sum(hours) FILTER (WHERE resource_type = 'ROOM'), 0)::integer AS room_hours,
           coalesce(sum(hours) FILTER (WHERE resource_type = 'DESK'), 0)::integer AS desk_hours,
           sum(hours)::integer                                                   AS all_hours
    FROM booked
    GROUP BY member_id
)
SELECT concat_ws(' ', m.first_name, m.last_name)            AS member,
       pl.code                                               AS plan,
       pp.included_room_hours,
       coalesce(h.room_hours, 0)                             AS booked_room_hours,
       pp.included_room_hours - coalesce(h.room_hours, 0)    AS unused_room_hours,
       coalesce(h.desk_hours, 0)                             AS booked_desk_hours,  -- context: the other reading
       coalesce(h.all_hours, 0)                              AS booked_all_hours    -- of "hours" (A-03)
FROM hub.member m
CROSS JOIN period p
-- The plan held on the month's last day, the invoice date (A-28); a member
-- who left before then holds none and is not listed (A-29).
JOIN hub.member_plan mp ON mp.member_id = m.member_id AND mp.valid_during @> p.last_day
JOIN hub.plan pl        ON pl.plan_id = mp.plan_id
JOIN hub.plan_price pp  ON pp.plan_id = mp.plan_id AND pp.valid_during @> p.last_day
LEFT JOIN member_hours h ON h.member_id = m.member_id   -- no bookings at all = 0 hours, still listed
-- Plans include ROOM hours only, so the allowance is compared with room hours (A-03).
WHERE coalesce(h.room_hours, 0) < pp.included_room_hours
ORDER BY unused_room_hours DESC, member;

\echo ''
\echo 'Q3. Members who booked fewer room hours than their plan includes (month starting' :'month' ')'
TABLE q3_under_used_plans;

-- ---------------------------------------------------------------------
-- Q4. Reconstruct an invoice, for a dispute.
-- Note: the member's invoices for the previous month and the month, with the plan and price in force when each was issued.
-- ---------------------------------------------------------------------
CREATE OR REPLACE TEMP VIEW q4_invoice_reconstruction AS
SELECT i.invoice_no,
       to_char(i.billing_month, 'YYYY-MM')                       AS billing_month,
       i.issued_on,
       i.status,
       pl.code                                                   AS plan_on_issue_date,
       lower(mp.valid_during)                                    AS plan_held_from,
       upper(mp.valid_during)                                    AS plan_held_until,  -- exclusive; NULL = still held
       pp.monthly_fee,
       pp.included_room_hours,
       i.amount,
       i.amount - lag(i.amount) OVER (ORDER BY i.billing_month)  AS change_from_previous
FROM hub.invoice i
JOIN hub.member m       ON m.member_id = i.member_id
JOIN hub.plan_price pp  ON pp.plan_price_id = i.plan_price_id   -- the price version it was raised under
JOIN hub.plan pl        ON pl.plan_id = pp.plan_id
JOIN hub.member_plan mp ON mp.member_id = i.member_id AND mp.valid_during @> i.issued_on  -- the period held then
WHERE m.email = lower(:'member_email')
  AND i.billing_month IN ((:'month'::date - interval '1 month')::date, :'month'::date)
ORDER BY i.billing_month;

\echo ''
\echo 'Q4. Invoice reconstruction for' :'member_email'
TABLE q4_invoice_reconstruction;

-- ---------------------------------------------------------------------
-- Q5. Which plan was a member on, on a given date?
-- Note: the plan the member held on the date, and the period they held it.
-- ---------------------------------------------------------------------
CREATE OR REPLACE TEMP VIEW q5_plan_on_date AS
SELECT concat_ws(' ', m.first_name, m.last_name)  AS member,
       :'on_date'::date                           AS on_date,
       pl.code                                    AS plan,
       pl.name                                    AS plan_name,
       lower(mp.valid_during)                     AS held_from,
       upper(mp.valid_during)                     AS held_until  -- exclusive; NULL = still held
FROM hub.member m
JOIN hub.member_plan mp ON mp.member_id = m.member_id AND mp.valid_during @> :'on_date'::date
JOIN hub.plan pl        ON pl.plan_id = mp.plan_id
WHERE m.email = lower(:'plan_email');

\echo ''
\echo 'Q5. Plan held by' :'plan_email' 'on' :'on_date'
TABLE q5_plan_on_date;
