# The Hub Coworking: Data Model

Data model for The Hub Coworking. It was drafted **before any schema** and shared for the modelling check-in (ambiguity log A-01 to A-20), then revised from the reviewer's feedback, still before the schema (A-21 to A-23). Decisions made while building, and the ERD and rule changes that came with them, were added as they arose (A-24 to A-29), so this file stays the single record of the model as built. It contains:

1. What the business needs (from the brief and `BUSINESS_QUESTIONS.md`)
2. Data-quality findings from the sample exports
3. Conceptual ERD
4. Logical ERD
5. Business rules and where they are enforced
6. How each business question is answered by the model
7. Ambiguity log: what the brief left unclear, the decision, and why

"Today" is **2025-02-28**, as set by `BUSINESS_QUESTIONS.md`.

---

## 1. What the business needs

| Need | Source | Stated or implied |
|---|---|---|
| Answer room utilisation, revenue per member, under-use, invoice reconstruction, plan-on-a-date | Brief, business questions | Stated |
| A room or desk can **never** be booked twice for the same hour, enforced by the database | Brief, business questions | Stated |
| Reconstruct any booking and invoice, **including the plan the member was on when it was raised** | Brief | Stated |
| Keep the old plan when a member changes plan | Brief ("the old plan is lost") | Stated |
| Know **who** changed a booking or a price, and **when** | Brief | Stated |
| Keep price history, not just the current price, so an old invoice can still be explained after a price rise | Implied by invoice reconstruction plus "who changed a price" | **Implied** |
| Members who leave must not take their history with them | Implied by reconstruction and audit | **Implied** |
| Support a virtual-office membership (address and mail handling, no desk) without a rebuild | Brief | Stated (coming change) |
| Decide where free-form notes live | Brief | Stated (open question) |

---

## 2. Data-quality findings from the exports

These are the problems the current spreadsheet causes, and what the model does about each.

| # | Finding | Evidence | Model response |
|---|---|---|---|
| F1 | **A double booking exists.** | `bookings.csv` #44 (Nii Armah) and #45 (Zainab Musah): both Room A, 2025-02-20 11:00 | An exclusion constraint on `booking` makes overlap impossible. #45 is rejected at seed time and reported (A-02). |
| F2 | **One member under two identities.** | #46 is `LINDA@owusuco.com` with no company. Every other row of hers is `linda@owusuco.com`, Owusu & Co. | Email unique regardless of case (`lower(email)`). Member details are stored once, so they can't drift. |
| F3 | **Member details repeated on every booking** (name, company, email, notes, plan). | All 46 rows | Violates 2NF/3NF: these depend on the member, not the booking. Moved to `member`, `company` and `note`. |
| F4 | **"current_plan" overwrites history.** | Zainab's February bookings say FLEX, but her January invoice (900) is RESIDENT. Bright changed RESIDENT → STUDIO on 2025-01-15. | Plans are held as dated periods in `member_plan`, never overwritten. |
| F5 | **Prices exist only as today's values.** | `plans.csv` has one row per plan, with no dates | Prices are versioned in `plan_price` with a validity period and the staff member who set them. |
| F6 | **A member with no activity.** | Efua (`efua@greenghana.org`) has two 2000 GHS invoices but no bookings, no name or company on record, and no entry in `plan_changes.csv`. | Stored with what we know (A-05). Her plan is inferred from her invoices (A-21). She is the test case for queries that must include inactive members. |
| F7 | **Invoices are raised at month end, on the plan in force that day.** | Bright's January invoice is 2000 (STUDIO, from 01-15). Zainab's January invoice is 900 (RESIDENT) and February is 300 (FLEX, from 02-01). | `invoice.issued_on` is the last day of the billing month (A-06); the plan is the one in force on that date. |
| F8 | **No overage was charged.** | Every invoice equals the plan's monthly fee; no member exceeded included room hours. | The model can still price overage (`extra_room_hour_fee`), and the reconciliation view (improvement) checks it. |
| F9 | **Notes mix preferences with business rules.** | "Prefers the window desk" (preference), "Brings a dog on Fridays (approved)" (arrangement), "Invoice to the company, attention accounts" (billing rule) | Notes go to a JSONB note table. The billing rule is promoted to a real column, `member.bills_to_company`. |
| F10 | **"Freelance" stored as a company.** | Kojo, Naa | Means *no company*: `member.company_id` is NULL (A-14). |
| F11 | **Free text "Manager" as the actor.** | `plan_changes.changed_by` | Becomes a row in `staff`, referenced by foreign key. |

