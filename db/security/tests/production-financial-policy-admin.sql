\set ON_ERROR_STOP on
BEGIN;
INSERT INTO public.users(environment,brand_id,id,username,display_name) VALUES
 ('production','fwd','68000000-0000-4000-8000-000000000001','financeproposer','Proposer'),
 ('production','fwd','68000000-0000-4000-8000-000000000002','financereviewer','Reviewer');
INSERT INTO public.sessions(environment,brand_id,digest,user_id,expires_at) VALUES
 ('production','fwd',sha256(convert_to(repeat('P',43),'UTF8')),'68000000-0000-4000-8000-000000000001',now()+interval '10 minutes'),
 ('production','fwd',sha256(convert_to(repeat('R',43),'UTF8')),'68000000-0000-4000-8000-000000000002',now()+interval '10 minutes');
INSERT INTO public.production_admin_roles VALUES
 ('production','fwd','68000000-0000-4000-8000-000000000001','finance',true),
 ('production','fwd','68000000-0000-4000-8000-000000000002','finance',true);
SET LOCAL ROLE fwd_runtime;
DO $$
DECLARE id uuid:='68000000-0000-4000-8000-000000000011'; result jsonb;
BEGIN
 PERFORM public.propose_production_financial_policy(repeat('P',43),id,1,0,500000000,200000000,15000000000,NULL,NULL,NULL,'USD only');
 BEGIN
  PERFORM public.decide_production_financial_policy(repeat('P',43),id,true);
  RAISE EXCEPTION 'Self approval accepted';
 EXCEPTION WHEN raise_exception THEN IF SQLERRM<>'admin_forbidden' THEN RAISE; END IF; END;
 result:=public.decide_production_financial_policy(repeat('R',43),id,true);
 IF result->>'financialVersion'<>'2' OR result->>'voucherVersion'<>'1'
 OR public.decide_production_financial_policy(repeat('R',43),id,true)<>result THEN RAISE EXCEPTION 'Publication failed'; END IF;
 IF public.read_production_financial_policy(repeat('R',43))->'voucher'->>'fxNumerator' IS NOT NULL
 THEN RAISE EXCEPTION 'Unapproved FX rate'; END IF;
 BEGIN
  PERFORM public.propose_production_financial_policy(repeat('P',43),'68000000-0000-4000-8000-000000000012',1,0,1,1,1,NULL,NULL,NULL,'stale');
  PERFORM public.decide_production_financial_policy(repeat('R',43),'68000000-0000-4000-8000-000000000012',true);
  RAISE EXCEPTION 'Stale publication accepted';
 EXCEPTION WHEN raise_exception THEN IF SQLERRM<>'stale_preview' THEN RAISE; END IF; END;
 BEGIN
  UPDATE public.active_financial_policies SET version=1;
  RAISE EXCEPTION 'Direct policy mutation accepted';
 EXCEPTION WHEN insufficient_privilege THEN NULL; END;
END $$;
RESET ROLE;
DO $$ BEGIN
 IF NOT EXISTS (SELECT 1 FROM public.financial_policies WHERE environment='production' AND brand_id='fwd' AND version=2
 AND standard_bps=100 AND vip_bps=10) THEN RAISE EXCEPTION 'Approved fee rates changed'; END IF;
END $$;
ROLLBACK;
