BEGIN;
INSERT INTO public.users(environment,brand_id,id,username,display_name) VALUES
 ('production','fwd','84000000-0000-4000-8000-000000000001','vipproposer','Proposer'),
 ('production','fwd','84000000-0000-4000-8000-000000000002','vipreviewer','Reviewer'),
 ('production','fwd','84000000-0000-4000-8000-000000000003','viptarget','Target');
INSERT INTO public.wallets(environment,brand_id,user_id) VALUES ('production','fwd','84000000-0000-4000-8000-000000000003');
INSERT INTO public.sessions(environment,brand_id,digest,user_id,expires_at) VALUES
 ('production','fwd',sha256(convert_to(repeat('P',43),'UTF8')),'84000000-0000-4000-8000-000000000001',now()+interval '10 minutes'),
 ('production','fwd',sha256(convert_to(repeat('R',43),'UTF8')),'84000000-0000-4000-8000-000000000002',now()+interval '10 minutes'),
 ('production','fwd',sha256(convert_to(repeat('T',43),'UTF8')),'84000000-0000-4000-8000-000000000003',now()+interval '10 minutes');
INSERT INTO public.production_admin_roles VALUES
 ('production','fwd','84000000-0000-4000-8000-000000000001','finance',true),
 ('production','fwd','84000000-0000-4000-8000-000000000002','finance',true);
INSERT INTO public.vip_plans VALUES ('production','fwd',3,true);
INSERT INTO public.vip_grants(environment,brand_id,subject_id,source,source_key,starts_at,ends_at,reason)
 VALUES ('production','fwd','84000000-0000-4000-8000-000000000003','purchase','test-purchase',now(),now()+interval '3 months','Test purchase');
SET LOCAL ROLE fwd_runtime;
DO $$
DECLARE target uuid:='84000000-0000-4000-8000-000000000003';
 grant_id uuid:='84000000-0000-4000-8000-000000000011';
 revoke_id uuid:='84000000-0000-4000-8000-000000000012';
BEGIN
 BEGIN
  PERFORM public.propose_production_vip(repeat('T',43),grant_id,target,'grant',3,NULL,'Test');
  RAISE EXCEPTION 'Unauthorized proposal';
 EXCEPTION WHEN raise_exception THEN IF SQLERRM<>'admin_forbidden' THEN RAISE; END IF; END;
 PERFORM public.propose_production_vip(repeat('P',43),grant_id,target,'grant',3,NULL,'Test');
 BEGIN
  PERFORM public.decide_production_vip(repeat('P',43),grant_id,true);
  RAISE EXCEPTION 'Self approval';
 EXCEPTION WHEN raise_exception THEN IF SQLERRM<>'admin_forbidden' THEN RAISE; END IF; END;
 IF NOT public.decide_production_vip(repeat('R',43),grant_id,true) THEN RAISE EXCEPTION 'Grant failed'; END IF;
 IF NOT public.decide_production_vip(repeat('R',43),grant_id,true) THEN RAISE EXCEPTION 'Replay failed'; END IF;
 PERFORM public.propose_production_vip(repeat('P',43),revoke_id,target,'revoke',NULL,grant_id,'Test revoke');
 PERFORM public.decide_production_vip(repeat('R',43),revoke_id,true);
 IF jsonb_array_length(public.read_production_vip_actions(repeat('R',43))->'actions')<>2 THEN RAISE EXCEPTION 'Audit missing'; END IF;
END;
$$;
RESET ROLE;
DO $$
BEGIN
 IF NOT EXISTS (SELECT 1 FROM public.vip_grants WHERE source='admin' AND revoked_at IS NOT NULL)
 OR NOT EXISTS (SELECT 1 FROM public.vip_grants WHERE source='purchase' AND revoked_at IS NULL)
 THEN RAISE EXCEPTION 'VIP source isolation failed'; END IF;
END;
$$;
ROLLBACK;
