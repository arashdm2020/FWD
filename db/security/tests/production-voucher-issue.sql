\set ON_ERROR_STOP on
-- Disposable database only. Results and balances roll back.
BEGIN;
INSERT INTO public.users (environment,brand_id,id,username,display_name)
VALUES ('production','fwd','20000000-0000-4000-8000-000000000011','issuetest','Issue Test');
INSERT INTO public.wallets (environment,brand_id,user_id)
VALUES ('production','fwd','20000000-0000-4000-8000-000000000011');
INSERT INTO public.ledger_accounts (environment,brand_id,owner_id,purpose,currency,balance)
VALUES ('production','fwd','20000000-0000-4000-8000-000000000011','wallet','USD',100000000);
INSERT INTO public.sessions (environment,brand_id,digest,user_id,expires_at)
VALUES ('production','fwd',sha256(convert_to(repeat('C',43),'UTF8')),
    '20000000-0000-4000-8000-000000000011',clock_timestamp()+interval '10 minutes');
-- Explicit synthetic FX policy for the disposable acceptance database only.
INSERT INTO public.voucher_policies VALUES ('production','fwd',1,100,false,9,10,clock_timestamp()+interval '1 hour');

SET LOCAL ROLE fwd_runtime;
DO $$
DECLARE
    issued jsonb;
    retry jsonb;
    token text := repeat('C',43);
    -- Opaque test material, never a real voucher code or key.
    material bytea := sha256(convert_to('disposable fixture','UTF8'));
    envelope bytea := decode(repeat('ab',112),'hex');
BEGIN
    BEGIN
        PERFORM public.issue_wallet_voucher(repeat('Z',43),'issue-test','USD',10000000,
            'standard',30,1,material,envelope,'FWD-••••-1234','TR-00000011-001-01-00001');
        RAISE EXCEPTION 'Invalid session accepted';
    EXCEPTION WHEN invalid_authorization_specification THEN NULL;
    END;
    IF has_table_privilege(current_user,'public.vouchers','INSERT') OR
       has_any_column_privilege(current_user,'public.vouchers','INSERT') OR
       has_column_privilege(current_user,'public.ledger_accounts','balance','UPDATE') THEN
        RAISE EXCEPTION 'Direct write privilege retained';
    END IF;
    issued := public.issue_wallet_voucher(token,'issue-test','USD',10000000,
        'standard',30,1,material,envelope,'FWD-••••-1234','TR-00000011-001-01-00001');
    retry := public.issue_wallet_voucher(token,'issue-test','USD',10000000,
        'standard',30,2,sha256(material),envelope,'FWD-••••-1235','TR-00000011-001-01-00002');
    IF issued IS DISTINCT FROM retry OR issued->>'net'<>'10.000000' THEN
        RAISE EXCEPTION 'Idempotency or receipt mismatch';
    END IF;
    BEGIN
        PERFORM public.issue_wallet_voucher(token,'issue-test','USD',11000000,
            'standard',30,1,material,envelope,'FWD-••••-1234','TR-00000011-001-01-00003');
        RAISE EXCEPTION 'Changed intent accepted';
    EXCEPTION WHEN raise_exception THEN
        IF SQLERRM<>'idempotency_conflict' THEN RAISE; END IF;
    END;
    BEGIN
        PERFORM public.issue_wallet_voucher(token,'overspend','USD',100000000,
            'standard',30,1,sha256(material),envelope,'FWD-••••-1234','TR-00000011-001-01-00004');
        RAISE EXCEPTION 'Overspend accepted';
    EXCEPTION WHEN raise_exception THEN
        IF SQLERRM<>'insufficient_funds' THEN RAISE; END IF;
    END;
END;
$$;
RESET ROLE;
SET CONSTRAINTS ALL IMMEDIATE;
DO $$
BEGIN
    IF (SELECT count(*) FROM public.vouchers)<>1
       OR (SELECT count(*) FROM public.voucher_results)<>1
       OR (SELECT count(*) FROM public.voucher_events)<>1
       OR (SELECT count(*) FROM public.financial_outbox)<>1
       OR (SELECT count(*) FROM public.ledger_entries)<>2
       OR (SELECT balance FROM public.ledger_accounts WHERE purpose='wallet' AND currency='USD')<>90000000
       OR (SELECT balance FROM public.ledger_accounts WHERE purpose='voucher' AND currency='USD')<>10000000
       OR (SELECT consumed FROM public.usage_buckets WHERE kind='issuance')<>10000000
       OR (SELECT sum(balance) FROM public.ledger_accounts WHERE currency='USD')<>100000000
    THEN RAISE EXCEPTION 'Voucher issuance conservation failure'; END IF;
END;
$$;
ROLLBACK;
