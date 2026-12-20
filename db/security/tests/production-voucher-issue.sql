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
    IF (issued-'newlyIssued') IS DISTINCT FROM retry OR issued->>'net'<>'10.000000' THEN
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
    claim_result jsonb;
    attempt integer;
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
    claim_result := public.claim_received_voucher(repeat('D',43),'claim-test',
        jsonb_build_object('1',encode(sha256(convert_to('disposable fixture','UTF8')),'hex')),
        'TR-00000013-001-01-00001');
    IF claim_result->>'status'<>'pending_owner' OR claim_result->>'voucherId'<>issued->>'voucherId' THEN
        RAISE EXCEPTION 'Claim registration failed';
    END IF;
    IF jsonb_array_length(public.list_owner_vouchers(repeat('D',43)))<>0 THEN
        RAISE EXCEPTION 'Claim changed ownership prematurely';
    END IF;
    FOR attempt IN 1..7 LOOP
        claim_result := public.claim_received_voucher(repeat('D',43),'missing-'||attempt,
            jsonb_build_object('1',encode(sha256(convert_to('missing fixture','UTF8')),'hex')),
            'TR-00000013-001-01-00002');
        IF claim_result->>'error'<>'not_found' THEN RAISE EXCEPTION 'Missing claim result mismatch'; END IF;
    END LOOP;
    claim_result := public.claim_received_voucher(repeat('D',43),'rate-test',
        jsonb_build_object('1',encode(sha256(convert_to('missing fixture','UTF8')),'hex')),
        'TR-00000013-001-01-00003');
    IF claim_result->>'error'<>'voucher_rate_limited' THEN RAISE EXCEPTION 'Claim rate limit failed'; END IF;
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
       OR (SELECT count(*) FROM public.voucher_results)<>5
       OR (SELECT count(*) FROM public.voucher_claims)<>1
       OR (SELECT consumed FROM public.usage_buckets WHERE kind='issuance')<>15000000
    THEN RAISE EXCEPTION 'Disposition conservation failure'; END IF;
END;
$$;
-- Expired synthetic fixtures retain their original liability. The fixture
-- principal adjusts disposable balances solely to avoid changing expiry fields.
SET CONSTRAINTS ALL DEFERRED;
INSERT INTO public.vouchers (environment,brand_id,id,owner_id,beneficiary_id,issuer_id,root_id,
    amount,currency,kind,expires_at,depth,transfer_count,key_version,digest,envelope,masked,admin_blocked)
SELECT 'production','fwd',id,'20000000-0000-4000-8000-000000000011',
    '20000000-0000-4000-8000-000000000011','20000000-0000-4000-8000-000000000011',id,
    5000000,'USD','standard',clock_timestamp()-age,0,0,1,sha256(convert_to(id::text,'UTF8')),
    decode(repeat('cd',112),'hex'),'FWD-••••-4321',blocked
FROM (VALUES
    ('40000000-0000-4000-8000-000000000011'::uuid,interval '1 hour',false),
    ('40000000-0000-4000-8000-000000000012'::uuid,interval '2 hours',true),
    ('40000000-0000-4000-8000-000000000013'::uuid,interval '169 hours',false)
) fixture(id,age,blocked);
UPDATE public.ledger_accounts SET balance=balance-15000000 WHERE purpose='wallet' AND currency='USD';
UPDATE public.ledger_accounts SET balance=balance+15000000 WHERE purpose='voucher' AND currency='USD';
SET CONSTRAINTS ALL IMMEDIATE;
SET CONSTRAINTS ALL DEFERRED;
SET LOCAL ROLE fwd_runtime;
DO $$
DECLARE
    token text := repeat('C',43);
    result jsonb;
