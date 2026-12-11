# Improvement beyond the brief: invoice reconciliation and a per-member booking index

Both parts are in [`sql/05_improvement.sql`](sql/05_improvement.sql), which `sql/build.sql` runs after the seed.

| Part | What it is | Checked by |
|---|---|---|
| `hub.invoice_reconciliation` | A view that recomputes every invoice from its price and the room hours actually booked, and flags any amount that doesn't match | [`sql/tests/reconciliation_checks.sql`](sql/tests/reconciliation_checks.sql), R01–R10 |
| `booking_member_period_ix` | A GiST index on `booking (member_id, booked_during)` | R11–R12, plus measured evidence in [`sql/perf/booking_member_index.sql`](sql/perf/booking_member_index.sql) |

---

## 1. Invoice reconciliation

### The problem

An invoice's amount is stored **as issued** (MODEL.md A-08). An issued invoice is a legal document, so its amount must not silently change when a price or a booking is corrected later. Storing it, though, means it can be wrong in a way nothing else detects:

- The invoice trigger (A-23) already guarantees the **price version** belongs to the plan the member held on the issue date.
- But the **amount** can still be wrong. A member may use more room hours than the plan includes and not be charged the overage, or someone may type the wrong figure.

The exports show no overage was ever charged (MODEL.md F8), even though every plan defines an extra-hour fee. The business has no way to tell whether that's because nobody went over, or because overage is never billed.

### The view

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

The exceptions list is just `SELECT * FROM hub.invoice_reconciliation WHERE verdict = 'MISMATCH';`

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

## 2. Index for per-member booking lookups

### The problem

The only index on `booking.booked_during` is the one behind the double-booking rule, `booking_no_double_booking`, and it starts with `resource_id`. It finds "who has Room A at 11:00" instantly, but it can't find "**this member's** bookings". The following all had to read every booking:

- `BookingDao.findByMember`;
- a member's bookings in one month;
- the `ON DELETE RESTRICT` check when a member is deleted.

### The index

```sql
CREATE INDEX booking_member_period_ix ON hub.booking USING gist (member_id, booked_during);
```

It's GiST, through the `btree_gist` extension the exclusion constraints already use, so `member_id = ? AND booked_during && ?` is answered in one index search.

### Evidence

With 45 real bookings every plan takes a fraction of a millisecond, so `sql/perf/booking_member_index.sql` adds realistic volume **inside a transaction** and rolls it all back afterwards:
- 200 members on FLEX;
- 100 desks;
- **100,000 one-hour bookings** over 100 days.

Each booking still passes the access trigger and is audited, as in real use. The script then runs `EXPLAIN (ANALYZE, BUFFERS)` without the index and with it. Each query runs once first to warm the cache. Measured on this project's PostgreSQL 18.7, three runs:

**A. One member's bookings in February 2025** (127 of 100,045 rows):

| | Plan | Buffers read | Execution time (3 runs) |
|---|---|---|---|
| Without index | `Seq Scan on booking`, 99,918 rows removed by filter | 2,805 | 15.9 / 35.8 / 29.8 ms |
| With index | `Bitmap Index Scan on booking_member_period_ix` | 131 | **0.19 / 0.18 / 0.17 ms** |

That's **84× to 200× faster** across the three runs, and it reads 21× fewer pages. The cost of the sequential scan grows with the whole table, while the index scan grows only with that member's bookings.

**B. The whole reconciliation view** (16 invoices):

| | How it finds room bookings | Execution time (3 runs) |
|---|---|---|
| Without index | `Bitmap Index Scan on booking_no_double_booking`, per room | 0.74 / 1.27 / 0.87 ms |
| With index | `Bitmap Index Scan on booking_member_period_ix`, per member | 1.22 / 2.39 / 1.11 ms |

**No gain, and we report that honestly.** The view only looks at the 2 rooms, and the double-booking index already finds a room's bookings in a month directly. The planner switches to the new index once it exists, but at this data shape both plans take about a millisecond. The index is justified by lookup A and by member deletes, not by the reconciliation.

**Cost.** Each booking insert or update now maintains one more index. Bookings are written a few at a time by people, so that cost is negligible next to the reads above.

---

## How to run it

From the repository root, after `sql/build.sql`:

```powershell
psql -h localhost -U postgres -d hub_coworking -v ON_ERROR_STOP=1 -f sql/tests/reconciliation_checks.sql
psql -h localhost -U postgres -d hub_coworking -v ON_ERROR_STOP=1 -f sql/perf/booking_member_index.sql
```

The perf script takes about 20 seconds and leaves the database exactly as it found it.
