BEGIN;
-- Synthetic valuation fixture for this isolated transaction only.
INSERT INTO public.production_treasury_risk_snapshots VALUES
 ('production','fwd',1,clock_timestamp()-interval '1 second',clock_timestamp()+interval '1 hour',
  1000000000000,0,1000,1000000000000,'test-valuation','test-approval');

INSERT INTO public.users(environment,brand_id,id,username,display_name) VALUES
 ('production','fwd','88000000-0000-4000-8000-000000000001','cryptocustomer','Customer'),
 ('production','fwd','88000000-0000-4000-8000-000000000002','cryptoobserver','Observer'),
 ('production','fwd','88000000-0000-4000-8000-000000000003','cryptoreviewer','Reviewer');
INSERT INTO public.wallets(environment,brand_id,user_id) VALUES ('production','fwd','88000000-0000-4000-8000-000000000001');
INSERT INTO public.ledger_accounts(environment,brand_id,owner_id,purpose,currency) VALUES
 ('production','fwd','88000000-0000-4000-8000-000000000001','wallet','USD');
INSERT INTO public.sessions(environment,brand_id,digest,user_id,expires_at) VALUES
 ('production','fwd',sha256(convert_to(repeat('C',43),'UTF8')),'88000000-0000-4000-8000-000000000001',now()+interval '10 minutes'),
 ('production','fwd',sha256(convert_to(repeat('E',43),'UTF8')),'88000000-0000-4000-8000-000000000002',now()+interval '10 minutes'),
 ('production','fwd',sha256(convert_to(repeat('R',43),'UTF8')),'88000000-0000-4000-8000-000000000003',now()+interval '10 minutes');
INSERT INTO public.treasury_treasury_roles VALUES
 ('production','fwd','88000000-0000-4000-8000-000000000002','evidence'),
 ('production','fwd','88000000-0000-4000-8000-000000000003','reviewer');
INSERT INTO public.treasury_native_accounts(environment,brand_id,id,asset,network,precision_digits,custody_ref,purpose) VALUES
 ('production','fwd','88000000-0000-4000-8000-000000000011','410000000000000000000000000000000000000001','TRON',6,'test-custody','custody'),
 ('production','fwd','88000000-0000-4000-8000-000000000012','410000000000000000000000000000000000000001','TRON',6,'test-clearing','fx_clearing');
INSERT INTO public.production_crypto_route_policies VALUES
 ('production','fwd',1,true,'410000000000000000000000000000000000000001',
 '88000000-0000-4000-8000-000000000011','88000000-0000-4000-8000-000000000012',1,1,'test-rate',
 now()-interval '1 minute',now()+interval '1 hour',1000000000,'test-approval');
INSERT INTO public.production_crypto_addresses VALUES
 ('production','fwd','410000000000000000000000000000000000000002','88000000-0000-4000-8000-000000000011');
SET LOCAL ROLE fwd_runtime;
DO $$ DECLARE o jsonb; BEGIN
 o:=public.create_production_crypto_order(repeat('C',43),'order',10000000);
 PERFORM public.claim_production_crypto_order(repeat('C',43),(o->>'id')::uuid,repeat('a',64));
 PERFORM set_config('test.crypto_order',o->>'id',true);
 BEGIN
  PERFORM public.attest_production_crypto_event(repeat('C',43),repeat('a',64),0,
   '410000000000000000000000000000000000000001','410000000000000000000000000000000000000002',10000000,clock_timestamp(),'test-proof');
  RAISE EXCEPTION 'Runtime attestation allowed';
 EXCEPTION WHEN insufficient_privilege THEN NULL; END;
END $$;
RESET ROLE;
SET LOCAL ROLE fwd_treasury_review_runtime;
DO $$ DECLARE result jsonb; BEGIN
 BEGIN
  PERFORM public.attest_production_crypto_event(repeat('C',43),repeat('a',64),0,
   '410000000000000000000000000000000000000001','410000000000000000000000000000000000000002',10000000,clock_timestamp(),'test-proof');
  RAISE EXCEPTION 'Unauthorized observer';
 EXCEPTION WHEN raise_exception THEN IF SQLERRM<>'treasury_restricted' THEN RAISE; END IF; END;
 PERFORM public.attest_production_crypto_event(repeat('E',43),repeat('a',64),0,
   '410000000000000000000000000000000000000001','410000000000000000000000000000000000000002',10000000,clock_timestamp(),'test-proof');
 result:=public.decide_production_crypto_deposit(repeat('R',43),current_setting('test.crypto_order')::uuid,true,0,'Verified','TR-00000001-001-01-00001');
 IF result->>'status'<>'credited' THEN RAISE EXCEPTION 'Credit failed'; END IF;
 result:=public.decide_production_crypto_deposit(repeat('R',43),current_setting('test.crypto_order')::uuid,true,0,'Verified','TR-00000001-001-01-00002');
 IF result->>'status'<>'credited' THEN RAISE EXCEPTION 'Replay failed'; END IF;
END $$;
RESET ROLE;
INSERT INTO public.production_crypto_addresses VALUES
 ('production','fwd','410000000000000000000000000000000000000003','88000000-0000-4000-8000-000000000011');
SET LOCAL ROLE fwd_runtime;
DO $$ DECLARE o jsonb; BEGIN
 o:=public.create_production_crypto_order(repeat('C',43),'order-2',1000000);
 PERFORM set_config('test.crypto_retry',o->>'id',true);
 PERFORM public.claim_production_crypto_order(repeat('C',43),(o->>'id')::uuid,repeat('b',64));
END $$;
RESET ROLE;
SET LOCAL ROLE fwd_treasury_review_runtime;
SELECT public.decide_production_crypto_deposit(repeat('R',43),current_setting('test.crypto_retry')::uuid,false,NULL,'Wrong transaction','TR-00000001-001-01-00003');
RESET ROLE;
SET LOCAL ROLE fwd_runtime;
DO $$ DECLARE result jsonb; BEGIN
 result:=public.claim_production_crypto_order(repeat('C',43),current_setting('test.crypto_retry')::uuid,repeat('c',64));
 IF result->>'attempt'<>'2' THEN RAISE EXCEPTION 'Claim correction failed'; END IF;
END $$;
RESET ROLE;
SET CONSTRAINTS ALL IMMEDIATE;
DO $$ BEGIN
 IF (SELECT balance FROM public.ledger_accounts WHERE owner_id='88000000-0000-4000-8000-000000000001' AND currency='USD')<>10000000
 OR (SELECT count(*) FROM public.treasury_crypto_reviews WHERE journal_id IS NOT NULL)<>1
 THEN RAISE EXCEPTION 'Credit conservation failed'; END IF;
END $$;
ROLLBACK;
