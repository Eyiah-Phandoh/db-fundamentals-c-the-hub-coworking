# The Hub Coworking: database and data-access layer

A PostgreSQL database for The Hub, a coworking space, built from the messy CSV exports in `data/`. It includes the SQL that answers the business questions, a Java JDBC data-access layer over it, and a runnable demo.

**The headline rule:** a room or desk can never be double-booked. The database refuses it, with a constraint that holds for every client.

## What's where

| Hand-in item (lab brief) | Where |
|---|---|
| 1. Data model: ERDs and ambiguity log | [MODEL.md](MODEL.md): needs, data-quality findings F1–F11, conceptual and logical ERDs, rules, ambiguity log A-01–A-29 |
| 2. Schema (DDL) and seed data | [sql/01_schema.sql](sql/01_schema.sql), [sql/02_audit.sql](sql/02_audit.sql), [sql/03_seed.sql](sql/03_seed.sql), all run by [sql/build.sql](sql/build.sql) |
| 3. SQL answers to [BUSINESS_QUESTIONS.md](BUSINESS_QUESTIONS.md) | [sql/04_business_questions.sql](sql/04_business_questions.sql): each answer with a one-line note |
| 4. Java data-access layer (Member, Booking) and demo | [src/main/java/org/amalitech/hub](src/main/java/org/amalitech/hub): `member/`, `booking/`, `HubDemo.java` |
| 5. Design rationale | [DESIGN.md](DESIGN.md) |
| 5. Improvement beyond the brief | [IMPROVEMENT.md](IMPROVEMENT.md) and [sql/05_improvement.sql](sql/05_improvement.sql): invoice reconciliation view, with a per-member booking index as a supporting change |

## Prerequisites

| Tool | Version used | Notes |
|---|---|---|
| PostgreSQL | 18 | The `btree_gist` extension ships with it; the schema enables it |
| JDK | 21 or newer | The code compiles to Java 21; built here with JDK 25 |
| Maven | 3.9 or newer | Dependencies: the PostgreSQL JDBC driver and JUnit 5 |

`psql` must be on your `PATH`. On Windows it's in `C:\Program Files\PostgreSQL\18\bin`.

## One-time setup

**1. Create the database** (as the `postgres` user):

```powershell
psql -h localhost -U postgres -c "CREATE DATABASE hub_coworking"
```

**2. Give the Java code your connection settings.** Copy the example file and fill in your password:

```powershell
Copy-Item db.example.properties db.local.properties
```

`db.local.properties` is gitignored, so the password never reaches the repository. Instead of the file, you can set `HUB_DB_URL`, `HUB_DB_USER` and `HUB_DB_PASSWORD`; environment variables win over the file.

**3. (Optional) Stop `psql` asking for the password.** Create a `.pgpass` file in the repository root (also gitignored) containing:

```
localhost:5432:*:postgres:YOUR_PASSWORD
```

The `*` matches any database, so the line covers `hub_coworking` and the `CREATE DATABASE` command above, which connects to `postgres`.

Then point `psql` at it for the session:

```powershell
$env:PGPASSFILE = "$PWD\.pgpass"
```

## Build the database

Run every command from the **repository root**: the seed reads `data/*.csv` with relative paths.

```powershell
psql -h localhost -U postgres -d hub_coworking -v ON_ERROR_STOP=1 -f sql/build.sql
```

This drops and rebuilds the `hub` schema, then runs four parts in order:
1. the schema;
2. the audit trail;
3. the seed from the CSVs, which prints a summary, including the one double booking it rejected from the exports;
4. the improvement.

Run it again at any time for a clean database.

## Answer the business questions

```powershell
psql -h localhost -U postgres -d hub_coworking -f sql/04_business_questions.sql
```

The inputs default to the brief's examples. Override any of them with `-v`:

```powershell
psql -h localhost -U postgres -d hub_coworking -v month=2025-01-01 -v member_email=nii@armahdigital.com -v plan_email=zainab@sahelfoods.com -v on_date=2025-02-10 -f sql/04_business_questions.sql
```

| Variable | Used by | Default |
|---|---|---|
| `month` | Q1–Q4 (first day of the month) | `2025-02-01` |
| `member_email` | Q4 | `zainab@sahelfoods.com` |
| `plan_email` | Q5 | `bright@voltalabs.com` |
| `on_date` | Q5 | `2025-01-10` |

Values are passed as quoted literals (`:'month'`), never pasted into the SQL.

