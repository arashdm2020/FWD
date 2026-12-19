BEGIN;

DO $$
BEGIN
    IF NOT EXISTS (
        SELECT 1 FROM pg_roles
        WHERE rolname = 'fwd_voucher_executor'
    ) THEN
        CREATE ROLE fwd_voucher_executor NOLOGIN NOINHERIT;
    END IF;

    IF EXISTS (
        SELECT 1 FROM pg_roles
        WHERE rolname = 'fwd_voucher_executor'
          AND (
              rolcanlogin OR rolsuper OR rolcreaterole
              OR rolcreatedb OR rolreplication
              OR rolbypassrls OR rolinherit
          )
    ) THEN
        RAISE EXCEPTION 'unsafe voucher executor role';
    END IF;

    IF pg_has_role(
        'fwd_runtime',
        'fwd_voucher_executor',
        'MEMBER'
    ) THEN
        RAISE EXCEPTION 'runtime must not inherit voucher executor';
    END IF;
END;
$$;

REVOKE CREATE ON SCHEMA public
FROM fwd_voucher_executor;

GRANT USAGE ON SCHEMA public
TO fwd_voucher_executor;

DO $$
DECLARE
    t record;
    c record;
    privilege_name text;
BEGIN
    FOR t IN
        SELECT tablename
        FROM pg_tables
        WHERE schemaname = 'public'
          AND (
              tablename = 'vouchers'
              OR left(tablename, 8) = 'voucher_'
          )
    LOOP
        EXECUTE format(
            'REVOKE ALL PRIVILEGES ON TABLE public.%I
             FROM PUBLIC, fwd_runtime',
            t.tablename
        );

        FOR c IN
            SELECT column_name
            FROM information_schema.columns
            WHERE table_schema = 'public'
              AND table_name = t.tablename
        LOOP
            EXECUTE format(
                'REVOKE ALL PRIVILEGES (%I)
                 ON TABLE public.%I
                 FROM PUBLIC, fwd_runtime',
                c.column_name, t.tablename
            );

            FOREACH privilege_name IN ARRAY
                ARRAY['INSERT','UPDATE','REFERENCES']
            LOOP
                IF has_column_privilege(
                    'fwd_runtime',
                    format('public.%I', t.tablename),
                    c.column_name,
                    privilege_name
                ) THEN
                    RAISE EXCEPTION
                        'runtime retains column privilege on %.%',
                        t.tablename, c.column_name;
                END IF;
            END LOOP;
        END LOOP;

        FOREACH privilege_name IN ARRAY
            ARRAY['INSERT','UPDATE','DELETE','TRUNCATE','TRIGGER']
        LOOP
            IF has_table_privilege(
                'fwd_runtime',
                format('public.%I', t.tablename),
                privilege_name
            ) THEN
                RAISE EXCEPTION
                    'runtime retains write privilege on %',
                    t.tablename;
            END IF;
        END LOOP;
    END LOOP;
END;
$$;

COMMIT;
