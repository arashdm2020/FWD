BEGIN;
INSERT INTO public.users(environment,brand_id,id,username,display_name) VALUES
 ('production','fwd','93000000-0000-4000-8000-000000000001','settlemanager','Manager'),
 ('production','fwd','93000000-0000-4000-8000-000000000002','settleexecutor','Executor'),
 ('production','fwd','93000000-0000-4000-8000-000000000003','settleobserver','Observer');
INSERT INTO public.wallets(environment,brand_id,user_id) SELECT environment,brand_id,id FROM public.users WHERE id::text LIKE '93000000-%';
INSERT INTO public.sessions(environment,brand_id,digest,user_id,expires_at) VALUES
 ('production','fwd',sha256(convert_to(repeat('E',43),'UTF8')),'93000000-0000-4000-8000-000000000002',now()+interval '10 minutes'),
 ('production','fwd',sha256(convert_to(repeat('O',43),'UTF8')),'93000000-0000-4000-8000-000000000003',now()+interval '10 minutes');
INSERT INTO public.treasury_treasury_roles VALUES
 ('production','fwd','93000000-0000-4000-8000-000000000002','executor'),
 ('production','fwd','93000000-0000-4000-8000-000000000002','evidence'),
 ('production','fwd','93000000-0000-4000-8000-000000000003','evidence');
INSERT INTO public.merchants VALUES ('production','fwd','93000000-0000-4000-8000-000000000004','Test');
INSERT INTO public.merchant_services(environment,brand_id,id,merchant_id,name,settlement_route) VALUES
 ('production','fwd','93000000-0000-4000-8000-000000000005','93000000-0000-4000-8000-000000000004','Test','manual_treasury');
INSERT INTO public.merchant_credentials(environment,brand_id,service_id,lookup,label,permissions,created_by) VALUES
 ('production','fwd','93000000-0000-4000-8000-000000000005',sha256(convert_to('fwd-production-merchant:fwd_live_'||repeat('W',43),'UTF8')),
 'test',ARRAY['withdraw'],'93000000-0000-4000-8000-000000000001');
INSERT INTO public.ledger_accounts(environment,brand_id,service_id,purpose,currency,balance) VALUES
 ('production','fwd','93000000-0000-4000-8000-000000000005','merchant','USD',100000000);
INSERT INTO public.merchant_policy VALUES ('production','fwd',1,150,370,20,5) ON CONFLICT DO NOTHING;
INSERT INTO public.treasury_native_accounts(environment,brand_id,id,asset,network,precision_digits,custody_ref,purpose) VALUES
 ('production','fwd','93000000-0000-4000-8000-000000000006','USD','bank',6,'test','custody'),
 ('production','fwd','93000000-0000-4000-8000-000000000007','USD','bank',6,'test','fx_clearing');
INSERT INTO public.treasury_native_journals(environment,brand_id,id,source,external_reference)
 VALUES ('production','fwd','93000000-0000-4000-8000-000000000008','correction','isolated-opening');
INSERT INTO public.treasury_native_entries VALUES
 ('production','fwd','93000000-0000-4000-8000-000000000008',1,'93000000-0000-4000-8000-000000000006','USD','bank',6,'debit',100000000),
 ('production','fwd','93000000-0000-4000-8000-000000000008',2,'93000000-0000-4000-8000-000000000007','USD','bank',6,'credit',100000000);
INSERT INTO public.production_merchant_bank_routes VALUES
 ('production','fwd','93000000-0000-4000-8000-000000000005','USD',1,'test-destination',
 '93000000-0000-4000-8000-000000000006','93000000-0000-4000-8000-000000000007',true,'test-approval');
SET CONSTRAINTS ALL IMMEDIATE;
SET CONSTRAINTS ALL DEFERRED;
SET LOCAL ROLE fwd_runtime;
SELECT set_config('test.settlement',public.request_production_merchant_settlement('fwd_live_'||repeat('W',43),'key1','op1','USD',50000000,NULL,'TR-00000001-001-01-00001')->>'settlementId',true);
DO $$ BEGIN
 BEGIN
  PERFORM public.begin_production_merchant_settlement(repeat('E',43),'93000000-0000-4000-8000-000000000005',current_setting('test.settlement')::uuid);
  RAISE EXCEPTION 'Runtime review access';
 EXCEPTION WHEN insufficient_privilege THEN NULL; END;
END $$;
RESET ROLE;
SET LOCAL ROLE fwd_treasury_review_runtime;
DO $$ DECLARE s uuid:='93000000-0000-4000-8000-000000000005'; id uuid:=current_setting('test.settlement')::uuid; b jsonb;
BEGIN
 PERFORM public.read_production_merchant_settlement_queue(repeat('E',43));
 PERFORM public.begin_production_merchant_settlement(repeat('E',43),s,id);
 PERFORM public.begin_production_merchant_settlement(repeat('E',43),s,id);
 BEGIN
  PERFORM public.decide_production_merchant_settlement(repeat('E',43),s,id,true,'proof','TR-00000001-001-01-00003');
  RAISE EXCEPTION 'Self confirmation';
 EXCEPTION WHEN raise_exception THEN IF SQLERRM<>'treasury_restricted' THEN RAISE; END IF; END;
 b:=public.decide_production_merchant_settlement(repeat('O',43),s,id,true,'proof','TR-00000001-001-01-00003');
 IF b->>'status'<>'confirmed' OR b<>public.decide_production_merchant_settlement(repeat('O',43),s,id,true,'proof','TR-00000001-001-01-00004')
 THEN RAISE EXCEPTION 'Confirmation mismatch'; END IF;
END $$;
RESET ROLE;
SET CONSTRAINTS ALL IMMEDIATE;
DO $$ BEGIN
 IF NOT EXISTS (SELECT 1 FROM public.ledger_accounts WHERE service_id='93000000-0000-4000-8000-000000000005' AND balance=50000000 AND reserved=0)
 OR NOT EXISTS (SELECT 1 FROM public.treasury_native_balances WHERE id='93000000-0000-4000-8000-000000000006' AND balance=51850000)
 THEN RAISE EXCEPTION 'Settlement accounting mismatch'; END IF;
END $$;
ROLLBACK;