BEGIN
    result := public.dispose_wallet_voucher(token,'refund-eligible','refund',
        '40000000-0000-4000-8000-000000000011','TR-00000014-001-01-00001');
    IF result->>'status'<>'refunded' OR result->>'net'<>'5.000000' THEN
        RAISE EXCEPTION 'Eligible refund did not settle';
    END IF;
    result := public.dispose_wallet_voucher(token,'refund-blocked','refund',
        '40000000-0000-4000-8000-000000000012','TR-00000014-001-01-00002');
    IF result->>'status'<>'pending_review' THEN RAISE EXCEPTION 'Blocked refund not preserved'; END IF;
    BEGIN
        PERFORM public.dispose_wallet_voucher(token,'refund-late','refund',
            '40000000-0000-4000-8000-000000000013','TR-00000014-001-01-00003');
        RAISE EXCEPTION 'Late refund accepted';
    EXCEPTION WHEN raise_exception THEN
        IF SQLERRM<>'voucher_window_closed' THEN RAISE; END IF;
    END;
END;
$$;
RESET ROLE;
SET CONSTRAINTS ALL IMMEDIATE;
DO $$
BEGIN
    IF (SELECT count(*) FROM public.voucher_refunds WHERE journal_id IS NULL)<>1
       OR (SELECT count(*) FROM public.voucher_refunds WHERE journal_id IS NOT NULL)<>1
       OR (SELECT balance FROM public.ledger_accounts WHERE purpose='wallet' AND currency='USD')<>90000000
       OR (SELECT balance FROM public.ledger_accounts WHERE purpose='voucher' AND currency='USD')<>10000000
       OR (SELECT sum(balance) FROM public.ledger_accounts WHERE currency='USD')<>100000000
    THEN RAISE EXCEPTION 'Refund liability conservation failure'; END IF;
END;
$$;
-- A runtime identity cannot impersonate the expiry worker.
SET LOCAL ROLE fwd_runtime;
DO $$
BEGIN
    BEGIN
        PERFORM public.expire_next_wallet_voucher();
        RAISE EXCEPTION 'Runtime unexpectedly authorized to classify expiry';
    EXCEPTION WHEN insufficient_privilege THEN NULL;
    END;
END;
$$;
RESET ROLE;
SET LOCAL ROLE fwd_voucher_expiry_worker;
DO $$
DECLARE result jsonb;
BEGIN
    result := public.expire_next_wallet_voucher();
    IF result->>'status'<>'unclaimed' OR result->>'voucherId'<>'40000000-0000-4000-8000-000000000013' THEN
        RAISE EXCEPTION 'Unclaimed classification mismatch';
    END IF;
    IF public.expire_next_wallet_voucher() IS NOT NULL THEN
        RAISE EXCEPTION 'Expiry worker changed a timely pending refund';
    END IF;
    BEGIN
        UPDATE public.vouchers SET state='refunded';
        RAISE EXCEPTION 'Expiry worker unexpectedly authorized for direct writes';
    EXCEPTION WHEN insufficient_privilege THEN NULL;
    END;
END;
$$;
RESET ROLE;
SET CONSTRAINTS ALL IMMEDIATE;
DO $$
BEGIN
    IF (SELECT count(*) FROM public.vouchers WHERE state='unclaimed')<>1
       OR (SELECT count(*) FROM public.vouchers WHERE state='expired')<>1
       OR (SELECT balance FROM public.ledger_accounts WHERE purpose='voucher' AND currency='USD')<>10000000
    THEN RAISE EXCEPTION 'Expiry classification lost liability'; END IF;
END;
$$;
-- Preview-bound full transfers and optional acceptance.
SET CONSTRAINTS ALL DEFERRED;
SET LOCAL ROLE fwd_runtime;
DO $$
DECLARE
    sender text:=repeat('C',43); receiver text:=repeat('D',43);
    issued jsonb; q jsonb; result jsonb; offer jsonb; replay jsonb;
    material jsonb; envelope bytea:=decode(repeat('ef',112),'hex');