---

## 3. Conceptual ERD

Business entities and their relationships only: no attributes, no resolving tables, no technical tables. Many-to-many relationships are shown as many-to-many here. Section 4 shows how they are resolved into tables.

The diagram is drawn in three layers: **reference entities** at the top, **core entities** in the middle, and **activity** at the bottom.

```mermaid
erDiagram
    %% Layer 1: reference entities (who and what exists)
    COMPANY
    PLAN
    FEATURE
    RESOURCE
    STAFF

    %% Layer 2: core entities
    MEMBER
    PLAN_PRICE

    %% Layer 3: activity
    BOOKING
    INVOICE
    NOTE

    %% Members and companies
    COMPANY ||--o{ MEMBER : "employs"

    %% Plans, features and pricing
    MEMBER }o--|{ PLAN : "holds over time"
    PLAN }o--o{ FEATURE : "includes"
    PLAN ||--|{ PLAN_PRICE : "is priced by (over time)"

    %% Spaces and bookings
    MEMBER ||--o{ BOOKING : "makes"
    RESOURCE ||--o{ BOOKING : "is reserved by"

    %% Billing
    MEMBER ||--o{ INVOICE : "is billed by"
    PLAN_PRICE ||--o{ INVOICE : "prices"

    %% Notes
    MEMBER |o--o{ NOTE : "is described by"
    COMPANY |o--o{ NOTE : "is described by"

    %% Staff accountability
    STAFF ||--o{ PLAN_PRICE : "sets"
    STAFF ||--o{ NOTE : "writes"
```

### Relationships and cardinality

| Relationship | Cardinality | Notes |
|---|---|---|
| Company – Member | 1 : 0..N, member side optional | A freelancer has no company. |
| Member – Plan | **M : N over time** | A member has exactly one plan on any date and one or more over their life. A plan is held by any number of members. |
| Plan – Feature | **M : N** | A plan includes several features, and a feature belongs to several plans. This is how the virtual office fits without a rebuild (A-11). |
| Plan – Price | 1 : 1..N over time | Exactly one price version is valid for a plan on any date. |
| Member – Booking | 1 : 0..N | |
| Resource – Booking | 1 : 0..N | No two bookings of one resource may overlap. |
| Member – Invoice | 1 : 0..N | At most one invoice per member per billing month. |
| Price version – Invoice | 1 : 0..N | The invoice records the plan and fee it was raised under, and that price must belong to the member's plan on the invoice date (section 5). |
| Member / Company – Note | 1 : 0..N | Each note is about exactly one member **or** one company. |
| Staff – Price / Note | 1 : 0..N | Who set a price or wrote a note. Staff also record plan changes, which the logical model holds on the member-plan period. |

The audit requirement ("who changed a booking or price, and when") is a technical concern, not a business entity. It appears as `AUDIT_LOG` in the logical ERD.

---

## 4. Logical ERD

From conceptual to logical, three tables are added:

| Table | Why it exists |
|---|---|
| `MEMBER_PLAN` | Resolves Member – Plan (M:N over time). Each row is one period a member held one plan, with the staff member who recorded it. |
| `PLAN_FEATURE` | Resolves Plan – Feature (M:N). |
| `AUDIT_LOG` | Technical table for the audit need: who changed a booking or price, and when. |

Keys: PK = primary key, FK = foreign key, UK = unique. `[)` ranges are half-open: they include the start and exclude the end.

