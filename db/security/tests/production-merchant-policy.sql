BEGIN;
INSERT INTO public.users(environment,brand_id,id,username,display_name) VALUES
 ('production','fwd','86000000-0000-4000-8000-000000000001','policyproposer','Proposer'),
 ('production','fwd','86000000-0000-4000-8000-000000000002','policyreviewer','Reviewer');
INSERT INTO public.sessions(environment,brand_id,digest,user_id,expires_at) VALUES
 ('production','fwd',sha256(convert_to(repeat('P',43),'UTF8')),'86000000-0000-4000-8000-000000000001',now()+interval '10 minutes'),
 ('production','fwd',sha256(convert_to(repeat('R',43),'UTF8')),'86000000-0000-4000-8000-000000000002',now()+interval '10 minutes');
INSERT INTO public.production_admin_roles VALUES
 ('production','fwd','86000000-0000-4000-8000-000000000001','finance',true),
 ('production','fwd','86000000-0000-4000-8000-000000000002','finance',true);
SET LOCAL ROLE fwd_runtime;
DO $$
DECLARE id uuid:='86000000-0000-4000-8000-000000000011';
BEGIN
 PERFORM public.propose_production_merchant_policy(repeat('P',43),id,20,3,'Reviewed limits');
 BEGIN
  PERFORM public.decide_production_merchant_policy(repeat('P',43),id,true);
  RAISE EXCEPTION 'Self approval';
 EXCEPTION WHEN raise_exception THEN IF SQLERRM<>'admin_forbidden' THEN RAISE; END IF; END;
 IF public.decide_production_merchant_policy(repeat('R',43),id,true)<>1
 OR public.decide_production_merchant_policy(repeat('R',43),id,true)<>1
 THEN RAISE EXCEPTION 'Policy replay failed'; END IF;
 IF jsonb_array_length(public.read_production_merchant_policy(repeat('R',43))->'versions')<>1
 THEN RAISE EXCEPTION 'Policy missing'; END IF;
END $$;
RESET ROLE;
DO $$ BEGIN
 IF NOT EXISTS (SELECT 1 FROM public.merchant_policy WHERE environment='production' AND brand_id='fwd'
 AND version=1 AND checkout_bps=150 AND exit_bps=370 AND daily_orders=20 AND daily_small_change=3)
 THEN RAISE EXCEPTION 'Fee policy mismatch'; END IF;
END $$;
ROLLBACK;
