\set ON_ERROR_STOP on
BEGIN;
INSERT INTO public.users (environment,brand_id,id,username,display_name) VALUES
 ('production','fwd','70000000-0000-4000-8000-000000000001','merchantbuyer','Customer'),
 ('production','fwd','70000000-0000-4000-8000-000000000002','merchantmanager','Manager');
INSERT INTO public.wallets (environment,brand_id,user_id) VALUES ('production','fwd','70000000-0000-4000-8000-000000000001');
INSERT INTO public.wallets(environment,brand_id,user_id,verified) VALUES ('production','fwd','70000000-0000-4000-8000-000000000002',true);
INSERT INTO public.ledger_accounts (environment,brand_id,owner_id,purpose,currency,balance)
VALUES ('production','fwd','70000000-0000-4000-8000-000000000001','wallet','USD',100000000);
INSERT INTO public.sessions (environment,brand_id,digest,user_id,expires_at) VALUES
 ('production','fwd',sha256(convert_to(repeat('K',43),'UTF8')),'70000000-0000-4000-8000-000000000001',clock_timestamp()+interval '10 minutes'),
 ('production','fwd',sha256(convert_to(repeat('L',43),'UTF8')),'70000000-0000-4000-8000-000000000002',clock_timestamp()+interval '10 minutes');
INSERT INTO public.merchants VALUES ('production','fwd','70000000-0000-4000-8000-000000000003','Test merchant');
INSERT INTO public.merchant_services (environment,brand_id,id,merchant_id,name,settlement_route) VALUES
 ('production','fwd','70000000-0000-4000-8000-000000000004','70000000-0000-4000-8000-000000000003','Test service','disabled');
INSERT INTO public.merchant_roles VALUES ('production','fwd','70000000-0000-4000-8000-000000000004','70000000-0000-4000-8000-000000000002','manager');
INSERT INTO public.ledger_accounts (environment,brand_id,service_id,purpose,currency)
 VALUES ('production','fwd','70000000-0000-4000-8000-000000000004','merchant','USD');
INSERT INTO public.merchant_destinations (environment,brand_id,service_id,consumer,key_version)
VALUES ('production','fwd','70000000-0000-4000-8000-000000000004','endpoint:test',1);
INSERT INTO public.merchant_policy VALUES ('production','fwd',1,150,370,20,5);
INSERT INTO public.voucher_policies VALUES ('production','fwd',1,100,false,9,10,clock_timestamp()+interval '1 hour');
SET CONSTRAINTS ALL IMMEDIATE;
SET CONSTRAINTS ALL DEFERRED;
SET LOCAL ROLE fwd_merchant_management_runtime;
DO $$
DECLARE credential uuid;
BEGIN
 credential:=(public.manage_production_merchant_credential(repeat('L',43),'70000000-0000-4000-8000-000000000004','70000000-0000-4000-8000-000000000021','create',NULL,
  sha256(convert_to('fwd-production-merchant:fwd_live_'||repeat('A',43),'UTF8')),'disposable',ARRAY['orders','redeem','read','refund'])->>'id')::uuid;
 IF credential IS NULL THEN RAISE EXCEPTION 'Credential not provisioned'; END IF;
END;
$$;
RESET ROLE;
SET LOCAL ROLE fwd_runtime;
DO $$
DECLARE
 token text:='fwd_live_'||repeat('A',43); buyer text:=repeat('K',43); invoice jsonb; issued jsonb; quote jsonb; result jsonb; retry jsonb;
 envelope bytea:=decode(repeat('ab',112),'hex'); material jsonb;