```mermaid
erDiagram
    STAFF {
        int staff_id PK
        text display_name "NOT NULL, e.g. Manager"
        text role "NOT NULL"
    }
    COMPANY {
        int company_id PK
        text name UK "NOT NULL"
    }
    MEMBER {
        int member_id PK
        text first_name "NOT NULL"
        text last_name "NULL when not recorded"
        text email UK "unique on lower(email)"
        int company_id FK "NULL = freelancer"
        boolean bills_to_company "true requires company_id"
        date joined_on "NOT NULL"
        date left_on "first day no longer a member"
        text status "generated from left_on: ACTIVE or LEFT"
    }
    PLAN {
        int plan_id PK
        text code UK "FLEX, RESIDENT, STUDIO, ..."
        text name "NOT NULL"
    }
    FEATURE {
        text feature_code PK "DESK_ACCESS, ROOM_ACCESS, BUSINESS_ADDRESS, MAIL_HANDLING"
        text description "NOT NULL"
    }
    PLAN_FEATURE {
        int plan_id PK, FK
        text feature_code PK, FK
    }
    PLAN_PRICE {
        int plan_price_id PK
        int plan_id FK
        numeric monthly_fee "GHS, >= 0"
        int included_room_hours ">= 0"
        numeric extra_room_hour_fee "GHS, >= 0"
        daterange valid_during "no overlap per plan"
        int set_by_staff_id FK
        timestamp set_at
    }
    MEMBER_PLAN {
        int member_plan_id PK
        int member_id FK
        int plan_id FK
        daterange valid_during "no overlap per member"
        int recorded_by_staff_id FK
        timestamp recorded_at
    }
    RESOURCE {
        int resource_id PK
        text name UK "Room A, Desk 1, ..."
        text resource_type "ROOM or DESK"
    }
    BOOKING {
        int booking_id PK
        int member_id FK
        int resource_id FK
        tsrange booked_during "whole hours, no overlap per resource"
        timestamp created_at
    }
    INVOICE {
        int invoice_id PK
        text invoice_no UK "INV-001"
        int member_id FK
        date billing_month "first day of month"
        date issued_on "NOT NULL"
        int plan_price_id FK "price version used"
        numeric amount "GHS, as issued, >= 0"
        text status "ISSUED or PAID"
    }
    NOTE {
        int note_id PK
        int member_id FK "exactly one of member_id or company_id"
        int company_id FK
        jsonb body "JSON object"
        int written_by_staff_id FK
        timestamp written_at
    }
    AUDIT_LOG {
        bigint audit_id PK
        text table_name "booking, plan_price"
        text row_pk
        text action "INSERT, UPDATE, DELETE"
        jsonb old_row
        jsonb new_row
        text changed_by "from app.user session setting"
        timestamp changed_at
    }

    COMPANY ||--o{ MEMBER : "company_id"
    MEMBER ||--o{ MEMBER_PLAN : "member_id"
    PLAN ||--o{ MEMBER_PLAN : "plan_id"
    PLAN ||--o{ PLAN_PRICE : "plan_id"
    PLAN ||--o{ PLAN_FEATURE : "plan_id"
    FEATURE ||--o{ PLAN_FEATURE : "feature_code"
    MEMBER ||--o{ BOOKING : "member_id"
    RESOURCE ||--o{ BOOKING : "resource_id"
    MEMBER ||--o{ INVOICE : "member_id"
    PLAN_PRICE ||--o{ INVOICE : "plan_price_id"
    MEMBER |o--o{ NOTE : "member_id"
    COMPANY |o--o{ NOTE : "company_id"
    STAFF ||--o{ MEMBER_PLAN : "recorded_by_staff_id"
    STAFF ||--o{ PLAN_PRICE : "set_by_staff_id"
    STAFF ||--o{ NOTE : "written_by_staff_id"
```

### Normalisation notes (full argument in [DESIGN.md](DESIGN.md#1-normalisation))