The file is written for `psql` (it uses psql variables, `\if` and `\echo`). To run one query in another client such as IntelliJ, DBeaver or pgAdmin, copy its `SELECT` and replace each `:'variable'` with a quoted literal from the table above, e.g. `'2025-02-01'`.

## Run the tests

### SQL checks

Each suite runs in a transaction that is rolled back, and prints `PASS` per check. If a check fails, the suite stops with `FAIL` and what it expected.

```powershell
psql -h localhost -U postgres -d hub_coworking -v ON_ERROR_STOP=1 -f sql/tests/schema_tests.sql
psql -h localhost -U postgres -d hub_coworking -v ON_ERROR_STOP=1 -f sql/tests/audit_tests.sql
psql -h localhost -U postgres -d hub_coworking -v ON_ERROR_STOP=1 -f sql/tests/seed_checks.sql
psql -h localhost -U postgres -d hub_coworking -v ON_ERROR_STOP=1 -f sql/tests/query_checks.sql
psql -h localhost -U postgres -d hub_coworking -v ON_ERROR_STOP=1 -f sql/tests/reconciliation_checks.sql
psql -h localhost -U postgres -d hub_coworking -v ON_ERROR_STOP=1 -f sql/tests/virtual_office_check.sql
```

| Suite | Checks | What it proves |
|---|---|---|
| `schema_tests.sql` | 45 | Every constraint, trigger and referential action, including double bookings refused and members who left |
| `audit_tests.sql` | 22 | Changes are audited with a valid actor; the log is append-only |
| `seed_checks.sql` | 38 | The seed matches the exports, with every data-quality decision applied |
| `query_checks.sql` | 15 | Q1–Q5 give the hand-computed answers, including a room nobody booked, a member with no invoices, a member who left, and Q3's desk and all hours |
| `reconciliation_checks.sql` | 12 | The improvement: wrong invoice amounts are flagged; the index is used |
| `virtual_office_check.sql` | 11 | The virtual office launches with rows only, with no schema change |

### Java tests

These need the database built and the settings from setup step 2.

```powershell
mvn verify
```

You should see 75 tests: unit tests, plus integration tests against the seeded database. Every integration test rolls back, so the database is unchanged afterwards.

## Run the demo

```powershell
mvn compile exec:java
```

In IntelliJ IDEA you can instead run `org.amalitech.hub.HubDemo`, with the repository root as the working directory. The demo commits real changes as the staff member "Manager", in this order:
1. creates a member and her plan;
2. is refused a duplicate email;
3. books a room;
4. is refused an exact and a partial double booking;
5. reschedules;
6. is refused deleting a member with history, and marks her as left instead;
7. prints the audit trail.

It then removes everything it created, so it can be run again. The audit log keeps the record.

## Measure the index

```powershell
psql -h localhost -U postgres -d hub_coworking -v ON_ERROR_STOP=1 -f sql/perf/booking_member_index.sql
```

This generates 100,000 bookings, prints `EXPLAIN ANALYZE` without and with the index, then rolls back. It takes about 20 seconds. The results are discussed in [IMPROVEMENT.md](IMPROVEMENT.md).

## Repository layout

```
data/                    the CSV exports (input, unchanged)
sql/
  build.sql              builds everything below, in order
  01_schema.sql          tables, constraints, booking and invoice triggers
  02_audit.sql           audit trail: actor check, audit triggers, append-only log
  03_seed.sql            loads data/*.csv through a staging schema
  04_business_questions.sql   answers Q1-Q5
  05_improvement.sql     invoice reconciliation view (+ supporting booking index)
  tests/                 the six SQL check suites
  perf/                  EXPLAIN ANALYZE evidence for the index
src/main/java/org/amalitech/hub/
  config/                DatabaseConfig (db.local.properties + HUB_DB_* overrides)
  db/                    ConnectionFactory, TransactionRunner, AuditActor
  exception/             DataAccessException hierarchy + SqlExceptionTranslator
  member/                Member, MemberDao, JdbcMemberDao
  booking/               TimeSlot, Booking, BookingDao, JdbcBookingDao
  HubDemo.java           the runnable demo
src/test/java/...        JUnit 5 tests (unit + rolled-back integration)
MODEL.md  DESIGN.md  IMPROVEMENT.md  BUSINESS_QUESTIONS.md
db.example.properties    connection settings template (copy to db.local.properties)
```
