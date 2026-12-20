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
SET CONSTRAINTS ALL DEFERRED;
-- Redemption and cancellation return only the registered owner's liability.
INSERT INTO public.users (environment,brand_id,id,username,display_name)
VALUES ('production','fwd','20000000-0000-4000-8000-000000000012','foreignissue','Foreign Test');
INSERT INTO public.wallets (environment,brand_id,user_id)
VALUES ('production','fwd','20000000-0000-4000-8000-000000000012');
INSERT INTO public.sessions (environment,brand_id,digest,user_id,expires_at)
VALUES ('production','fwd',sha256(convert_to(repeat('D',43),'UTF8')),
    '20000000-0000-4000-8000-000000000012',clock_timestamp()+interval '10 minutes');
SET LOCAL ROLE fwd_runtime;
DO $$
DECLARE
    issued jsonb;
    redeemed jsonb;
    retry jsonb;
    cancelled jsonb;
    token text := repeat('C',43);
    material bytea := sha256(convert_to('another disposable fixture','UTF8'));
    envelope bytea := decode(repeat('ab',112),'hex');
BEGIN
    -- Recover the same ID by replaying its issuance.
    issued := public.issue_wallet_voucher(token,'issue-test','USD',10000000,
        'standard',30,2,material,envelope,'FWD-••••-4321','TR-00000012-001-01-00001');
    IF jsonb_array_length(public.list_owner_vouchers(token))<>1 OR
       jsonb_array_length(public.list_owner_vouchers(repeat('D',43)))<>0 OR
       (public.list_owner_vouchers(token)->0) ?| ARRAY['digest','envelope','code','owner_id']
    THEN RAISE EXCEPTION 'Voucher inventory privacy failure'; END IF;
    BEGIN
        PERFORM public.dispose_wallet_voucher(repeat('D',43),'foreign-redeem','redeem',
            (issued->>'voucherId')::uuid,'TR-00000012-001-01-00002');
        RAISE EXCEPTION 'Foreign voucher accepted';
    EXCEPTION WHEN raise_exception THEN
        IF SQLERRM<>'not_found' THEN RAISE; END IF;
    END;
    redeemed := public.dispose_wallet_voucher(token,'redeem-test','redeem',
        (issued->>'voucherId')::uuid,'TR-00000012-001-01-00003');
    retry := public.dispose_wallet_voucher(token,'redeem-test','redeem',
        (issued->>'voucherId')::uuid,'TR-00000012-001-01-00004');
    IF redeemed IS DISTINCT FROM retry OR redeemed->>'net'<>'10.000000' OR redeemed->>'fee'<>'0.000000' THEN
        RAISE EXCEPTION 'Redemption result mismatch';
    END IF;
    BEGIN
        PERFORM public.dispose_wallet_voucher(token,'redeem-again','redeem',
            (issued->>'voucherId')::uuid,'TR-00000012-001-01-00005');
        RAISE EXCEPTION 'Double redemption accepted';
    EXCEPTION WHEN raise_exception THEN
        IF SQLERRM<>'voucher_disposed' THEN RAISE; END IF;
    END;
    issued := public.issue_wallet_voucher(token,'issue-cancel','USD',5000000,
        'standard',30,1,material,envelope,'FWD-••••-4321','TR-00000012-001-01-00006');
    cancelled := public.dispose_wallet_voucher(token,'cancel-test','cancel',
        (issued->>'voucherId')::uuid,'TR-00000012-001-01-00007');
    IF cancelled->>'status'<>'cancelled' OR cancelled->>'net'<>'5.000000' THEN
        RAISE EXCEPTION 'Cancellation mismatch';
    END IF;
END;
$$;
RESET ROLE;
SET CONSTRAINTS ALL IMMEDIATE;
DO $$
BEGIN
    IF (SELECT count(*) FROM public.vouchers WHERE state IN ('redeemed','cancelled'))<>2
       OR (SELECT balance FROM public.ledger_accounts WHERE purpose='voucher' AND currency='USD')<>0
       OR (SELECT balance FROM public.ledger_accounts WHERE purpose='wallet' AND currency='USD')<>100000000
       OR (SELECT count(*) FROM public.journals)<>4
       OR (SELECT count(*) FROM public.voucher_results)<>4
       OR (SELECT consumed FROM public.usage_buckets WHERE kind='issuance')<>15000000
    THEN RAISE EXCEPTION 'Disposition conservation failure'; END IF;
END;
$$;
ROLLBACK;