- **1NF:** one value per column. A multi-hour booking is a single range, not a list of hours. Notes are a JSON *document* about one subject, stored as one value. They are never searched as if they were columns.
- **2NF:** every table has a single-column surrogate PK, except `plan_feature`, whose two key columns are its only columns. So there are no partial dependencies.
- **3NF:** member details depend only on `member`, plan pricing only on `plan_price`, plan membership only on `member_plan`.
  - `member.status` is a **generated column** computed from `left_on`, not a value stored on its own. Since it can't be set independently, the two can never disagree (A-29).
  - `invoice` stores `plan_price_id` but **not** `plan_id` or a member-plan period. The plan comes from the price version (`plan_price.plan_id`), and the period comes from the date. This avoids a transitive dependency. Because no FK can say "this price belongs to the plan held on that date", a trigger enforces it (section 5, A-23).
- **The stored invoice amount is intentional, not a denormalisation slip.** An issued invoice is a legal document. Its amount is a fact as issued and must not change if prices or usage are corrected later. The reconciliation view (improvement) checks it against the price and usage.

### Referential actions (each one is a business rule)

| FK | ON DELETE | Business reason |
|---|---|---|
| `member.company_id` | RESTRICT | A company with members can't vanish; members must be moved first. |
| `member_plan.member_id`, `booking.member_id`, `invoice.member_id` | RESTRICT | History must survive. Members **leave** (`status = LEFT`, `left_on`), they are not deleted. |
| `member_plan.plan_id`, `plan_price.plan_id`, `plan_feature.plan_id` | RESTRICT | A plan anyone has ever held or been priced at is part of history. Retire it by giving it no new price version. |
| `invoice.plan_price_id` | RESTRICT | An issued invoice must always be explainable. |
| `booking.resource_id` | RESTRICT | A room with bookings can't disappear from utilisation history. |
| `plan_feature.feature_code` | RESTRICT | A feature in use by a plan can't be removed. |
| `note.member_id`, `note.company_id` | **CASCADE** | Notes are informal context about the subject, not financial or booking history. If a subject is ever truly erased (e.g. a data-protection request), its notes go with it. |
| `*_staff_id` | RESTRICT | The record of who did something can't be orphaned. |
| All FKs | ON UPDATE: no action | Surrogate keys never change. |

---

## 5. Business rules and where they are enforced

