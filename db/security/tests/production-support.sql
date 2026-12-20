BEGIN;
INSERT INTO public.users(environment,brand_id,id,username,display_name) VALUES
 ('production','fwd','83000000-0000-4000-8000-000000000001','supportuser','Support user'),
 ('production','fwd','83000000-0000-4000-8000-000000000002','supportstaff','Support staff'),
 ('production','fwd','83000000-0000-4000-8000-000000000003','supportother','Other user');
INSERT INTO public.sessions(environment,brand_id,digest,user_id,expires_at) VALUES
 ('production','fwd',sha256(convert_to(repeat('A',43),'UTF8')),'83000000-0000-4000-8000-000000000001',now()+interval '10 minutes'),
 ('production','fwd',sha256(convert_to(repeat('B',43),'UTF8')),'83000000-0000-4000-8000-000000000002',now()+interval '10 minutes'),
 ('production','fwd',sha256(convert_to(repeat('C',43),'UTF8')),'83000000-0000-4000-8000-000000000003',now()+interval '10 minutes');
INSERT INTO public.production_admin_roles VALUES ('production','fwd','83000000-0000-4000-8000-000000000002','support',true);
SET LOCAL ROLE fwd_runtime;
DO $$
DECLARE ticket uuid:='83000000-0000-4000-8000-000000000011'; result jsonb;
BEGIN
 result:=public.write_production_support(repeat('A',43),ticket,ticket,'create','Test request');
 IF result IS DISTINCT FROM public.write_production_support(repeat('A',43),ticket,ticket,'create','Test request') THEN RAISE EXCEPTION 'Retry mismatch'; END IF;
 IF public.read_production_support(repeat('C',43),false,ticket)<>'[]'::jsonb THEN RAISE EXCEPTION 'Ticket leaked'; END IF;
 BEGIN
  PERFORM public.write_production_support(repeat('C',43),'83000000-0000-4000-8000-000000000012',ticket,'reply','Unauthorized');
  RAISE EXCEPTION 'Foreign reply accepted';
 EXCEPTION WHEN raise_exception THEN IF SQLERRM<>'not_found' THEN RAISE; END IF; END;
 BEGIN
  PERFORM public.read_production_support(repeat('A',43),true,ticket);
  RAISE EXCEPTION 'Staff access accepted';
 EXCEPTION WHEN raise_exception THEN IF SQLERRM<>'admin_forbidden' THEN RAISE; END IF; END;
 PERFORM public.write_production_support(repeat('B',43),'83000000-0000-4000-8000-000000000013',ticket,'staff_reply','Test response');
 PERFORM public.write_production_support(repeat('B',43),'83000000-0000-4000-8000-000000000014',ticket,'close','');
 IF public.read_production_support(repeat('A',43),false,ticket)->0->>'status'<>'closed' THEN RAISE EXCEPTION 'Close failed'; END IF;
 result:=public.read_production_notifications(repeat('A',43));
 IF jsonb_array_length(result)<>2 OR result->0->>'kind'<>'support' THEN RAISE EXCEPTION 'Notification missing'; END IF;
 IF public.read_production_notifications(repeat('C',43))<>'[]'::jsonb THEN RAISE EXCEPTION 'Notification leaked'; END IF;
 PERFORM public.mark_production_notification_read(repeat('A',43),(result->0->>'id')::uuid);
 IF public.read_production_notifications(repeat('A',43))->0->>'read'<>'true' THEN RAISE EXCEPTION 'Read marker missing'; END IF;
 BEGIN
  PERFORM public.mark_production_notification_read(repeat('C',43),(result->0->>'id')::uuid);
  RAISE EXCEPTION 'Foreign notification accepted';
 EXCEPTION WHEN raise_exception THEN IF SQLERRM<>'not_found' THEN RAISE; END IF; END;
 IF has_table_privilege(current_user,'public.production_support_events','INSERT') THEN RAISE EXCEPTION 'Direct write allowed'; END IF;
END;
$$;
RESET ROLE;
ROLLBACK;
