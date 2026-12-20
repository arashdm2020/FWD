BEGIN;
INSERT INTO public.users(environment,brand_id,id,username,display_name) VALUES
 ('production','fwd','81000000-0000-4000-8000-000000000001','treasurytest','Treasury test'),
 ('production','fwd','81000000-0000-4000-8000-000000000002','outsidertest','Outsider');
INSERT INTO public.sessions(environment,brand_id,digest,user_id,expires_at) VALUES
 ('production','fwd',sha256(convert_to(repeat('P',43),'UTF8')),'81000000-0000-4000-8000-000000000001',now()+interval '10 minutes'),
 ('production','fwd',sha256(convert_to(repeat('Q',43),'UTF8')),'81000000-0000-4000-8000-000000000002',now()+interval '10 minutes');
INSERT INTO public.treasury_treasury_roles VALUES ('production','fwd','81000000-0000-4000-8000-000000000001','reviewer');
SET LOCAL ROLE fwd_runtime;
DO $$
DECLARE first jsonb; replay jsonb;
BEGIN
 BEGIN
  PERFORM public.run_production_treasury_reconciliation(repeat('Q',43),'81000000-0000-4000-8000-000000000003');
  RAISE EXCEPTION 'Unauthorized reconciliation accepted';
 EXCEPTION WHEN raise_exception THEN IF SQLERRM<>'treasury_restricted' THEN RAISE; END IF; END;
 first:=public.run_production_treasury_reconciliation(repeat('P',43),'81000000-0000-4000-8000-000000000003');
 replay:=public.run_production_treasury_reconciliation(repeat('P',43),'81000000-0000-4000-8000-000000000003');
 IF first IS DISTINCT FROM replay OR first->'findings'<>'[]'::jsonb OR first->>'externalVerification'<>'unavailable'
 THEN RAISE EXCEPTION 'Reconciliation report mismatch'; END IF;
END;
$$;
RESET ROLE;
ROLLBACK;
