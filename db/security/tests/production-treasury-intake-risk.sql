\set ON_ERROR_STOP on
-- Disposable database only. All valuation and custody data are synthetic.
BEGIN;
INSERT INTO public.users(environment,brand_id,id,username,display_name) VALUES
 ('production','fwd','69000000-0000-4000-8000-000000000001','riskbuyer','Risk fixture');
INSERT INTO public.wallets(environment,brand_id,user_id) VALUES
 ('production','fwd','69000000-0000-4000-8000-000000000001');
INSERT INTO public.sessions(environment,brand_id,digest,user_id,expires_at) VALUES
 ('production','fwd',sha256(convert_to(repeat('G',43),'UTF8')),'69000000-0000-4000-8000-000000000001',now()+interval '10 minutes');
INSERT INTO public.treasury_native_accounts(environment,brand_id,id,asset,network,precision_digits,custody_ref,purpose) VALUES
 ('production','fwd','69000000-0000-4000-8000-000000000011','IRR','bank',0,'test-custody','custody'),
 ('production','fwd','69000000-0000-4000-8000-000000000012','IRR','bank',0,'test-clearing','fx_clearing');
INSERT INTO public.production_irr_route_policies VALUES
 ('production','fwd',1,true,'0000000000000000','69000000-0000-4000-8000-000000000011',
 '69000000-0000-4000-8000-000000000012',800000,now()-interval '1 minute',now()+interval '1 hour',1000000000,'test-approval');
SET LOCAL ROLE fwd_runtime;
DO $$ BEGIN
 BEGIN
  PERFORM public.create_production_irr_order(repeat('G',43),'no-snapshot',80000000);
  RAISE EXCEPTION 'Missing valuation accepted';
 EXCEPTION WHEN raise_exception THEN
  IF SQLERRM<>'policy_unavailable' THEN RAISE; END IF;
 END;
END $$;
RESET ROLE;
INSERT INTO public.production_treasury_risk_snapshots VALUES
 ('production','fwd',1,clock_timestamp()-interval '1 second',clock_timestamp()+interval '1 hour',
  110000000,0,1000,1000000000,'test-valuation','test-approval');
SET LOCAL ROLE fwd_runtime;
DO $$
DECLARE first jsonb; replay jsonb;
BEGIN
 first:=public.create_production_irr_order(repeat('G',43),'first',80000000);
 replay:=public.create_production_irr_order(repeat('G',43),'first',80000000);
 IF first<>replay THEN RAISE EXCEPTION 'Intake replay failed'; END IF;
 BEGIN
  PERFORM public.create_production_irr_order(repeat('G',43),'over-limit',1);
  RAISE EXCEPTION 'Stress ceiling exceeded';
 EXCEPTION WHEN raise_exception THEN
  IF SQLERRM<>'treasury_limit' THEN RAISE; END IF;
 END;
 BEGIN
  INSERT INTO public.production_treasury_risk_snapshots SELECT * FROM public.production_treasury_risk_snapshots;
  RAISE EXCEPTION 'Runtime could publish valuation';
 EXCEPTION WHEN insufficient_privilege THEN NULL;
 END;
END $$;
RESET ROLE;
ROLLBACK;
