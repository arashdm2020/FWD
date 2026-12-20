BEGIN;
-- Synthetic valuation fixture for this isolated transaction only.
INSERT INTO public.production_treasury_risk_snapshots VALUES
 ('production','fwd',1,clock_timestamp()-interval '1 second',clock_timestamp()+interval '1 hour',
  1000000000000,0,1000,1000000000000,'test-valuation','test-approval');

INSERT INTO public.users(environment,brand_id,id,username,display_name) VALUES
 ('production','fwd','87000000-0000-4000-8000-000000000001','cryptobuyer','Buyer'),
 ('production','fwd','87000000-0000-4000-8000-000000000002','cryptoother','Other');
INSERT INTO public.wallets(environment,brand_id,user_id) VALUES
 ('production','fwd','87000000-0000-4000-8000-000000000001'),('production','fwd','87000000-0000-4000-8000-000000000002');
INSERT INTO public.sessions(environment,brand_id,digest,user_id,expires_at) VALUES
 ('production','fwd',sha256(convert_to(repeat('C',43),'UTF8')),'87000000-0000-4000-8000-000000000001',now()+interval '10 minutes'),
 ('production','fwd',sha256(convert_to(repeat('O',43),'UTF8')),'87000000-0000-4000-8000-000000000002',now()+interval '10 minutes');
INSERT INTO public.treasury_native_accounts(environment,brand_id,id,asset,network,precision_digits,custody_ref,purpose) VALUES
 ('production','fwd','87000000-0000-4000-8000-000000000011','410000000000000000000000000000000000000001','TRON',6,'test-custody','custody'),
 ('production','fwd','87000000-0000-4000-8000-000000000012','410000000000000000000000000000000000000001','TRON',6,'test-clearing','fx_clearing');
INSERT INTO public.production_crypto_route_policies VALUES
 ('production','fwd',1,true,'410000000000000000000000000000000000000001',
 '87000000-0000-4000-8000-000000000011','87000000-0000-4000-8000-000000000012',1,1,'test-rate',
 now()-interval '1 minute',now()+interval '1 hour',1000000000,'test-approval');
INSERT INTO public.production_crypto_addresses VALUES
 ('production','fwd','410000000000000000000000000000000000000002','87000000-0000-4000-8000-000000000011');
SET LOCAL ROLE fwd_runtime;
DO $$
DECLARE o jsonb; retry jsonb; id uuid;
BEGIN
 o:=public.create_production_crypto_order(repeat('C',43),'order-1',10000000);
 retry:=public.create_production_crypto_order(repeat('C',43),'order-1',10000000);
 IF o<>retry OR o->>'usdUnits'<>'10000000' THEN RAISE EXCEPTION 'Quote replay failed'; END IF;
 id:=(o->>'id')::uuid;
 BEGIN
  PERFORM public.claim_production_crypto_order(repeat('O',43),id,repeat('a',64));
  RAISE EXCEPTION 'Foreign claim';
 EXCEPTION WHEN raise_exception THEN IF SQLERRM<>'not_found' THEN RAISE; END IF; END;
 PERFORM public.claim_production_crypto_order(repeat('C',43),id,repeat('a',64));
 PERFORM public.claim_production_crypto_order(repeat('C',43),id,repeat('a',64));
 BEGIN
  PERFORM public.create_production_crypto_order(repeat('O',43),'order-2',10000000);
  RAISE EXCEPTION 'Address reused';
 EXCEPTION WHEN raise_exception THEN IF SQLERRM<>'policy_unavailable' THEN RAISE; END IF; END;
END $$;
RESET ROLE;
DO $$ BEGIN
 IF EXISTS (SELECT 1 FROM public.treasury_crypto_reviews) THEN RAISE EXCEPTION 'Unverified credit'; END IF;
END $$;
ROLLBACK;
