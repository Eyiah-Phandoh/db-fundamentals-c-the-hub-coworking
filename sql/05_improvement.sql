-- =====================================================================
-- The Hub Coworking: improvement beyond the brief (see IMPROVEMENT.md)
--
-- 1. booking_member_period_ix: answers "this member's bookings in this
--    period" without reading every booking.
-- 2. hub.invoice_reconciliation: recomputes every invoice from the price
--    and the room hours actually booked, and flags any amount that does
--    not match (MODEL.md F8, A-08, A-23, A-28).
--
-- Safe to run again on its own; sql/build.sql runs it after the seed.
-- =====================================================================

\set ON_ERROR_STOP on

-- ---------------------------------------------------------------------
-- 1. Per-member booking lookups
-- ---------------------------------------------------------------------
-- booking_no_double_booking's index leads with resource_id, so it cannot
-- find one member's bookings: without this index BookingDao.findByMember,
-- "a member's bookings in a month" and the RESTRICT check when a member
-- is deleted read the whole booking table. GiST (via btree_gist, already
-- used by the exclusion constraints) answers member_id = ? AND
-- booked_during && ? in one index search: measured 16-36 ms -> 0.2 ms on
-- 100,000 bookings (sql/perf/booking_member_index.sql, IMPROVEMENT.md).
-- The reconciliation view, which looks only at the two rooms, is already
-- served by booking_no_double_booking and gains nothing measurable.
CREATE INDEX IF NOT EXISTS booking_member_period_ix
    ON hub.booking USING gist (member_id, booked_during);

COMMENT ON INDEX hub.booking_member_period_ix IS
    'Per-member booking lookups by period: findByMember, a member''s month, member delete checks';

-- ---------------------------------------------------------------------
-- 2. Invoice reconciliation
-- ---------------------------------------------------------------------
-- An invoice's amount is stored as issued (A-08): it is a legal fact and
-- must not change if prices or bookings are corrected later. The invoice
-- trigger already guarantees the price version belongs to the plan held
-- on the issue date (A-23). This view checks the remaining question: is
-- the amount right for that price and the member's usage?
--
--   expected = monthly fee + overage hours x extra-room-hour fee
--   overage  = room hours booked in the billing month above the plan's
--              included hours. All the month's room hours count against
--              the plan held on the issue date (A-28).
CREATE OR REPLACE VIEW hub.invoice_reconciliation AS
SELECT i.invoice_id,
       i.invoice_no,
       i.member_id,
       concat_ws(' ', m.first_name, m.last_name)                            AS member,
       i.billing_month,
       i.issued_on,
       i.status                                                             AS invoice_status,
       pl.code                                                              AS plan,
       i.plan_price_id,
       pp.monthly_fee,
       pp.included_room_hours,
       u.room_hours_booked,
       greatest(u.room_hours_booked - pp.included_room_hours, 0)            AS overage_hours,
       pp.extra_room_hour_fee,
       pp.monthly_fee
         + greatest(u.room_hours_booked - pp.included_room_hours, 0) * pp.extra_room_hour_fee
                                                                            AS expected_amount,
       i.amount                                                             AS invoiced_amount,
       i.amount - (pp.monthly_fee
         + greatest(u.room_hours_booked - pp.included_room_hours, 0) * pp.extra_room_hour_fee)
                                                                            AS difference,
       CASE WHEN i.amount = pp.monthly_fee
                 + greatest(u.room_hours_booked - pp.included_room_hours, 0) * pp.extra_room_hour_fee
            THEN 'OK' ELSE 'MISMATCH' END                                   AS verdict
FROM hub.invoice i
JOIN hub.member m      ON m.member_id = i.member_id
JOIN hub.plan_price pp ON pp.plan_price_id = i.plan_price_id
JOIN hub.plan pl       ON pl.plan_id = pp.plan_id
CROSS JOIN LATERAL (
    -- Room hours inside the billing month; the month range is built once
    -- per invoice.
    SELECT coalesce(sum(extract(epoch FROM upper(b.booked_during * mr.month_range)
                                         - lower(b.booked_during * mr.month_range)) / 3600), 0)::integer
               AS room_hours_booked
    FROM (SELECT tsrange(i.billing_month, (i.billing_month + interval '1 month')::date) AS month_range) mr
    LEFT JOIN hub.booking b
           ON b.member_id = i.member_id
          AND b.booked_during && mr.month_range
          AND b.resource_id IN (SELECT r.resource_id FROM hub.resource r WHERE r.resource_type = 'ROOM')
) u;

COMMENT ON VIEW hub.invoice_reconciliation IS
    'Every invoice recomputed from its price version and the room hours booked in its month; verdict OK or MISMATCH (A-23, A-28)';
