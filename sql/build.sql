-- =====================================================================
-- The Hub Coworking: build the whole database in one command
--
-- Rebuilds the hub schema, its audit trail and the seed data, in order.
-- Run from the REPOSITORY ROOT (the seed's \copy paths are relative to it):
--   psql -h localhost -U postgres -d hub_coworking -v ON_ERROR_STOP=1 -f sql/build.sql
-- =====================================================================

\set ON_ERROR_STOP on

\echo '== 1/3 schema'
\ir 01_schema.sql
\echo '== 2/3 audit trail'
\ir 02_audit.sql
\echo '== 3/3 seed data'
\ir 03_seed.sql
