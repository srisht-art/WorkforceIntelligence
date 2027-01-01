\pset pager off
SET default_transaction_read_only = on;

\qecho '## Server and database'
SELECT version(), current_database();

\qecho '## Schemas'
SELECT nspname FROM pg_namespace
WHERE nspname !~ '^pg_' AND nspname <> 'information_schema' ORDER BY 1;

\qecho '## Tables and views'
SELECT table_schema, table_name, table_type FROM information_schema.tables
WHERE table_schema NOT IN ('pg_catalog','information_schema') ORDER BY 1,2;

\qecho '## Approximate row counts'
SELECT schemaname, relname, n_live_tup FROM pg_stat_user_tables ORDER BY 1,2;

\qecho '## Where an employee number column appears'
SELECT table_schema, table_name, column_name FROM information_schema.columns
WHERE column_name ~* 'employee_?(number|no|id)'
  AND table_schema NOT IN ('pg_catalog','information_schema') ORDER BY 1,2;

\qecho '## Roles'
SELECT rolname, rolcanlogin, rolsuper FROM pg_roles WHERE rolname !~ '^pg_' ORDER BY 1;
