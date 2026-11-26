\set ON_ERROR_STOP on
BEGIN;
\ir 01_create_schema.sql
\ir 02_create_indexes.sql
\ir 04_views.sql
\ir 05_functions.sql
\ir 06_triggers.sql
\ir 03_insert_data.sql
COMMIT;
