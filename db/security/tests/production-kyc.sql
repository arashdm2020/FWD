BEGIN;
INSERT INTO public.users(environment,brand_id,id,username,display_name) VALUES
 ('production','fwd','89000000-0000-4000-8000-000000000001','kycsubject','Subject'),
 ('production','fwd','89000000-0000-4000-8000-000000000002','kycreviewer','Reviewer'),
 ('production','fwd','89000000-0000-4000-8000-000000000003','kycother','Other');
INSERT INTO public.wallets(environment,brand_id,user_id) VALUES ('production','fwd','89000000-0000-4000-8000-000000000001'),('production','fwd','89000000-0000-4000-8000-000000000003');
INSERT INTO public.sessions(environment,brand_id,digest,user_id,expires_at) VALUES
 ('production','fwd',sha256(convert_to(repeat('K',43),'UTF8')),'89000000-0000-4000-8000-000000000001',now()+interval '10 minutes'),
 ('production','fwd',sha256(convert_to(repeat('O',43),'UTF8')),'89000000-0000-4000-8000-000000000003',now()+interval '10 minutes'),
 ('production','fwd',sha256(convert_to(repeat('R',43),'UTF8')),'89000000-0000-4000-8000-000000000002',now()+interval '10 minutes');
INSERT INTO public.production_admin_roles VALUES ('production','fwd','89000000-0000-4000-8000-000000000002','risk',true);
SET LOCAL ROLE fwd_runtime;
DO $$ DECLARE id uuid:='89000000-0000-4000-8000-000000000011'; BEGIN
 PERFORM public.submit_production_kyc(repeat('K',43),id,'IR','passport','evidence-test');
 PERFORM public.submit_production_kyc(repeat('K',43),id,'IR','passport','evidence-test');
 BEGIN
  PERFORM public.decide_production_kyc(repeat('K',43),id,true,'Review',repeat('a',64));
  RAISE EXCEPTION 'Unauthorized decision';
 EXCEPTION WHEN raise_exception THEN IF SQLERRM<>'admin_forbidden' THEN RAISE; END IF; END;
 IF NOT public.decide_production_kyc(repeat('R',43),id,true,'Verified evidence',repeat('a',64)) THEN RAISE EXCEPTION 'Approval failed'; END IF;
 IF NOT public.decide_production_kyc(repeat('R',43),id,true,'Verified evidence',repeat('a',64)) THEN RAISE EXCEPTION 'Replay failed'; END IF;
 PERFORM public.revoke_production_kyc(repeat('R',43),'89000000-0000-4000-8000-000000000012',
 '89000000-0000-4000-8000-000000000001','Evidence expired');
 PERFORM public.submit_production_kyc(repeat('O',43),'89000000-0000-4000-8000-000000000013','IR','passport','evidence-other');
 BEGIN
  PERFORM public.decide_production_kyc(repeat('R',43),'89000000-0000-4000-8000-000000000013',true,'Duplicate',repeat('a',64));
  RAISE EXCEPTION 'Duplicate identity accepted';
 EXCEPTION WHEN raise_exception THEN IF SQLERRM<>'identity_duplicate' THEN RAISE; END IF; END;
END $$;
RESET ROLE;
DO $$ BEGIN
 IF (SELECT verified FROM public.wallets WHERE user_id='89000000-0000-4000-8000-000000000001')
 OR NOT EXISTS (SELECT 1 FROM public.production_kyc_revocations) THEN RAISE EXCEPTION 'Revocation failed'; END IF;
END $$;
ROLLBACK;
