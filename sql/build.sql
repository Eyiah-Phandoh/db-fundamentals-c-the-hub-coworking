-- =====================================================================
-- The Hub Coworking: build the whole database in one command
--
-- Rebuilds the hub schema, its audit trail, the seed data and the
-- improvement (invoice reconciliation view + booking index), in order.
-- Run from the REPOSITORY ROOT (the seed's \copy paths are relative to it):
--   psql -h localhost -U postgres -d hub_coworking -v ON_ERROR_STOP=1 -f sql/build.sql
-- =====================================================================

\set ON_ERROR_STOP on

\echo '== 1/4 schema'
\ir 01_schema.sql
\echo '== 2/4 audit trail'
\ir 02_audit.sql
\echo '== 3/4 seed data'
\ir 03_seed.sql
\echo '== 4/4 improvement: invoice reconciliation + booking index'
\ir 05_improvement.sql
