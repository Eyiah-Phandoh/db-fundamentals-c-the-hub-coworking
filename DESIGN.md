# Design rationale: The Hub Coworking

This document explains the reasoning behind the design. The model itself lives in [MODEL.md](MODEL.md):
- the ERDs;
- the data-quality findings **F1–F11** found in the exports;
- the rules and where each one is enforced;
- the ambiguity log **A-01–A-29**.

This document cites those entries rather than repeating them. Each claim below names the script or test that proves it.

## In short

### Key modelling and normalisation decisions

The exports kept everything in one row per booking, so a plan change overwrote the old plan and a price existed only as today's value. The model splits that row into 3NF tables: each fact lives in exactly one place, and anything that changes over time is kept as **dated periods** rather than overwritten. A member's plans are periods in `member_plan`, a plan's prices are versions in `plan_price`, and each invoice points at the price version it was raised under. That is how any invoice can be reconstructed with the plan in force on its issue date. A member's `status` is generated from their leaving date, so the two can't disagree. One value is stored on purpose although it looks derivable: the invoice amount, because an issued invoice is a legal document. The rule the Hub fears most, double booking, is an **exclusion constraint** on the booking's time range, so the database refuses an overlap whatever client sends it. Changes to bookings and prices are logged with who and when. [Details in section 1](#1-normalisation) and [section 4](#4-where-each-rule-is-enforced).

### How the virtual office fits without a rebuild

A plan is a bundle of **features** (desk access, room access, business address, mail handling), not a set of hard-coded columns. The booking rule asks only whether the member's plan on that date includes the feature the resource needs. A virtual office is therefore one new plan row, its features and its price: rows, not schema. A rolled-back proof script launches it with `INSERT` and `UPDATE` only, shows that desks are refused and invoices, reconciliation and audit all still work, and confirms that the schema's shape is unchanged. [Details in section 2](#2-the-virtual-office-without-a-rebuild).

### Where the free-form notes belong

**In the relational database, as a `note` table with a JSON body**, not in a separate document store. The notes are few, short and always read beside the member or company they describe. A JSON body lets their shape vary without migrations, while the table still gives each note an author, a time and exactly one subject, protected by foreign keys and backed up with everything else. A second system would add running cost and a consistency risk for little gain. The one note that was really a business rule, "invoice to the company", was promoted to a real, checked column, because a rule billing depends on must not live in free text. [Details in section 3](#3-where-the-free-form-notes-live).

---

| Section | Question it answers |
|---|---|
| [1. Normalisation](#1-normalisation) | Why is the schema shaped this way, and where does it deliberately store a derived-looking value? |
| [2. The virtual office without a rebuild](#2-the-virtual-office-without-a-rebuild) | How does the coming change fit with no migration? |
| [3. Where the free-form notes live](#3-where-the-free-form-notes-live) | Why a JSON note table, and not a text column or a second system? |
| [4. Where each rule is enforced](#4-where-each-rule-is-enforced) | Why are some rules constraints, some triggers, and some in Java? |
| [5. Known limits](#5-known-limits) | What this design does not do, on purpose |

---

## 1. Normalisation

### The starting point: one row held everything

Each row of `bookings.csv` repeated the member's name, email, company, plan and notes, alongside one booking (F3). That one shape caused every other defect in the exports:

| Anomaly | Seen in the exports | Fixed by |
|---|---|---|
| **Update anomaly** | Zainab's February rows say FLEX, but her January invoice is RESIDENT: `current_plan` was overwritten (F4) | Plans held as dated periods in `member_plan` |
| **Insertion anomaly** | A price can only exist as today's value in `plans.csv` (F5); a member can't exist without a booking, so Efua appears only in invoices (F6) | `plan_price` versions with validity periods; `member` stands on its own |
| **Deletion anomaly** | Deleting a member's only booking would delete everything known about them | Member facts live in `member`, bookings refer to it |
| **Duplicate identity** | One person under two email spellings (F2) | One `member` per email, with a unique index on `lower(email)` (A-17) |

### The normal forms in this schema

- **1NF: one value per column.**
  - A three-hour booking is **one** `tsrange` value, not three rows or a list of hours. A range is a single value with its own operators (`&&`, `@>`, `*`), and that's what lets the database refuse an overlap (section 4).
  - A note's JSON body is one document about one subject. It's never queried as if its keys were columns (section 3).
- **2NF: no partial dependencies.**
  - Every table has a single-column surrogate key, except `plan_feature`. Its two key columns are its only columns, so nothing can depend on part of the key.
- **3NF: no transitive dependencies.** Every non-key column describes its own row's key and nothing else:

| Fact | Lives only in | Not copied into |
|---|---|---|
| Name, email, company | `member` | `booking`, `invoice` |
| What a plan costs, from when | `plan_price` | `plan`, `invoice` |
| Which plan a member held, when | `member_plan` | `member`, `booking` |
| What a plan entitles | `plan_feature` | `plan` (no `has_desk` flags) |

The subtle case is **`invoice`**. An invoice needs its plan and fee. It stores `plan_price_id`, from which the plan follows through `plan_price.plan_id`. It doesn't also store `plan_id` or a `member_plan_id`, because those would be facts about the price version or the date, not about the invoice: a transitive dependency.

No foreign key can say "this price belongs to the plan the member held *on the issue date*". That rule depends on a date, so a trigger enforces it (A-23).

### Deliberate exceptions, and why they aren't anomalies

| Stored value | Looks derivable from | Why it is stored anyway |
|---|---|---|
| `invoice.amount` | price × usage | An issued invoice is a **legal document**: its amount is a fact *as issued*, and must not move if a price or booking is corrected later (A-08). The improvement's reconciliation view recomputes it, so a stored amount that has become wrong is *detected* rather than silently rewritten ([IMPROVEMENT.md](IMPROVEMENT.md)). |
| `audit_log.old_row` / `new_row` | the live tables | The audit trail records what a row *was*. A copy is the point (A-16, A-27). |
| `member.bills_to_company` | a note's text | A billing rule found in free text was promoted to a real, checked column (section 3). |

---

## 2. The virtual office without a rebuild

### The change

The brief says the Hub will soon sell a **virtual-office** membership: a business address and mail handling, but no desk.

A design with one column per entitlement (`has_desk`, `has_room`) or one table per membership type would need an `ALTER TABLE` or a new table for this, followed by a migration.

### Why it needs no schema change

The model separates **what a plan is** from **what it entitles** (A-11):

- `plan`: the product, e.g. VIRTUAL.
- `feature`: the possible entitlements. `BUSINESS_ADDRESS` and `MAIL_HANDLING` already exist **next to** `DESK_ACCESS` and `ROOM_ACCESS`, unused until now.
- `plan_feature` (M:N): which plan includes which features.
- `plan_price`: what it costs, from when.

The booking rule doesn't ask "is this a virtual member?". It asks **"does the member's plan, on the booking date, include the feature this resource needs?"** (A-12). So a plan that lacks `DESK_ACCESS` is kept away from desks by the rule that already exists, whatever the plan is called.

### The proof

[`sql/tests/virtual_office_check.sql`](sql/tests/virtual_office_check.sql) launches the virtual office using **only `INSERT` and `UPDATE`**, inside a transaction that is rolled back:

1. Insert the VIRTUAL plan, its two features, and its price from 1 March 2025.
2. Move Kojo onto it: close his FLEX period and start a VIRTUAL one. History is kept (F4).

Then it checks:

| Check | Result |
|---|---|
| V02, V03 | His desk booking **and** room booking are refused by `booking_requires_feature` |
| V05, V06 | The Hub decides virtual members may book rooms: **one more row** (`ROOM_ACCESS`). Rooms are then accepted; desks are still refused. |
| V07 | A March invoice priced at FLEX is refused (`invoice_price_matches_plan`) |
| V08 | A VIRTUAL invoice of 150 + 1 h × 80 = 230.00 is accepted and reconciles as `OK` |
| V09 | The Q5 query reports FLEX on 10 Feb and VIRTUAL on 10 Mar |
| V10 | The new price is audited under the staff member who set it |
| V11 | **The schema's shape is identical before and after:** 14 tables and views, 83 columns, 123 constraints, 10 triggers, 24 indexes |

If the Hub later wants to track individual mail items, that's a new `mail_item` table. It's purely **additive**: nothing existing changes.

---

## 3. Where the free-form notes live

### What the notes actually are

The `notes` column of the exports mixes three different kinds of thing (F9):

| Example | Kind | Treatment |
|---|---|---|
| "Prefers the window desk" | Preference: context for staff | Stays a note |
| "Brings a dog on Fridays (approved)" | Arrangement: context for staff | Stays a note |
| "Invoice to the company, attention accounts" | **A business rule** that billing depends on | **Promoted** to `member.bills_to_company`, with CHECK `member_bills_company_ck` (it needs a company) |

The lesson: **a rule must not live in free text.** Billing can't depend on someone reading a sentence. Once a kind of note keeps deciding behaviour, it earns a real column with a constraint. That's exactly what happened here.

### Where the rest live: `note`, with a JSONB body (A-09)

```
note (note_id, member_id | company_id, body jsonb, written_by_staff_id, written_at)
```

| Option | For | Against | Decision |
|---|---|---|---|
| Text column on `member` | Simplest | One note per member, no author or date, no notes about a company; tempts staff to put rules back into text | No |
| **`note` table, JSONB body** | Many notes per subject, each with author and time; body shape can vary (`text`, `source`, later e.g. `follow_up`) without a migration; same database, so it joins, backs up and rolls back with everything else | JSON content isn't validated beyond "is an object" | **Yes** |
| Separate document store | Built for documents | A second system to run, back up and keep consistent for a few short notes; a note could point at a member who no longer exists, with no FK to stop it | No |

What the table guarantees:
- **Exactly one subject:** a member or a company (`note_exactly_one_subject_ck`).
- **A JSON object body** (`note_body_object_ck`).
- **A known author** (`note_staff_fk`).

Notes are the only data that **cascades** when its subject is deleted (MODEL.md "Referential actions"). They're informal context, not history, so a data-protection erasure of a member takes their notes with it. The bookings, plans and invoices are history, so those block the delete instead.

---

## 4. Where each rule is enforced

The principle: **a rule lives at the lowest layer that can enforce it for every client.** Every client includes `psql`, the seed and a future app, not only this Java code.

| Rule | Layer | Why there |
|---|---|---|
| **No double booking** (F1) | Exclusion constraint `booking_no_double_booking`: `EXCLUDE USING gist (resource_id WITH =, booked_during WITH &&)` | It's atomic. Two transactions racing for the same slot can't both commit. A "check, then insert" in Java *can* both pass, so `JdbcBookingDao` deliberately doesn't check first. It translates the constraint's error (`23P01`) into `DoubleBookingException`. The seed found the real clash in the exports this way (A-02). |
| Whole-hour, half-open bookings | CHECK `booking_whole_hours_ck` | It's a property of the row alone. `[11:00, 12:00)` and `[12:00, 13:00)` touch without overlapping. |
| One plan, and one price, per date | Exclusion constraints `member_plan_no_overlap`, `plan_price_no_overlap` | The same reasoning as for double booking, applied to history |
| Plan must give access to the resource (A-12) | BEFORE trigger `booking_check_access` | It depends on *other* rows (the plan in force on the booking date), which a CHECK can't see |
| Invoice price belongs to the plan held on the issue date (A-23) | BEFORE trigger on `invoice` | Date-dependent, so no FK can express it |
| Who changed a booking or price (A-13, A-25–A-27) | AFTER triggers write `audit_log`. The actor comes from `set_config('app.user', ?, true)`. | Changes made outside Java are audited too. The actor must be a real staff member or `system:<job>`, or the change is refused, so a typo such as "Manger" can't invent a person (F11). The setting is transaction-scoped, so it can't leak between users of a connection. |
| Case-insensitive unique email (A-17) | Unique index on `lower(email)` | It makes F2 impossible |
| Member can't be deleted with history (A-15) | `ON DELETE RESTRICT`, surfaced as `ReferencedRecordException` | Members *leave* (`markLeft`); history stays |
| A member who left holds no plan and can't book (A-29) | Triggers on `member` and `member_plan`, plus `booking_check_access` | It links rows in three tables. Setting `left_on` closes the plan period in the same statement, so every client gets it, not only Java |
| Valid input shape (blank names, off-hour slots) | Java records `Member`, `TimeSlot` | They fail fast with a clear message **in addition to** the database checks, never instead of them |

### In the Java layer

- **Only `PreparedStatement` with `?` parameters.** A test stores `Robert'); DROP TABLE hub.member;--` as a name and confirms the table is intact.
- Every statement and result set is closed by try-with-resources.
- `TransactionRunner` owns the connection: it commits or rolls back, and always closes it. The DAOs never do.
- Errors are translated by SQLSTATE **and constraint name**, not message text, so they hold whatever language the server speaks. The translated message is fixed text naming only the rule, never the server's text, which can contain row values such as an email.

---

## 5. Known limits

These are deliberate choices, each recorded in MODEL.md:

| Limit | Consequence | Why accepted |
|---|---|---|
| **Access is checked when a booking is made or changed, not when a plan changes** (A-24) | A member moving to the virtual office keeps any future desk bookings until staff act (proof check V04 shows existing bookings are left alone) | A plan change should never silently cancel bookings. A query finds the conflicts. The same holds for bookings made before a member left, for dates after it (A-29). |
| **Local `timestamp`, not `timestamptz`** (A-18) | Correct only for a single site without daylight saving | The Hub is one site in Ghana (UTC+0, no DST). Weekday and hour logic (Q1) stays direct. A second site in another time zone would need a migration. |
| **Opening hours aren't enforced** (A-07) | Bookings outside 09:00–17:00 are allowed; Q1 counts only the hours inside | Opening hours change; a constraint would turn a policy change into a migration |
| **Inferred seed facts** (A-04, A-21, A-22) | Plan start dates, Efua's STUDIO plan and the room list are inferences from the exports | Each is logged as an inference to confirm with the manager, not presented as fact |
| **No connection pool** | One physical connection per transaction | Fine for a demo and tests. `ConnectionFactory` is an interface, so a pooled `DataSource` can replace it without touching the DAOs. |
| **The audit actor is named, not proven** (A-25) | The database refuses any actor that isn't a real staff name or `system:<job>`, but a caller could name a *different* real staff member | The app has no login. Proving identity needs authentication (per-staff logins or one database role each), which is outside this lab's scope. |
| **Sequences aren't rolled back** | Tests and refused inserts leave gaps in IDs | That's how PostgreSQL works; surrogate IDs carry no meaning |

---

## How to check every claim here

| Claim | Command (from the repository root, after `sql/build.sql`; see [README.md](README.md)) |
|---|---|
| Constraints, triggers, referential actions | `psql ... -f sql/tests/schema_tests.sql` (45 checks) |
| Audit trail | `psql ... -f sql/tests/audit_tests.sql` (22 checks) |
| Seed matches the exports | `psql ... -f sql/tests/seed_checks.sql` (38 checks) |
| Business answers | `psql ... -f sql/tests/query_checks.sql` (15 checks) |
| Reconciliation and index | `psql ... -f sql/tests/reconciliation_checks.sql` (12 checks) |
| Virtual office, no rebuild | `psql ... -f sql/tests/virtual_office_check.sql` (11 checks) |
| Java layer | `mvn verify` (75 tests) |
