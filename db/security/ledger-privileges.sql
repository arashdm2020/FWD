-- Requires dedicated production database and pre-provisioned roles.
-- Execute as the privileged migration/bootstrap principal.
-- This contract assumes the application schema is public.

BEGIN;
-- Independent risk overlay preserves other wallet restrictions.
ALTER TABLE public.wallets ADD COLUMN admin_risk_blocked boolean NOT NULL DEFAULT false;

REVOKE CREATE ON SCHEMA public FROM PUBLIC;
REVOKE CREATE ON SCHEMA public FROM fwd_runtime;

GRANT USAGE ON SCHEMA public
    TO fwd_runtime, fwd_ledger_writer;

REVOKE ALL ON TABLE public.ledger_accounts
    FROM PUBLIC, fwd_runtime, fwd_ledger_writer;

REVOKE ALL ON TABLE public.journals
    FROM PUBLIC, fwd_runtime, fwd_ledger_writer;

REVOKE ALL ON TABLE public.ledger_entries
    FROM PUBLIC, fwd_runtime, fwd_ledger_writer;

-- Runtime account access.
GRANT SELECT ON public.ledger_accounts TO fwd_runtime;

GRANT INSERT (
    environment, brand_id, owner_id, purpose, currency
) ON public.ledger_accounts TO fwd_runtime;

GRANT UPDATE (reserved)
    ON public.ledger_accounts TO fwd_runtime;

-- Runtime journal access.
GRANT SELECT ON public.journals TO fwd_runtime;

GRANT INSERT (
    environment, brand_id, kind, reference, corrects
) ON public.journals TO fwd_runtime;

GRANT UPDATE (posted)
    ON public.journals TO fwd_runtime;

GRANT SELECT, INSERT
    ON public.ledger_entries TO fwd_runtime;

-- Restricted posting principal.
GRANT SELECT ON public.ledger_entries
    TO fwd_ledger_writer;

GRANT SELECT ON public.ledger_accounts
    TO fwd_ledger_writer;

GRANT UPDATE (balance)
    ON public.ledger_accounts TO fwd_ledger_writer;

-- Secure trigger execution.
ALTER FUNCTION public.seal_journal()
    SET search_path = pg_catalog, public, pg_temp;

ALTER FUNCTION public.seal_journal()
    SECURITY DEFINER;

GRANT CREATE ON SCHEMA public TO fwd_ledger_writer;

ALTER FUNCTION public.seal_journal()
    OWNER TO fwd_ledger_writer;

REVOKE CREATE ON SCHEMA public FROM fwd_ledger_writer;

REVOKE ALL ON FUNCTION public.seal_journal()
    FROM PUBLIC, fwd_runtime;


-- Financial reference registry access.
REVOKE ALL ON TABLE public.public_financial_references
    FROM PUBLIC, fwd_runtime;

GRANT SELECT, INSERT
    ON public.public_financial_references
    TO fwd_runtime;

-- Protect journal-related trigger resolution.
ALTER FUNCTION public.register_journal_reference()
    SET search_path = pg_catalog, public, pg_temp;

ALTER FUNCTION public.guard_ledger_entry()
    SET search_path = pg_catalog, public, pg_temp;

ALTER FUNCTION public.require_posted_journal()
    SET search_path = pg_catalog, public, pg_temp;

COMMIT;