| Rule | Mechanism (database, not application) |
|---|---|
| **No resource booked twice for the same hour** | `EXCLUDE USING gist (resource_id WITH =, booked_during WITH &&)` on `booking` (needs `btree_gist`). |
| Bookings are whole hours | CHECK: start and end are on the hour, end > start, bounds `[)`, not unbounded. |
| One plan per member at any date | `EXCLUDE USING gist (member_id WITH =, valid_during WITH &&)` on `member_plan`. |
| One price per plan at any date | `EXCLUDE USING gist (plan_id WITH =, valid_during WITH &&)` on `plan_price`. |
| A member may only book a resource type their plan allows (a virtual-office member can't take a desk) | Trigger on `booking`: the member's plan on the booking date must include `DESK_ACCESS` (desks) or `ROOM_ACCESS` (rooms). |
| One invoice per member per month | `UNIQUE (member_id, billing_month)`, with `billing_month` the first day of its month. |
| An invoice's price belongs to the plan the member held when it was raised | Trigger on `invoice` (BEFORE INSERT/UPDATE): refuses the row unless `plan_price.plan_id` equals the plan in the member's `member_plan` period containing `issued_on`, **and** `issued_on` falls within the price version's `valid_during`. The reconciliation view `hub.invoice_reconciliation` (improvement, `sql/05_improvement.sql`) adds a second layer: it reports any invoice whose **amount** differs from the fee plus overage (A-23, A-28). |
| One identity per email | `UNIQUE INDEX ON member (lower(email))`. |
| Billing to a company requires a company | CHECK `NOT bills_to_company OR company_id IS NOT NULL`. |
| Leaving is consistent | `status` is generated from `left_on`, so they can't disagree. CHECK `left_on >= joined_on`. |
| A member holds plans and books only while a member (A-29) | Setting `left_on` closes the open `member_plan` period at that date (AFTER trigger on `member`). A plan period running past `left_on` is refused (`member_plan_within_membership`), and so is a booking with any time on or after it (`booking_member_left`). |
| A note has exactly one subject | CHECK `num_nonnulls(member_id, company_id) = 1`. |
| Money and hours are never negative | CHECKs on fees, hours, amounts. |
| Who changed a booking or price, and when | AFTER INSERT/UPDATE/DELETE triggers on `booking` and `plan_price` write `audit_log`, taking the actor from the `app.user` session setting. A change with no valid actor is refused, and `audit_log` is append-only (A-25 to A-27). |

---

## 6. How the model answers each business question

| Question | Path through the model |
|---|---|
| Q1. Room utilisation in February, including unbooked rooms | `resource` (ROOM) **LEFT JOIN** February `booking` hours ÷ available hours (weekdays 09:00–17:00 in February, generated with `generate_series`). The query starts from `resource`, so a room with no bookings shows 0%. The sample data has no unbooked room (A-22), so this case is tested by adding a room inside a rolled-back transaction. |
| Q2. Revenue per member, January and February | `member` **LEFT JOIN** `invoice` for those billing months, summed per month. |
| Q3. Members booking fewer room hours than their plan includes | `member` → `member_plan` valid in February → `plan_price` valid then (`included_room_hours`), **LEFT JOIN** February ROOM `booking` hours. Members with zero hours (Efua) still appear. A member who left before the month ended holds no plan on its last day, so isn't listed (A-29). |
| Q4. Zainab's January invoice dispute | `invoice` → `plan_price` → `plan` gives the plan and fee as raised. `member_plan` around `issued_on` shows the RESIDENT → FLEX change on 2025-02-01 that explains February's lower amount. |
| Q5. Plan on a given date | `member_plan` where the date falls inside `valid_during` (`@>`). |

---

## 7. Ambiguity log

Each item is something the brief or data left unclear, with the decision and why. Decisions with listed alternatives were chosen by the project owner from those options. Items with no alternatives (A-19, A-20) follow directly from the data.

Entries A-01 to A-23 were settled before the schema was written (A-09 and A-15 later gained cross-references only). A-24 to A-29 were added during the build, each in the commit that implemented it.

| ID | Ambiguity | Decision | Why | Alternatives considered |
|---|---|---|---|---|
| A-01 | How to store bookings so a double booking is impossible | One row per booking with a `tsrange`, plus an **exclusion constraint** and whole-hour CHECKs | It blocks *any* overlap, including multi-hour bookings, in a single declarative constraint. One row per hour with UNIQUE would let a multi-hour booking fall apart into unrelated rows. | Row per hour + UNIQUE; booking header + hour child table |
| A-02 | Which of the two Room A bookings at 2025-02-20 11:00 is real | **Keep #44 (Nii), reject #45 (Zainab)**, and report #45 to the manager | The lower ID was presumably entered first (first come, first served). Inventing a different room would store a fact we don't have. Effect: Zainab's February room hours are 1, not 2. | Keep #45; move #45 to Room B |
| A-03 | Q3 "fewer hours than their plan includes": which hours count | **Room hours only** | Plans define *included room hours*. Desk use is not part of that allowance. | Count room and desk hours |
| A-04 | Start date of each member's first plan (never recorded) | **2024-12-01** | A date before the first invoiced month (January 2025), so Q5 works for any date in the data. Logged as an assumption, not a fact. | 2025-01-01; NULL meaning unknown |
| A-05 | Efua's name and company (only her email is known) | `first_name = 'Efua'`, `last_name` NULL, no company | Store only what is evidenced. `greenghana.org` *suggests* a company but proves nothing. | Placeholder full name; infer company from domain |
| A-06 | When invoices are raised (no date in `invoices.csv`) | **The last day of the billing month** | It is the only reading consistent with every invoice. Bright's January invoice is STUDIO (changed 01-15), Zainab's is RESIDENT (changed 02-01). | First of month (contradicts Bright's 2000) |
| A-07 | Opening hours (weekdays 09:00–17:00): rule or reporting assumption | **Not enforced in the schema.** Used only in Q1's availability calculation. | It defines availability for utilisation. Opening hours can change (e.g. Saturday opening) without needing a migration. | CHECK constraint on weekdays and hours |
| A-08 | What an invoice stores | **Amount as issued + `plan_price_id`** (member, issued date, status) | The amount is a legal fact as issued. The price version pins plan and fee, and the plan period is found by date. This avoids a transitive dependency (3NF). Consistency with the member's plan is enforced by a trigger (A-23). | Composite FKs to member plan; no FKs, derive everything by date; invoice lines |
| A-09 | Where the free-form notes live | **A `note` table in PostgreSQL with a JSONB body**, about a member or a company | Varied shape without a second system. Still joinable and backed up with everything else. Recurring rules become real columns (`bills_to_company`). Full argument in [DESIGN.md](DESIGN.md#3-where-the-free-form-notes-live). | TEXT body; separate document store |
| A-10 | Price history ("who changed a price and when") | **`plan_price` versions with validity periods**, plus audit | An old invoice must be explainable after a price change, and the actor is recorded. | Overwrite price + audit only (loses easy reconstruction) |
| A-11 | How the virtual office fits without a rebuild | **`feature` + `plan_feature` (M:N).** Existing plans get DESK_ACCESS + ROOM_ACCESS. A virtual plan gets BUSINESS_ADDRESS + MAIL_HANDLING (and ROOM_ACCESS if the Hub chooses). | A new kind of plan is new **rows**, not new columns or tables. Mail-item tracking, if needed later, is a purely additive table. | Category + boolean columns; subtype tables |
| A-12 | May a member without DESK_ACCESS book a desk | **No. Enforced by a booking trigger** checking the plan in force on the booking date | It's the business meaning of "no physical desk", and the database should enforce it, not staff memory. No sample booking is affected. | Document only; defer until launch |
| A-13 | How "who changed it" is recorded | A **`staff`** table referenced by FK. The audit actor comes from the `app.user` session setting, which the application sets per transaction. | Free text splits one person into many. The DB login is shared by the app, so `current_user` would show everyone as the same user. | Free-text name; database role |
| A-14 | "Freelance" in the company column | Means **no company** (`company_id` NULL) | A fake "Freelance" company would group unrelated people as one customer. | Real "Freelance" company row |
| A-15 | Can members be deleted | **No (RESTRICT).** Members leave by setting `left_on`; `status` follows (A-29). Notes CASCADE. | Bookings, invoices and plans are history the business must keep. | CASCADE; SET NULL |
| A-16 | How the audit trail is built | **A generic `audit_log`** (old/new row as JSONB, actor, time), filled by **triggers** on `booking` and `plan_price` | The database records every change, including ones made outside the Java app. | Per-table history tables; app-written audit rows |
| A-17 | Case-insensitive email uniqueness | **Unique index on `lower(email)`** | It fixes F2 with no extra extension. | `citext`; CHECK lowercase + UNIQUE |
| A-18 | Timestamp type for bookings | **`timestamp` (local time)** | One site in Ghana (UTC+0, no DST). Weekday and hour logic stays direct. | `timestamptz` |
| A-19 | Name of the person in `changed_by = Manager` | A staff row with `display_name = 'Manager'`, `role = 'MANAGER'` | It's the only identity the data gives. | n/a |
| A-20 | Invoice statuses | **ISSUED, PAID** only | They're the only values in the data. More (e.g. VOID) can be added to the CHECK later if needed. | n/a |
| A-21 | Efua's plan: she is not in `plan_changes.csv`, and no file states her plan | **Inferred STUDIO, from 2024-12-01** (the A-04 start date), open-ended | Both her invoices are 2000 GHS, which matches only the STUDIO monthly fee, and with no plan change logged she held one plan throughout. This is an **inference** to confirm with the manager, not a recorded fact. Without it, Q3 couldn't compare her (zero) hours to an allowance, and Q5 would return nothing for her. | STUDIO from 2025-01-01 (inconsistent with A-04); no plan period recorded |
| A-22 | The full room and desk inventory: is there a room nobody booked? | **The resource list is Room A, Room B, Desk 1, Desk 2 and Desk 3, taken from `bookings.csv`.** No source (brief, business questions, README or CSVs) names any other room, so none is invented. The full inventory is a question for the manager. | Q1 must include unbooked rooms. The query guarantees this by starting from `resource` with a LEFT JOIN, so any room added later shows 0%. The case is tested by inserting a room inside a rolled-back transaction, which keeps invented data out of the business records. | Seed a clearly-marked test room; hold until the reviewer confirms a room list |
| A-23 | Nothing in the FKs forces an invoice's price version to belong to the plan the member held on the invoice date | **A trigger on `invoice`** refuses the row unless the price version's plan matches the member's plan on `issued_on` and the price is valid on that date. **The reconciliation view** (improvement) also reports any invoice whose amount differs from the fee plus overage. | The trigger makes a mismatched invoice impossible to store. The view catches the separate case where the plan is right but the amount is wrong. An FK alone can't express a date-dependent rule. | Reconciliation view only (allows bad rows); composite FKs with a redundant `plan_id` (still can't check the date) |
| A-24 | What happens to existing bookings when a member's plan changes to one without the needed feature (e.g. a resident moving to a virtual office while holding future desk bookings) | **The access rule is checked only when a booking is created or changed.** A later plan change does not re-check or cancel existing bookings. Any conflicts are found with a query. | A plan change should never silently invalidate bookings. Staff decide what to do with them. Blocking the plan change instead would force staff to cancel bookings first. This is a known limit of the rule. | Also block the plan change with a trigger on `member_plan` |
| A-25 | Whose name goes in the audit, and what if none is given | **`app.user` must be set** for every change to an audited table, and must be an existing `staff.display_name` or `system:<job>` (e.g. `system:seed`). Otherwise the change is **refused**. The application sets it per transaction with `set_config('app.user', ?, true)`. | "Who changed it" must always have an answer, and a typo like "Manger" must not invent a new person. The log itself stores text with no FK, so entries outlive staff changes (A-16). | Fall back to the database login (shared, so meaningless); record "unknown"; accept any text |
| A-26 | Which changes are audited | **`booking` and `plan_price`**: INSERT, UPDATE and DELETE. Updates that change nothing are not logged. | Exactly what the brief names ("when a booking or a price is changed"). Plan changes already carry who and when on `member_plan`. Skipping no-op updates keeps the trail to real changes. | Also audit `invoice`; also `invoice` and `member_plan`; log every update |
| A-27 | Can the audit trail itself be changed | **No: `audit_log` is append-only.** Triggers refuse UPDATE, DELETE and TRUNCATE. | A trail anyone can rewrite proves nothing. Permissions alone wouldn't help in the lab, which connects as a superuser. Rebuilding the whole schema (`01_schema.sql`) still replaces it deliberately. | Permissions only (REVOKE); no protection |
| A-28 | Reconciliation: which plan's allowance an invoice's room hours count against, when the plan changed mid-month (e.g. Bright, 15 Jan) | **The plan held on the issue date.** All room hours booked in the billing month count against that plan's included hours, and overage is priced at its extra-hour fee. | It is the price the invoice trigger already pins (A-23) and the rule Q3 uses, and the seed invoices bill the full fee of the issue-date plan. Desk hours never count (A-03). | Pro-rata by plan period, each with its own allowance and fee |
| A-29 | What leaving means for a member's plan and bookings, and what `left_on` means | **`left_on` is the first day the member is no longer a member** (half-open, like every period here). Setting it closes the open plan period at that date. A plan period may not run past it, and no booking may hold time on or after it. Bookings already made for after the date are **kept** for staff to review, as in A-24. A plan starting on or after the date must be removed before the member can leave. `status` is **generated** from `left_on`. | Without this, a member marked LEFT kept an open plan, could still book, and appeared in Q3 as paying for a plan. Q3 and Q5 now follow from plan history alone. Generating `status` removes a column that depended on another non-key column (3NF). | Enforce in Java `markLeft` only (other clients could bypass it); `left_on` as the last day (mixes inclusive dates into a half-open model); cancel later bookings automatically; keep `status` as a stored column with a CHECK |