BEGIN
    issued:=public.issue_wallet_voucher(sender,'send-issue','USD',10000000,'standard',30,1,
      sha256(convert_to('send-issue','UTF8')),envelope,'FWD-••••-4321','TR-00000015-001-01-00001');
    q:=public.preview_wallet_voucher_transfer(sender,(issued->>'voucherId')::uuid,'foreignissue',NULL,'code');
    IF q->>'fee'<>'0.100000' OR q->>'net'<>'9.900000' THEN RAISE EXCEPTION 'Ordinary transfer quote mismatch'; END IF;
    material:=jsonb_build_object('standard',jsonb_build_object('version',1,'digest',encode(sha256(convert_to('send-child','UTF8')),'base64'),
      'envelope',encode(envelope,'base64'),'masked','FWD-••••-4321'));
    BEGIN
        PERFORM public.execute_wallet_voucher_transfer(receiver,'foreign-send','send',(q->>'id')::uuid,material,'TR-00000015-001-01-00002');
        RAISE EXCEPTION 'Foreign preview accepted';
    EXCEPTION WHEN raise_exception THEN IF SQLERRM<>'not_found' THEN RAISE; END IF; END;
    result:=public.execute_wallet_voucher_transfer(sender,'send-test','send',(q->>'id')::uuid,material,'TR-00000015-001-01-00003');
    replay:=public.execute_wallet_voucher_transfer(sender,'send-test','send',(q->>'id')::uuid,material,'TR-00000015-001-01-00004');
    IF result IS DISTINCT FROM replay OR result->>'status'<>'transferred' OR result->>'net'<>'9.900000' THEN
        RAISE EXCEPTION 'Transfer or retry mismatch';
    END IF;
    issued:=public.issue_wallet_voucher(sender,'offer-issue','USD',20000000,'standard',30,1,
      sha256(convert_to('offer-issue','UTF8')),envelope,'FWD-••••-4321','TR-00000015-001-01-00005');
    q:=public.preview_wallet_voucher_transfer(sender,(issued->>'voucherId')::uuid,'foreignissue',NULL,'wallet');
    IF q->>'fee'<>'0.200000' OR q->>'net'<>'20.000000' THEN RAISE EXCEPTION 'Wallet fee quote mismatch'; END IF;
    offer:=public.execute_wallet_voucher_transfer(sender,'offer-test','offer',(q->>'id')::uuid,'{}','TR-00000015-001-01-00006');
    IF offer->>'status'<>'offered' THEN RAISE EXCEPTION 'Offer not created'; END IF;
    BEGIN
        PERFORM public.dispose_wallet_voucher(sender,'offered-redeem','redeem',(issued->>'voucherId')::uuid,'TR-00000015-001-01-00007');
        RAISE EXCEPTION 'Offered voucher redeemed';
    EXCEPTION WHEN raise_exception THEN IF SQLERRM<>'voucher_restricted' THEN RAISE; END IF; END;
    material:=jsonb_build_object('standard',jsonb_build_object('version',1,'digest',encode(sha256(convert_to('offer-child','UTF8')),'base64'),
      'envelope',encode(envelope,'base64'),'masked','FWD-••••-4321'));
    BEGIN
        PERFORM public.execute_wallet_voucher_transfer(sender,'wrong-accept','accept',(offer->>'relatedId')::uuid,material,'TR-00000015-001-01-00008');
        RAISE EXCEPTION 'Sender accepted own offer';
    EXCEPTION WHEN raise_exception THEN IF SQLERRM<>'not_found' THEN RAISE; END IF; END;
    result:=public.execute_wallet_voucher_transfer(receiver,'accept-test','accept',(offer->>'relatedId')::uuid,material,'TR-00000015-001-01-00009');
    IF result->>'status'<>'transferred' OR result->>'net'<>'20.000000' THEN RAISE EXCEPTION 'Offer settlement mismatch'; END IF;
    issued:=public.issue_wallet_voucher(sender,'freeze-issue','USD',10000000,'standard',30,1,
      sha256(convert_to('freeze-issue','UTF8')),envelope,'FWD-••••-4321','TR-00000015-001-01-00010');
    q:=public.preview_wallet_voucher_transfer(sender,(issued->>'voucherId')::uuid,'foreignissue',NULL,'code');
    result:=public.dispose_wallet_voucher(sender,'freeze-test','freeze',(issued->>'voucherId')::uuid,'TR-00000015-001-01-00011');
    IF result->>'status'<>'frozen' THEN RAISE EXCEPTION 'Owner freeze failed'; END IF;
    BEGIN
        PERFORM public.execute_wallet_voucher_transfer(sender,'frozen-send','send',(q->>'id')::uuid,material,'TR-00000015-001-01-00012');
        RAISE EXCEPTION 'Frozen voucher transferred';
    EXCEPTION WHEN raise_exception THEN IF SQLERRM<>'voucher_restricted' THEN RAISE; END IF; END;
