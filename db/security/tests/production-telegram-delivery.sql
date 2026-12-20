BEGIN;
INSERT INTO public.users(environment,brand_id,id,username,display_name) VALUES ('production','fwd','95000000-0000-4000-8000-000000000001','telegramnotice','Test');
INSERT INTO public.identity_links VALUES ('production','fwd','telegram','123456789','95000000-0000-4000-8000-000000000001');
INSERT INTO public.sessions(environment,brand_id,digest,user_id,expires_at) VALUES
 ('production','fwd',sha256(convert_to(repeat('T',43),'UTF8')),'95000000-0000-4000-8000-000000000001',now()+interval '10 minutes');
SET LOCAL ROLE fwd_runtime;
DO $$ BEGIN
 IF public.production_telegram_preference(repeat('T',43),NULL)->>'enabled'<>'false' THEN RAISE EXCEPTION 'Default consent'; END IF;
 PERFORM public.production_telegram_preference(repeat('T',43),true);
 BEGIN
  PERFORM public.lease_production_telegram_delivery();
  RAISE EXCEPTION 'Runtime worker access';
 EXCEPTION WHEN insufficient_privilege THEN NULL; END;
END $$;
RESET ROLE;
INSERT INTO public.production_notifications(environment,brand_id,recipient,kind,source,resource_id)
 VALUES ('production','fwd','95000000-0000-4000-8000-000000000001','support','test','95000000-0000-4000-8000-000000000002');
SET LOCAL ROLE fwd_telegram_delivery_worker;
DO $$ DECLARE job jsonb; BEGIN
 job:=public.lease_production_telegram_delivery();
 IF job->>'chatId'<>'123456789' OR job->>'lease' IS NULL THEN RAISE EXCEPTION 'Lease failed'; END IF;
 IF NOT public.finish_production_telegram_delivery((job->>'lease')::uuid,false,false,60) THEN RAISE EXCEPTION 'Retry failed'; END IF;
END $$;
RESET ROLE;
SET LOCAL ROLE fwd_runtime;
SELECT public.production_telegram_preference(repeat('T',43),false);
RESET ROLE;
DO $$ BEGIN
 IF EXISTS (SELECT 1 FROM public.production_telegram_deliveries WHERE status IN ('pending','leased'))
 THEN RAISE EXCEPTION 'Opt-out failed'; END IF;
END $$;
ROLLBACK;
