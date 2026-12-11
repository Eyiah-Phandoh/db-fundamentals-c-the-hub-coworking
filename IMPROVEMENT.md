# Improvement beyond the brief: invoice reconciliation

The improvement is **`hub.invoice_reconciliation`**, a view in [`sql/05_improvement.sql`](sql/05_improvement.sql) that `sql/build.sql` runs after the seed. It recomputes every invoice from its price and the room hours actually booked, and flags any amount that doesn't match. It is checked by [`sql/tests/reconciliation_checks.sql`](sql/tests/reconciliation_checks.sql) (R01–R10).

The same file adds one **supporting change**, an index for per-member booking lookups (R11–R12). It is described briefly at the end.

---

## Why it matters to the Hub

The brief says that **when a member disputes an invoice, staff can't reconstruct it.** The schema now records which plan and price each invoice was raised under, and a trigger guarantees that price belongs to the plan the member held on the issue date (MODEL.md A-23). One thing is still unchecked: **the amount itself.**

- The amount is stored **as issued** (A-08). An issued invoice is a legal document, so it must not silently change when a price or booking is corrected later. Storing it means it can be wrong in a way no constraint sees.
- A member may use more room hours than the plan includes and not be charged the overage, or someone may type the wrong figure.
- The exports show **no overage was ever charged** (F8), although every plan defines an extra-hour fee. Until now the Hub had no way to tell whether nobody went over, or overage is simply never billed, which would be revenue lost without anyone seeing it.

The view answers a disputed invoice with its working, and gives the manager a monthly exceptions list: `SELECT * FROM hub.invoice_reconciliation WHERE verdict = 'MISMATCH';`

---

## How it works

`hub.invoice_reconciliation` returns one row per invoice with its working:

| Column | Meaning |
|---|---|
| `plan`, `plan_price_id`, `monthly_fee` | The price version the invoice was raised under, which is the plan on the issue date |
| `room_hours_booked` | Room hours the member booked **inside** the billing month. A booking that crosses midnight at the month end counts only its in-month hours. Desk hours don't count (A-03). |
| `included_room_hours`, `overage_hours` | The plan's allowance, and the hours above it |
| `extra_room_hour_fee` | The plan's price per overage hour |
| `expected_amount` | `monthly_fee + overage_hours × extra_room_hour_fee` |
| `invoiced_amount`, `difference` | What was actually invoiced, and `invoiced − expected` |
| `verdict` | `OK` or `MISMATCH` |

**Mid-month plan changes (A-28).** All of a month's room hours count against the plan held on the **issue date**. That's the same price the invoice trigger pins and the same rule Q3 uses. It also matches how the hub actually invoices: Bright, who moved to STUDIO on 15 January, was billed the full STUDIO fee for January.

### What it shows on the real data

All **16 invoices are `OK`** (check R02). Every member stayed within their allowance in both months, so F8 is explained: no overage was charged because none was owed.

### What it catches

Each case below was changed inside a rolled-back transaction in `reconciliation_checks.sql`:

| Check | Change | Result |
|---|---|---|
| R05 | Naa (FLEX: 4 h included, 60.00 per extra hour) books 2 more room hours in February | INV-012 becomes `MISMATCH`: 6 h booked, 2 h overage, expected 420.00, invoiced 300.00, **difference −120.00** |
| R06 | (same) | Only that invoice is affected |
| R07 | INV-012's amount corrected to 420.00 | Back to `OK` |
| R08 | Kojo books 8 desk hours | Still `OK`: desks aren't part of the room allowance |
| R09 | Tunde books Room A from 28 Feb 22:00 to 1 Mar 02:00 | Only the 2 February hours count (1 + 2 = 3) |
| R10 | INV-001's amount typed as 950.00 | `MISMATCH`, **difference +50.00** |

---

## Supporting change: per-member booking index

```sql
CREATE INDEX booking_member_period_ix ON hub.booking USING gist (member_id, booked_during);
```

**Why.** The only index on booking times is the one behind the double-booking rule, and it starts with the resource. It finds "who has Room A at 11:00" instantly but can't find "this member's bookings", so `BookingDao.findByMember`, a member's bookings in a month and the `ON DELETE RESTRICT` check on a member all read the whole table. That is fine at today's 45 bookings and grows with every booking the Hub takes. This is **preparation for growth**, not a gain at today's size.

**Evidence.** [`sql/perf/booking_member_index.sql`](sql/perf/booking_member_index.sql) adds 100,000 bookings inside a transaction (each passing the access trigger and audited), runs `EXPLAIN (ANALYZE, BUFFERS)` without and with the index, then rolls everything back. For one member's bookings in February 2025 (127 of 100,045 rows), lowest and highest of three runs on PostgreSQL 18.7:

| | Plan | Pages read | Execution time |
|---|---|---|---|
| Without index | `Seq Scan on booking`, 99,918 rows read and discarded | 935–1,870 | 18.3–21.5 ms |
| With index | `Bitmap Index Scan on booking_member_period_ix` | about 95 | **0.14–0.16 ms** |

That is over 100× faster. Page counts vary between runs because each rolled-back run leaves dead rows in the table until autovacuum clears them. The sequential scan must read those too, so its cost grows with the whole table, while the index scan grows only with that member's bookings.

**What it does not do.** It brings **no gain for the reconciliation view**: the view only looks at the 2 rooms, and the double-booking index already finds a room's bookings directly. Both plans take about a millisecond. The cost is one more index to maintain per booking write, which is negligible for bookings made a few at a time by people.

---

## How to run it

From the repository root, after `sql/build.sql`:

```powershell
psql -h localhost -U postgres -d hub_coworking -v ON_ERROR_STOP=1 -f sql/tests/reconciliation_checks.sql
psql -h localhost -U postgres -d hub_coworking -v ON_ERROR_STOP=1 -f sql/perf/booking_member_index.sql
```

The perf script takes about 20 seconds and leaves the database exactly as it found it.
