BEGIN;
INSERT INTO public.users(environment,brand_id,id,username,display_name) VALUES
 ('production','fwd','83000000-0000-4000-8000-000000000001','policyexecutor','Executor'),
 ('production','fwd','83000000-0000-4000-8000-000000000002','policyreviewer','Reviewer');
INSERT INTO public.sessions(environment,brand_id,digest,user_id,expires_at) VALUES
 ('production','fwd',sha256(convert_to(repeat('T',43),'UTF8')),'83000000-0000-4000-8000-000000000001',now()+interval '10 minutes'),
 ('production','fwd',sha256(convert_to(repeat('U',43),'UTF8')),'83000000-0000-4000-8000-000000000002',now()+interval '10 minutes');
INSERT INTO public.treasury_treasury_roles VALUES
 ('production','fwd','83000000-0000-4000-8000-000000000001','executor'),
 ('production','fwd','83000000-0000-4000-8000-000000000001','reviewer'),
 ('production','fwd','83000000-0000-4000-8000-000000000002','reviewer');
SET LOCAL ROLE fwd_runtime;
DO $$
DECLARE stopped jsonb; resumed jsonb;
BEGIN
 stopped:=public.change_production_payout_policy(repeat('T',43),0,true,'Safety stop');
 IF stopped->>'version'<>'1' OR stopped IS DISTINCT FROM public.change_production_payout_policy(repeat('T',43),0,true,'Safety stop')
 THEN RAISE EXCEPTION 'Stop replay failed'; END IF;
 BEGIN
  PERFORM public.change_production_payout_policy(repeat('T',43),1,false,'Resume');
  RAISE EXCEPTION 'Self resume accepted';
 EXCEPTION WHEN raise_exception THEN IF SQLERRM<>'treasury_restricted' THEN RAISE; END IF; END;
 resumed:=public.change_production_payout_policy(repeat('U',43),1,false,'Independent review');
 IF resumed->>'version'<>'2' THEN RAISE EXCEPTION 'Resume failed'; END IF;
END;
$$;
RESET ROLE;
ROLLBACK;
