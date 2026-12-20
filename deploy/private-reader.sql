\set ON_ERROR_STOP on
\getenv reader_password FWD_PRIVATE_READER_PASSWORD
CREATE ROLE fwd_private_reader LOGIN NOSUPERUSER NOCREATEDB NOCREATEROLE NOINHERIT PASSWORD :'reader_password';
-- The migrator uses CREATE TABLE IF NOT EXISTS with this exact schema.
CREATE TABLE public.schema_migrations (version text PRIMARY KEY);
GRANT CONNECT ON DATABASE fwd TO fwd_private_reader;
GRANT USAGE ON SCHEMA public TO fwd_private_reader;
GRANT SELECT ON public.schema_migrations TO fwd_private_reader;
