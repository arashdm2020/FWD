BEGIN;
INSERT INTO public.users(environment,brand_id,id,username,display_name) VALUES
 ('production','fwd','85000000-0000-4000-8000-000000000001','merchantproposer','Proposer'),
 ('production','fwd','85000000-0000-4000-8000-000000000002','merchantreviewer','Reviewer'),
 ('production','fwd','85000000-0000-4000-8000-000000000003','merchantmanager','Manager');
INSERT INTO public.wallets(environment,brand_id,user_id,verified) VALUES
 ('production','fwd','85000000-0000-4000-8000-000000000003',true);
INSERT INTO public.sessions(environment,brand_id,digest,user_id,expires_at) VALUES
 ('production','fwd',sha256(convert_to(repeat('P',43),'UTF8')),'85000000-0000-4000-8000-000000000001',now()+interval '10 minutes'),
 ('production','fwd',sha256(convert_to(repeat('R',43),'UTF8')),'85000000-0000-4000-8000-000000000002',now()+interval '10 minutes');
INSERT INTO public.production_admin_roles VALUES
 ('production','fwd','85000000-0000-4000-8000-000000000001','finance',true),
 ('production','fwd','85000000-0000-4000-8000-000000000002','risk',true);
SET LOCAL ROLE fwd_runtime;
DO $$
DECLARE target uuid:='85000000-0000-4000-8000-000000000003'; id uuid:='85000000-0000-4000-8000-000000000011';
BEGIN
 BEGIN
  PERFORM public.propose_production_merchant(repeat('R',43),id,target,'Test','Review');
  RAISE EXCEPTION 'Unauthorized proposal';
 EXCEPTION WHEN raise_exception THEN IF SQLERRM<>'admin_forbidden' THEN RAISE; END IF; END;
 PERFORM public.propose_production_merchant(repeat('P',43),id,target,'Test','Review');
 PERFORM public.propose_production_merchant(repeat('P',43),id,target,'Test','Review');
 BEGIN
  PERFORM public.decide_production_merchant(repeat('P',43),id,true);
  RAISE EXCEPTION 'Self approval';
 EXCEPTION WHEN raise_exception THEN IF SQLERRM<>'admin_forbidden' THEN RAISE; END IF; END;
 IF NOT public.decide_production_merchant(repeat('R',43),id,true) OR NOT public.decide_production_merchant(repeat('R',43),id,true)
 THEN RAISE EXCEPTION 'Approval failed'; END IF;
 IF jsonb_array_length(public.read_production_merchant_applications(repeat('R',43)))<>1 THEN RAISE EXCEPTION 'Audit missing'; END IF;
END $$;
RESET ROLE;
DO $$ BEGIN
 IF (SELECT count(*) FROM public.ledger_accounts WHERE service_id='85000000-0000-4000-8000-000000000011'
 AND purpose='merchant' AND balance=0 AND reserved=0)<>2
 OR NOT EXISTS (SELECT 1 FROM public.merchant_services WHERE id='85000000-0000-4000-8000-000000000011' AND settlement_route='disabled')
 THEN RAISE EXCEPTION 'Onboarding accounting invariant failed'; END IF;
END $$;
ROLLBACK;
