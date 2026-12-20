BEGIN;
INSERT INTO public.users(environment,brand_id,id,username,display_name) VALUES
 ('production','fwd','92000000-0000-4000-8000-000000000001','settlementmanager','Manager');
INSERT INTO public.wallets(environment,brand_id,user_id) VALUES ('production','fwd','92000000-0000-4000-8000-000000000001');
INSERT INTO public.merchants VALUES ('production','fwd','92000000-0000-4000-8000-000000000002','Test');
INSERT INTO public.merchant_services(environment,brand_id,id,merchant_id,name,settlement_route) VALUES
 ('production','fwd','92000000-0000-4000-8000-000000000003','92000000-0000-4000-8000-000000000002','Test','manual_treasury');
INSERT INTO public.merchant_credentials(environment,brand_id,service_id,lookup,label,permissions,created_by) VALUES
 ('production','fwd','92000000-0000-4000-8000-000000000003',sha256(convert_to('fwd-production-merchant:fwd_live_'||repeat('W',43),'UTF8')),
 'test',ARRAY['withdraw'],'92000000-0000-4000-8000-000000000001');
INSERT INTO public.ledger_accounts(environment,brand_id,service_id,purpose,currency,balance) VALUES
 ('production','fwd','92000000-0000-4000-8000-000000000003','merchant','USD',100000000);
INSERT INTO public.merchant_policy VALUES ('production','fwd',1,150,370,20,5) ON CONFLICT DO NOTHING;
SET CONSTRAINTS ALL IMMEDIATE;
SET CONSTRAINTS ALL DEFERRED;
SET LOCAL ROLE fwd_runtime;
DO $$ DECLARE a jsonb;b jsonb;t text:='fwd_live_'||repeat('W',43);
BEGIN
 a:=public.request_production_merchant_settlement(t,'key1','op1','USD',50000000,NULL,'TR-00000001-001-01-00001');
 IF a->>'feeUnits'<>'1850000' OR a->>'state'<>'held' THEN RAISE EXCEPTION 'Invalid settlement'; END IF;
 b:=public.request_production_merchant_settlement(t,'key1','op1','USD',50000000,NULL,'TR-00000001-001-01-00002');
 IF a<>b THEN RAISE EXCEPTION 'Retry mismatch'; END IF;
 BEGIN
  PERFORM public.request_production_merchant_settlement(t,'key1','op1','USD',40000000,NULL,'TR-00000001-001-01-00003');
  RAISE EXCEPTION 'Conflict accepted';
 EXCEPTION WHEN raise_exception THEN IF SQLERRM<>'idempotency_conflict' THEN RAISE; END IF; END;
 BEGIN
  PERFORM public.request_production_merchant_settlement(t,'key2','op2','USD',60000000,NULL,'TR-00000001-001-01-00004');
  RAISE EXCEPTION 'Overspend accepted';
 EXCEPTION WHEN raise_exception THEN IF SQLERRM<>'insufficient_funds' THEN RAISE; END IF; END;
 PERFORM public.request_production_merchant_settlement(t,'key3','op3',NULL,NULL,(a->>'settlementId')::uuid,'TR-00000001-001-01-00005');
END $$;
RESET ROLE;
SET CONSTRAINTS ALL IMMEDIATE;
DO $$ BEGIN
 IF EXISTS (SELECT 1 FROM public.ledger_accounts WHERE service_id='92000000-0000-4000-8000-000000000003' AND reserved<>0)
 THEN RAISE EXCEPTION 'Reservation not released'; END IF;
END $$;
ROLLBACK;