BEGIN
 BEGIN
    PERFORM public.create_production_merchant_order('fwd_sbx_'||repeat('A',43),'merchant-key','merchant-op','order-1','USD',10000000,'TR-00000030-001-01-00001');
    RAISE EXCEPTION 'Sandbox token accepted';
 EXCEPTION WHEN invalid_authorization_specification THEN NULL; END;
 invoice:=public.create_production_merchant_order(token,'merchant-key','merchant-op','order-1','USD',10000000,'TR-00000030-001-01-00001');
 retry:=public.create_production_merchant_order(token,'merchant-key','merchant-op','order-1','USD',10000000,'TR-00000030-001-01-00002');
 IF invoice IS DISTINCT FROM retry OR invoice->>'state'<>'open' THEN RAISE EXCEPTION 'Invoice retry failed'; END IF;
 issued:=public.issue_wallet_voucher(buyer,'merchant-test-issue','USD',20000000,'standard',30,1,
    sha256(convert_to('merchant-test-issue','UTF8')),envelope,'FWD-••••-1234','TR-00000030-001-01-00003');
 quote:=public.preview_production_merchant_checkout(buyer,(invoice->>'orderId')::uuid,(issued->>'voucherId')::uuid);
 IF quote->>'change'<>'10.000000' OR quote->>'changeRoute'<>'voucher' THEN RAISE EXCEPTION 'Checkout change quote failed'; END IF;
 material:=jsonb_build_object('standard',jsonb_build_object('version',1,'digest',encode(sha256(convert_to('merchant-child','UTF8')),'base64'),
    'envelope',encode(envelope,'base64'),'masked','FWD-••••-1234'));
 BEGIN
    PERFORM public.redeem_production_merchant_order(token,'redeem-key','redeem-op',(invoice->>'orderId')::uuid,(quote->>'quoteId')::uuid,material,'TR-00000030-001-01-00004');
    RAISE EXCEPTION 'Unconfirmed checkout settled';
 EXCEPTION WHEN raise_exception THEN IF SQLERRM<>'stale_preview' THEN RAISE; END IF; END;
 PERFORM public.confirm_production_merchant_checkout(buyer,(invoice->>'orderId')::uuid,(quote->>'quoteId')::uuid);
 IF public.read_production_merchant(token,'authorization',invoice->>'orderId')->>'authorizationId'<>quote->>'quoteId'
 THEN RAISE EXCEPTION 'Merchant authorization unavailable'; END IF;
 result:=public.redeem_production_merchant_order(token,'redeem-key','redeem-op',(invoice->>'orderId')::uuid,(quote->>'quoteId')::uuid,material,'TR-00000030-001-01-00004');
 retry:=public.redeem_production_merchant_order(token,'redeem-key','redeem-op',(invoice->>'orderId')::uuid,(quote->>'quoteId')::uuid,material,'TR-00000030-001-01-00005');
 IF result IS DISTINCT FROM retry OR result->>'fee'<>'0.150000' OR result->>'net'<>'9.850000' OR result ?| ARRAY['replacementId','buyerId','code','changeRoute']
 THEN RAISE EXCEPTION 'Merchant settlement or privacy failed'; END IF;
 IF public.read_production_merchant(token,'transaction',result->>'reference') IS DISTINCT FROM result
 OR public.read_production_checkout(buyer,(invoice->>'orderId')::uuid)->>'replacementId' IS NULL
 THEN RAISE EXCEPTION 'Checkout receipt projection failed'; END IF;
END;
$$;
RESET ROLE;
SET CONSTRAINTS ALL IMMEDIATE;
DO $$
BEGIN
 IF (SELECT balance FROM public.ledger_accounts WHERE purpose='wallet' AND currency='USD')<>80000000
 OR (SELECT balance FROM public.ledger_accounts WHERE purpose='voucher' AND currency='USD')<>10000000
 OR (SELECT balance FROM public.ledger_accounts WHERE purpose='merchant' AND currency='USD')<>9850000
 OR (SELECT balance FROM public.ledger_accounts WHERE purpose='fee' AND currency='USD')<>150000
 OR (SELECT count(*) FROM public.merchant_purchases)<>1
 OR (SELECT sum(balance) FROM public.ledger_accounts WHERE currency='USD')<>100000000
 THEN RAISE EXCEPTION 'Merchant checkout conservation failed'; END IF;
END;
$$;
SET CONSTRAINTS ALL DEFERRED;
SET LOCAL ROLE fwd_runtime;
DO $$
DECLARE token text:='fwd_live_'||repeat('A',43); oid uuid; first jsonb; replay jsonb;
BEGIN
 SELECT NULL INTO oid;
 -- The order identifier is obtained through the existing authenticated operation.
 oid:=(public.read_production_merchant(token,'operation','merchant-op')->>'orderId')::uuid;
 first:=public.refund_production_merchant_order(token,'refund-key','refund-op',oid,10000000,'USD',NULL,'TR-00000030-001-01-00007');
 replay:=public.refund_production_merchant_order(token,'refund-key','refund-op',oid,10000000,'USD',NULL,'TR-00000030-001-01-00008');
 IF first IS DISTINCT FROM replay OR first->>'state'<>'pending_funds' OR first->>'reserved'<>'9.850000'
 THEN RAISE EXCEPTION 'Refund reservation or replay failed'; END IF;
 BEGIN
  PERFORM public.refund_production_merchant_order(token,'refund-other','refund-other',oid,10000000,'USD',NULL,'TR-00000030-001-01-00009');
  RAISE EXCEPTION 'Excess refund accepted';
 EXCEPTION WHEN raise_exception THEN IF SQLERRM<>'refund_capacity' THEN RAISE; END IF; END;
