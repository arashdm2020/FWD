-- Disposable acceptance database only.
BEGIN;
INSERT INTO public.users(environment,brand_id,id,username,display_name) VALUES
 ('production','fwd','82000000-0000-4000-8000-000000000001','overviewtest','Overview test'),
 ('production','fwd','82000000-0000-4000-8000-000000000002','overviewother','Other test');
INSERT INTO public.sessions(environment,brand_id,digest,user_id,expires_at) VALUES
 ('production','fwd',sha256(convert_to(repeat('L',43),'UTF8')),'82000000-0000-4000-8000-000000000001',now()+interval '10 minutes'),
 ('production','fwd',sha256(convert_to(repeat('M',43),'UTF8')),'82000000-0000-4000-8000-000000000002',now()+interval '10 minutes');
INSERT INTO public.treasury_treasury_roles VALUES ('production','fwd','82000000-0000-4000-8000-000000000001','reviewer');
INSERT INTO public.treasury_payout_inventory(environment,brand_id,asset,network,precision,available,held,delivered)
 VALUES ('production','fwd','USDT','TRON',6,123456789012345678901234567890,12,34);
SET LOCAL ROLE fwd_runtime;
DO $$
DECLARE report jsonb;
BEGIN
 BEGIN
  PERFORM public.read_production_treasury_overview(repeat('M',43));
  RAISE EXCEPTION 'Unauthorized overview accepted';
 EXCEPTION WHEN raise_exception THEN IF SQLERRM<>'treasury_restricted' THEN RAISE; END IF; END;
 BEGIN
  PERFORM public.read_production_treasury_overview(repeat('X',43));
  RAISE EXCEPTION 'Invalid session accepted';
 EXCEPTION WHEN invalid_authorization_specification THEN NULL; END;
 IF has_table_privilege(current_user,'public.treasury_payout_inventory','SELECT') THEN
  RAISE EXCEPTION 'Runtime can read treasury inventory directly';
 END IF;
 report:=public.read_production_treasury_overview(repeat('L',43));
 IF report->>'dispatch'<>'disabled' OR report->>'externalVerification'<>'unavailable'
  OR report->>'payoutStopped'<>'true' OR report->'inventory'->0->>'available'<>'123456789012345678901234567890'
 THEN RAISE EXCEPTION 'Overview mismatch: %',report; END IF;
END;
$$;
RESET ROLE;
ROLLBACK;
