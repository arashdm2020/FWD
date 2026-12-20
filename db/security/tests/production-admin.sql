\set ON_ERROR_STOP on
BEGIN;
INSERT INTO public.users (environment,brand_id,id,username,display_name) VALUES
 ('production','fwd','80000000-0000-4000-8000-000000000001','riskone','Risk 1'),
 ('production','fwd','80000000-0000-4000-8000-000000000002','risktwo','Risk 2'),
 ('production','fwd','80000000-0000-4000-8000-000000000003','risktarget','Target');
INSERT INTO public.wallets(environment,brand_id,user_id) VALUES ('production','fwd','80000000-0000-4000-8000-000000000003');
INSERT INTO public.production_admin_roles VALUES
 ('production','fwd','80000000-0000-4000-8000-000000000001','risk',true),
 ('production','fwd','80000000-0000-4000-8000-000000000002','risk',true);
INSERT INTO public.sessions(environment,brand_id,digest,user_id,expires_at) VALUES
 ('production','fwd',sha256(convert_to(repeat('M',43),'UTF8')),'80000000-0000-4000-8000-000000000001',now()+interval '10 minutes'),
 ('production','fwd',sha256(convert_to(repeat('N',43),'UTF8')),'80000000-0000-4000-8000-000000000002',now()+interval '10 minutes'),
 ('production','fwd',sha256(convert_to(repeat('O',43),'UTF8')),'80000000-0000-4000-8000-000000000003',now()+interval '10 minutes');
SET LOCAL ROLE fwd_runtime;
DO $$
BEGIN
 BEGIN
  PERFORM public.read_production_admin_health(repeat('O',43));
  RAISE EXCEPTION 'Non-admin accepted';
 EXCEPTION WHEN raise_exception THEN IF SQLERRM<>'admin_forbidden' THEN RAISE; END IF; END;
 PERFORM public.propose_production_wallet_restriction(repeat('M',43),'80000000-0000-4000-8000-000000000004',
 '80000000-0000-4000-8000-000000000003',true,'Test review','test-case');
 BEGIN
  PERFORM public.decide_production_wallet_restriction(repeat('M',43),'80000000-0000-4000-8000-000000000004',true);
  RAISE EXCEPTION 'Self approval accepted';
 EXCEPTION WHEN raise_exception THEN IF SQLERRM<>'admin_forbidden' THEN RAISE; END IF; END;
 IF NOT public.decide_production_wallet_restriction(repeat('N',43),'80000000-0000-4000-8000-000000000004',true)
 THEN RAISE EXCEPTION 'Independent approval failed'; END IF;
END;
$$;
RESET ROLE;
DO $$
BEGIN
 IF (SELECT enabled FROM public.wallets WHERE user_id='80000000-0000-4000-8000-000000000003')
 OR (SELECT count(*) FROM public.production_admin_decisions)<>1 THEN RAISE EXCEPTION 'Restriction not applied'; END IF;
END;
$$;
ROLLBACK;