END;
$$;
RESET ROLE;
SET CONSTRAINTS ALL IMMEDIATE;
DO $$
BEGIN
    IF (SELECT count(*) FROM public.vouchers WHERE owner_id='20000000-0000-4000-8000-000000000012' AND state='active')<>2
       OR (SELECT balance FROM public.ledger_accounts WHERE purpose='voucher' AND currency='USD')<>49900000
       OR (SELECT balance FROM public.ledger_accounts WHERE purpose='fee' AND currency='USD')<>300000
       OR (SELECT balance FROM public.ledger_accounts WHERE purpose='wallet' AND currency='USD')<>49800000
       OR (SELECT sum(balance) FROM public.ledger_accounts WHERE currency='USD')<>100000000
    THEN RAISE EXCEPTION 'Transfer conservation failure'; END IF;
END;
$$;
SET LOCAL ROLE fwd_runtime;
DO $$
DECLARE result jsonb;
BEGIN
    result:=public.read_wallet_voucher_records(repeat('D',43),'history','TR-00000015-001-01-00003');
    IF jsonb_array_length(result)<>1 OR result->0->>'status'<>'transferred'
       OR (result->0) ?| ARRAY['digest','envelope','code','terms']
    THEN RAISE EXCEPTION 'Transfer history not correctly scoped'; END IF;
    result:=public.read_wallet_voucher_records(repeat('D',43),'history','TR-00000015-001-01-00011');
    IF jsonb_array_length(result)<>0 THEN RAISE EXCEPTION 'Foreign freeze history leaked'; END IF;
    result:=public.read_wallet_voucher_records(repeat('D',43),'inbox','');
    IF NOT EXISTS (SELECT 1 FROM jsonb_array_elements(result) item WHERE item->>'status'='accepted')
       OR EXISTS (SELECT 1 FROM jsonb_array_elements(result) item WHERE item->>'category'='claim' AND item ? 'party')
    THEN RAISE EXCEPTION 'Inbox scope incorrect'; END IF;
END;
$$;
RESET ROLE;
INSERT INTO public.voucher_notices (environment,brand_id,voucher_id,kind,due_at)
VALUES ('production','fwd','40000000-0000-4000-8000-000000000013','expired',clock_timestamp()-interval '169 hours');
SET LOCAL ROLE fwd_voucher_expiry_worker;
DO $$
DECLARE result jsonb;
BEGIN
    result:=public.process_next_wallet_voucher_notice();
    IF result->>'visible'<>'true' OR result->>'kind'<>'expired' THEN RAISE EXCEPTION 'Due notice not classified'; END IF;
    IF public.process_next_wallet_voucher_notice() IS NOT NULL THEN RAISE EXCEPTION 'Duplicate notice'; END IF;
END;
$$;
RESET ROLE;
SET LOCAL ROLE fwd_runtime;
DO $$
BEGIN
    IF jsonb_array_length(public.read_wallet_voucher_records(repeat('C',43),'notices',''))<>1
       OR jsonb_array_length(public.read_wallet_voucher_records(repeat('D',43),'notices',''))<>0
    THEN RAISE EXCEPTION 'Notice authorization failed'; END IF;
END;
$$;
RESET ROLE;
SET LOCAL ROLE fwd_voucher_expiry_worker;
DO $$
BEGIN
    IF public.settle_next_wallet_voucher_refund() IS NOT NULL THEN RAISE EXCEPTION 'Restricted refund paid'; END IF;
