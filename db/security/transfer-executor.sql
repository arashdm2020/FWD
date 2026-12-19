-- Dedicated production transfer execution principal.
-- Candidate provisioning contract.
-- Do not apply to the operational database yet.

BEGIN;

CREATE ROLE fwd_transfer_executor
    NOLOGIN
    NOINHERIT
    NOSUPERUSER
    NOCREATEDB
    NOCREATEROLE
    NOREPLICATION
    NOBYPASSRLS;

GRANT USAGE ON SCHEMA public
TO fwd_transfer_executor;

REVOKE CREATE ON SCHEMA public
FROM fwd_transfer_executor;

GRANT SELECT ON
    public.users,
    public.sessions,
    public.wallets,
    public.vip_grants,
    public.financial_policies,
    public.active_financial_policies,
    public.transfer_previews,
    public.transfers,
    public.ledger_accounts,
    public.journals,
    public.ledger_entries,
    public.operation_results,
    public.public_financial_references
TO fwd_transfer_executor;

-- PostgreSQL row-level locking requires UPDATE privilege.
-- The executor is inaccessible through direct login or
-- runtime role membership.

GRANT UPDATE (id)
ON public.users
TO fwd_transfer_executor;

GRANT UPDATE (enabled)
ON public.wallets
TO fwd_transfer_executor;

GRANT UPDATE (version)
ON public.active_financial_policies
TO fwd_transfer_executor;

GRANT UPDATE (reserved)
ON public.ledger_accounts
TO fwd_transfer_executor;

GRANT INSERT (
    environment,
    brand_id,
    kind,
    reference,
    corrects
)
ON public.journals
TO fwd_transfer_executor;

GRANT UPDATE (posted)
ON public.journals
TO fwd_transfer_executor;

GRANT INSERT ON
    public.ledger_entries,
    public.transfers,
    public.operation_results,
    public.financial_outbox,
    public.public_financial_references
TO fwd_transfer_executor;

-- The ordinary runtime must not execute arbitrary postings.

REVOKE INSERT, UPDATE, DELETE, TRUNCATE
ON public.journals
FROM fwd_runtime;

REVOKE INSERT (
    environment,
    brand_id,
    kind,
    reference,
    corrects
)
ON public.journals
FROM fwd_runtime;

REVOKE UPDATE (posted)
ON public.journals
FROM fwd_runtime;

REVOKE INSERT, UPDATE, DELETE, TRUNCATE
ON public.ledger_entries,
   public.transfers,
   public.operation_results,
   public.financial_outbox,
   public.public_financial_references
FROM fwd_runtime;

REVOKE UPDATE (reserved)
ON public.ledger_accounts
FROM fwd_runtime;

DO $$
BEGIN
    IF pg_has_role(
        'fwd_runtime',
        'fwd_transfer_executor',
        'MEMBER'
    ) THEN
        RAISE EXCEPTION
            'Runtime must not inherit transfer executor';
    END IF;

    IF has_table_privilege(
        'fwd_runtime',
        'public.ledger_entries',
        'INSERT'
    ) THEN
        RAISE EXCEPTION
            'Runtime retains ledger posting privileges';
    END IF;

    IF has_any_column_privilege(
        'fwd_runtime',
        'public.journals',
        'INSERT'
    ) THEN
        RAISE EXCEPTION
            'Runtime retains journal creation privileges';
    END IF;

    IF has_any_column_privilege(
        'fwd_runtime',
        'public.journals',
        'UPDATE'
    ) THEN
        RAISE EXCEPTION
            'Runtime retains journal update privileges';
    END IF;

    IF has_column_privilege(
        'fwd_transfer_executor',
        'public.ledger_accounts',
        'balance',
        'UPDATE'
    ) THEN
        RAISE EXCEPTION
            'Transfer executor can mutate balances directly';
    END IF;

    RAISE NOTICE 'Transfer privilege boundary verified';
END;
$$;

COMMIT;
