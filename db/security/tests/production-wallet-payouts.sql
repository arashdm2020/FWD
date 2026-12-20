BEGIN;
INSERT INTO public.users(environment,brand_id,id,username,display_name) VALUES
 ('production','fwd','91000000-0000-4000-8000-000000000001','payoutcustomer','Customer');
INSERT INTO public.wallets(environment,brand_id,user_id) VALUES ('production','fwd','91000000-0000-4000-8000-000000000001');
INSERT INTO public.sessions(environment,brand_id,digest,user_id,expires_at) VALUES
 ('production','fwd',sha256(convert_to(repeat('P',43),'UTF8')),'91000000-0000-4000-8000-000000000001',now()+interval '10 minutes');
INSERT INTO public.ledger_accounts(environment,brand_id,owner_id,purpose,currency,balance) VALUES
 ('production','fwd','91000000-0000-4000-8000-000000000001','wallet','USD',300000000);
INSERT INTO public.treasury_payout_policy VALUES ('production','fwd',1,false,NULL,'Isolated test',now());
INSERT INTO public.production_payout_routes VALUES
 ('production','fwd',1,true,'410000000000000000000000000000000000000001','410000000000000000000000000000000000000002',
 1,1,100000,1000,'test-rate',now()-interval '1 minute',now()+interval '1 hour',1000000000,'test-approval');
INSERT INTO public.treasury_payout_inventory VALUES
 ('production','fwd','410000000000000000000000000000000000000001','TRON',6,1000000000,0,0),
 ('production','fwd','TRX','TRON',6,100000,0,0);
SET LOCAL ROLE fwd_runtime;
SELECT set_config('test.payout',public.preview_production_wallet_payout(repeat('P',43),'first',120000000,'410000000000000000000000000000000000000003')->>'id',true);
SELECT set_config('test.second',public.preview_production_wallet_payout(repeat('P',43),'second',120000000,'410000000000000000000000000000000000000003')->>'id',true);
RESET ROLE;
INSERT INTO public.production_payout_stepups VALUES
 ('production','fwd',sha256(convert_to(repeat('P',43),'UTF8')),'91000000-0000-4000-8000-000000000001',current_setting('test.payout')::uuid,now()+interval '2 minutes',NULL),
 ('production','fwd',sha256(convert_to(repeat('P',43),'UTF8')),'91000000-0000-4000-8000-000000000001',current_setting('test.second')::uuid,now()+interval '2 minutes',NULL);
SET LOCAL ROLE fwd_runtime;
DO $$ BEGIN
 BEGIN
  PERFORM public.progress_production_wallet_payout(repeat('P',43),'91000000-0000-4000-8000-000000000099',true);
  RAISE EXCEPTION 'Missing payout accepted';
 EXCEPTION WHEN raise_exception THEN IF SQLERRM<>'not_found' THEN RAISE; END IF; END;
 PERFORM public.progress_production_wallet_payout(repeat('P',43),current_setting('test.payout')::uuid,true);
 PERFORM public.progress_production_wallet_payout(repeat('P',43),current_setting('test.payout')::uuid,true);
 BEGIN
  PERFORM public.progress_production_wallet_payout(repeat('P',43),current_setting('test.second')::uuid,true);
  RAISE EXCEPTION 'Quota exceeded';
 EXCEPTION WHEN raise_exception THEN IF SQLERRM<>'treasury_limit' THEN RAISE; END IF; END;
END $$;
RESET ROLE;
DO $$ BEGIN
 IF (SELECT reserved FROM public.ledger_accounts WHERE owner_id='91000000-0000-4000-8000-000000000001')<>120000000
 OR (SELECT reserved FROM public.usage_buckets WHERE user_id='91000000-0000-4000-8000-000000000001')<>120000000
 THEN RAISE EXCEPTION 'Reservation mismatch'; END IF;
END $$;
SET LOCAL ROLE fwd_runtime;
SELECT public.progress_production_wallet_payout(repeat('P',43),current_setting('test.payout')::uuid,false);
RESET ROLE;
DO $$ BEGIN
 IF EXISTS (SELECT 1 FROM public.ledger_accounts WHERE owner_id='91000000-0000-4000-8000-000000000001' AND reserved<>0)
 OR EXISTS (SELECT 1 FROM public.treasury_payout_inventory WHERE held<>0)
 OR EXISTS (SELECT 1 FROM public.usage_buckets WHERE reserved<>0)
 THEN RAISE EXCEPTION 'Release mismatch'; END IF;
END $$;
SET LOCAL ROLE fwd_runtime;
SELECT set_config('test.expire_payout',public.preview_production_wallet_payout(repeat('P',43),'third',100000000,'410000000000000000000000000000000000000003')->>'id',true);
RESET ROLE;
SET LOCAL ROLE fwd_runtime;
DO $$ BEGIN
 BEGIN
  PERFORM public.progress_production_wallet_payout(repeat('P',43),current_setting('test.expire_payout')::uuid,true);
  RAISE EXCEPTION 'Unverified payout accepted';
 EXCEPTION WHEN raise_exception THEN IF SQLERRM<>'payout_stepup_required' THEN RAISE; END IF; END;
 BEGIN
  PERFORM public.expire_production_wallet_payouts(100);
  RAISE EXCEPTION 'Runtime expiry access';
 EXCEPTION WHEN insufficient_privilege THEN NULL; END;
END $$;
RESET ROLE;
INSERT INTO public.production_payout_stepups VALUES
 ('production','fwd',sha256(convert_to(repeat('P',43),'UTF8')),'91000000-0000-4000-8000-000000000001',current_setting('test.expire_payout')::uuid,now()+interval '2 minutes',NULL);
SET LOCAL ROLE fwd_runtime;
SELECT public.progress_production_wallet_payout(repeat('P',43),current_setting('test.expire_payout')::uuid,true);
RESET ROLE;
UPDATE public.treasury_payouts SET expires_at=clock_timestamp()-interval '1 second'
 WHERE id=current_setting('test.expire_payout')::uuid;
SET LOCAL ROLE fwd_payout_expiry_runtime;
DO $$ BEGIN
 IF public.expire_production_wallet_payouts(100)<>1 THEN RAISE EXCEPTION 'Expiry failed'; END IF;
END $$;
RESET ROLE;
DO $$ BEGIN
 IF EXISTS (SELECT 1 FROM public.ledger_accounts WHERE owner_id='91000000-0000-4000-8000-000000000001' AND reserved<>0)
 OR EXISTS (SELECT 1 FROM public.treasury_payout_inventory WHERE held<>0)
 OR EXISTS (SELECT 1 FROM public.usage_buckets WHERE reserved<>0)
 OR NOT EXISTS (SELECT 1 FROM public.treasury_payouts WHERE id=current_setting('test.expire_payout')::uuid AND status='expired')
 THEN RAISE EXCEPTION 'Expiry release mismatch'; END IF;
END $$;
ROLLBACK;