END;
$$;
RESET ROLE;
-- Simulate a separate, audited reviewer clearance only in this disposable
-- fixture. The production administration executor is not yet wired.
SET CONSTRAINTS ALL DEFERRED;
UPDATE public.vouchers SET admin_blocked=false,version=version+1
 WHERE id='40000000-0000-4000-8000-000000000012';
SET LOCAL ROLE fwd_voucher_expiry_worker;
DO $$
DECLARE result jsonb;
BEGIN
    result:=public.settle_next_wallet_voucher_refund();
    IF result->>'status'<>'refunded' OR result->>'net'<>'5.000000' THEN RAISE EXCEPTION 'Cleared refund did not settle'; END IF;
    IF public.settle_next_wallet_voucher_refund() IS NOT NULL THEN RAISE EXCEPTION 'Refund repeated'; END IF;
END;
$$;
RESET ROLE;
SET CONSTRAINTS ALL IMMEDIATE;
DO $$
BEGIN
    IF (SELECT balance FROM public.ledger_accounts WHERE purpose='voucher' AND currency='USD')<>44900000
       OR (SELECT balance FROM public.ledger_accounts WHERE purpose='wallet' AND currency='USD')<>54800000
       OR (SELECT sum(balance) FROM public.ledger_accounts WHERE currency='USD')<>100000000
    THEN RAISE EXCEPTION 'Deferred refund conservation failed'; END IF;
END;
$$;
-- Independent review authority; owner locks remain intact.
INSERT INTO public.users (environment,brand_id,id,username,display_name) VALUES
('production','fwd','20000000-0000-4000-8000-000000000014','reviewerfourteen','Review A'),
('production','fwd','20000000-0000-4000-8000-000000000015','reviewerfifteen','Review B');
INSERT INTO public.production_voucher_reviewers (environment,brand_id,user_id,restriction_class) VALUES
('production','fwd','20000000-0000-4000-8000-000000000014','security'),
('production','fwd','20000000-0000-4000-8000-000000000015','security');
INSERT INTO public.sessions (environment,brand_id,digest,user_id,expires_at) VALUES
('production','fwd',sha256(convert_to(repeat('E',43),'UTF8')),'20000000-0000-4000-8000-000000000014',clock_timestamp()+interval '10 minutes'),
('production','fwd',sha256(convert_to(repeat('F',43),'UTF8')),'20000000-0000-4000-8000-000000000015',clock_timestamp()+interval '10 minutes');
SELECT id AS frozen_id FROM public.vouchers WHERE owner_locked LIMIT 1 \gset
SET LOCAL ROLE fwd_voucher_review_runtime;
SELECT public.review_wallet_voucher(repeat('E',43),'50000000-0000-4000-8000-000000000001',
    :'frozen_id',true,'security','case-1','Test block',clock_timestamp()+interval '1 day');
DO $$
DECLARE target uuid;
BEGIN
    -- A separate runtime cannot read the restricted audit or modify it.
    IF has_any_column_privilege(current_user,'public.vouchers','UPDATE') OR
       has_table_privilege(current_user,'public.production_voucher_restriction_audit','INSERT')
    THEN RAISE EXCEPTION 'Review principal has direct writes'; END IF;
END;
$$;
SELECT public.review_wallet_voucher(repeat('F',43),'50000000-0000-4000-8000-000000000002',
    :'frozen_id',false,'security','case-2','Test clearance',clock_timestamp()+interval '1 day');
RESET ROLE;
DO $$
BEGIN
    IF (SELECT count(*) FROM public.production_voucher_restriction_audit)<>2 OR
       (SELECT count(*) FROM public.vouchers WHERE owner_locked AND NOT admin_blocked)<>1
    THEN RAISE EXCEPTION 'Administrative clearance altered owner lock'; END IF;
END;
$$;
SET LOCAL ROLE fwd_voucher_review_runtime;
DO $$ BEGIN
 IF jsonb_array_length(public.read_production_voucher_reviews(repeat('E',43))->'classes')=0
 THEN RAISE EXCEPTION 'Missing voucher review authorization'; END IF;
END $$;
RESET ROLE;
ROLLBACK;