END;
$$;
RESET ROLE;
-- Supply the fee difference with a balanced test journal.
DO $$
DECLARE j uuid; fee uuid; merchant uuid;
BEGIN
 SELECT id INTO fee FROM public.ledger_accounts WHERE purpose='fee' AND currency='USD';
 SELECT id INTO merchant FROM public.ledger_accounts WHERE purpose='merchant' AND currency='USD';
 INSERT INTO public.public_financial_references VALUES ('production','fwd','TR-00000030-001-01-00010','journal');
 INSERT INTO public.journals(environment,brand_id,kind,reference) VALUES ('production','fwd','voucher','TR-00000030-001-01-00010') RETURNING id INTO j;
 INSERT INTO public.ledger_entries VALUES ('production','fwd',j,1,fee,'USD','debit',150000),('production','fwd',j,2,merchant,'USD','credit',150000);
 UPDATE public.journals SET posted=true WHERE id=j;
END;
$$;
SET LOCAL ROLE fwd_runtime;
DO $$
DECLARE token text:='fwd_live_'||repeat('A',43); oid uuid; rid uuid; result jsonb;
BEGIN
 oid:=(public.read_production_merchant(token,'operation','merchant-op')->>'orderId')::uuid;
 rid:=(public.read_production_merchant(token,'operation','refund-op')->>'refundId')::uuid;
 result:=public.refund_production_merchant_order(token,'resume-key','resume-op',oid,10000000,'USD',rid,'TR-00000030-001-01-00011');
 IF result->>'state'<>'completed' OR result->>'net'<>'10.000000' THEN RAISE EXCEPTION 'Refund recovery failed'; END IF;
END;
$$;
RESET ROLE;
SET CONSTRAINTS ALL IMMEDIATE;
DO $$
BEGIN
 IF (SELECT balance FROM public.ledger_accounts WHERE purpose='wallet' AND currency='USD')<>90000000
 OR (SELECT balance FROM public.ledger_accounts WHERE purpose='merchant' AND currency='USD')<>0
 OR (SELECT reserved FROM public.ledger_accounts WHERE purpose='merchant' AND currency='USD')<>0
 OR (SELECT sum(balance) FROM public.ledger_accounts WHERE currency='USD')<>100000000
 THEN RAISE EXCEPTION 'Refund conservation failed'; END IF;
END;
$$;
SELECT id AS old_merchant_credential FROM public.merchant_credentials WHERE environment='production' LIMIT 1 \gset
SET LOCAL ROLE fwd_merchant_management_runtime;
SELECT public.manage_production_merchant_credential(repeat('L',43),'70000000-0000-4000-8000-000000000004','70000000-0000-4000-8000-000000000022','rotate',
 :'old_merchant_credential',sha256(convert_to('fwd-production-merchant:fwd_live_'||repeat('B',43),'UTF8')),'rotated',ARRAY['read']);
RESET ROLE;
SET LOCAL ROLE fwd_runtime;
DO $$
BEGIN
 BEGIN
    PERFORM public.read_production_merchant('fwd_live_'||repeat('A',43),'operation','redeem-op');
    RAISE EXCEPTION 'Revoked key accepted';
 EXCEPTION WHEN invalid_authorization_specification THEN NULL; END;
 IF public.read_production_merchant('fwd_live_'||repeat('B',43),'operation','redeem-op')->>'state'<>'settled'
 THEN RAISE EXCEPTION 'Rotated key unavailable'; END IF;
 BEGIN
    PERFORM public.create_production_merchant_order('fwd_live_'||repeat('B',43),'blocked','blocked-op','blocked-order','USD',10000000,'TR-00000030-001-01-00006');
    RAISE EXCEPTION 'Read-only scope allowed mutation';
 EXCEPTION WHEN raise_exception THEN IF SQLERRM<>'merchant_scope_denied' THEN RAISE; END IF; END;
END;
$$;
RESET ROLE;
SET LOCAL ROLE fwd_merchant_delivery_worker;
DO $$
DECLARE lease jsonb; next_lease jsonb;
BEGIN
 lease:=public.lease_production_merchant_delivery();
 IF lease IS NULL OR lease->>'lease' IS NULL OR lease->'event'->>'id' IS NULL THEN RAISE EXCEPTION 'Missing webhook lease'; END IF;
 IF NOT public.finish_production_merchant_delivery((lease->>'lease')::uuid,false) THEN RAISE EXCEPTION 'Lease finish failed'; END IF;
 IF public.finish_production_merchant_delivery((lease->>'lease')::uuid,true) THEN RAISE EXCEPTION 'Stale lease accepted'; END IF;
 next_lease:=public.lease_production_merchant_delivery();
 IF next_lease IS NULL OR NOT public.finish_production_merchant_delivery((next_lease->>'lease')::uuid,true)
 THEN RAISE EXCEPTION 'Webhook acknowledgement failed'; END IF;
END;
$$;
RESET ROLE;
ROLLBACK;
