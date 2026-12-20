-- Opt-in Telegram notifications contain generic navigation only.
BEGIN;
CREATE ROLE fwd_telegram_delivery_worker NOLOGIN NOINHERIT;
GRANT USAGE ON SCHEMA public TO fwd_telegram_delivery_worker;
CREATE TABLE public.production_telegram_preferences (
 environment text NOT NULL CHECK(environment='production'),brand_id text NOT NULL,user_id uuid NOT NULL,
 enabled boolean NOT NULL,updated_at timestamptz NOT NULL DEFAULT clock_timestamp(),
 PRIMARY KEY(environment,brand_id,user_id),FOREIGN KEY(environment,brand_id,user_id) REFERENCES public.users
);
CREATE TABLE public.production_telegram_deliveries (
 environment text NOT NULL CHECK(environment='production'),brand_id text NOT NULL,id uuid NOT NULL,
 status text NOT NULL DEFAULT 'pending' CHECK(status IN ('pending','leased','delivered','dead','cancelled')),
 attempts integer NOT NULL DEFAULT 0 CHECK(attempts BETWEEN 0 AND 12),due_at timestamptz NOT NULL DEFAULT clock_timestamp(),
 lease uuid,lease_until timestamptz,
 PRIMARY KEY(environment,brand_id,id),FOREIGN KEY(environment,brand_id,id) REFERENCES public.production_notifications,
 CHECK((status='leased')=(lease IS NOT NULL AND lease_until IS NOT NULL))
);
CREATE INDEX ON public.production_telegram_deliveries(status,due_at);
REVOKE ALL ON public.production_telegram_preferences,public.production_telegram_deliveries FROM PUBLIC,fwd_runtime;
GRANT SELECT,INSERT,UPDATE ON public.production_telegram_preferences,public.production_telegram_deliveries TO fwd_voucher_executor;
GRANT SELECT ON public.production_notifications,public.identity_links TO fwd_voucher_executor;
CREATE FUNCTION public.enqueue_telegram_notification() RETURNS trigger
LANGUAGE plpgsql SECURITY DEFINER SET search_path=pg_catalog,public,pg_temp AS $$
BEGIN
 IF EXISTS (SELECT 1 FROM public.production_telegram_preferences WHERE (environment,brand_id,user_id)=
  (NEW.environment,NEW.brand_id,NEW.recipient) AND enabled) THEN
  INSERT INTO public.production_telegram_deliveries(environment,brand_id,id) VALUES (NEW.environment,NEW.brand_id,NEW.id) ON CONFLICT DO NOTHING;
 END IF;
 RETURN NEW;
END;
$$;
CREATE TRIGGER telegram_notification_enqueue AFTER INSERT ON public.production_notifications
 FOR EACH ROW EXECUTE FUNCTION public.enqueue_telegram_notification();
CREATE FUNCTION public.production_telegram_preference(p_token text,p_enabled boolean) RETURNS jsonb
LANGUAGE plpgsql SECURITY DEFINER SET search_path=pg_catalog,public,pg_temp AS $$
DECLARE v_actor uuid; enabled_now boolean;
BEGIN
 v_actor:=public.production_support_actor(p_token);
 IF p_enabled IS NOT NULL THEN
  IF p_enabled AND NOT EXISTS (SELECT 1 FROM public.identity_links WHERE (environment,brand_id,user_id,provider)=
    ('production','fwd',v_actor,'telegram') AND subject ~ '^[1-9][0-9]{0,17}$')
  THEN RAISE EXCEPTION 'policy_unavailable' USING ERRCODE='P0001'; END IF;
  INSERT INTO public.production_telegram_preferences(environment,brand_id,user_id,enabled) VALUES ('production','fwd',v_actor,p_enabled)
  ON CONFLICT(environment,brand_id,user_id) DO UPDATE SET enabled=excluded.enabled,updated_at=clock_timestamp();
  IF NOT p_enabled THEN
   UPDATE public.production_telegram_deliveries d SET status='cancelled',lease=NULL,lease_until=NULL
   FROM public.production_notifications n WHERE (d.environment,d.brand_id,d.id)=(n.environment,n.brand_id,n.id)
   AND (n.environment,n.brand_id,n.recipient)=('production','fwd',v_actor) AND d.status IN ('pending','leased');
  END IF;
 END IF;
 SELECT enabled INTO enabled_now FROM public.production_telegram_preferences WHERE (environment,brand_id,user_id)=('production','fwd',v_actor);
 RETURN jsonb_build_object('enabled',coalesce(enabled_now,false),'available',EXISTS(SELECT 1 FROM public.identity_links
  WHERE (environment,brand_id,user_id,provider)=('production','fwd',v_actor,'telegram') AND subject ~ '^[1-9][0-9]{0,17}$'));
END;
$$;
CREATE FUNCTION public.lease_production_telegram_delivery() RETURNS jsonb
LANGUAGE plpgsql SECURITY DEFINER SET search_path=pg_catalog,public,pg_temp AS $$
DECLARE d public.production_telegram_deliveries%ROWTYPE; chat text; lease_id uuid:=gen_random_uuid(); at_time timestamptz:=clock_timestamp();
BEGIN
 SELECT * INTO d FROM public.production_telegram_deliveries WHERE environment='production' AND brand_id='fwd'
 AND ((status='pending' AND due_at<=at_time) OR (status='leased' AND lease_until<=at_time))
 ORDER BY due_at,id LIMIT 1 FOR UPDATE SKIP LOCKED;
 IF NOT FOUND THEN RETURN NULL; END IF;
 SELECT l.subject INTO chat FROM public.production_notifications n
 JOIN public.production_telegram_preferences p ON (p.environment,p.brand_id,p.user_id)=(n.environment,n.brand_id,n.recipient) AND p.enabled
 JOIN public.identity_links l ON (l.environment,l.brand_id,l.user_id)=(n.environment,n.brand_id,n.recipient)
 AND l.provider='telegram' AND l.subject ~ '^[1-9][0-9]{0,17}$'
 WHERE (n.environment,n.brand_id,n.id)=(d.environment,d.brand_id,d.id) ORDER BY l.subject LIMIT 1;
 IF chat IS NULL OR d.attempts>=12 THEN
  UPDATE public.production_telegram_deliveries SET status=CASE WHEN chat IS NULL THEN 'cancelled' ELSE 'dead' END,lease=NULL,lease_until=NULL
  WHERE (environment,brand_id,id)=(d.environment,d.brand_id,d.id);
  RETURN jsonb_build_object('skipped',true);
 END IF;
 UPDATE public.production_telegram_deliveries SET status='leased',attempts=attempts+1,lease=lease_id,lease_until=at_time+interval '60 seconds'
 WHERE (environment,brand_id,id)=(d.environment,d.brand_id,d.id);
 RETURN jsonb_build_object('lease',lease_id,'chatId',chat);
END;
$$;
CREATE FUNCTION public.finish_production_telegram_delivery(p_lease uuid,p_sent boolean,p_permanent boolean,p_delay integer) RETURNS boolean
LANGUAGE plpgsql SECURITY DEFINER SET search_path=pg_catalog,public,pg_temp AS $$
DECLARE d public.production_telegram_deliveries%ROWTYPE;
BEGIN
 IF p_lease IS NULL OR p_sent IS NULL OR p_permanent IS NULL OR p_delay IS NULL OR p_delay NOT BETWEEN 1 AND 3600 THEN RETURN false; END IF;
 SELECT * INTO d FROM public.production_telegram_deliveries WHERE environment='production' AND brand_id='fwd'
 AND status='leased' AND lease=p_lease AND lease_until>clock_timestamp() FOR UPDATE;
 IF NOT FOUND THEN RETURN false; END IF;
 UPDATE public.production_telegram_deliveries SET status=CASE WHEN p_sent THEN 'delivered' WHEN p_permanent OR d.attempts>=12 THEN 'dead' ELSE 'pending' END,
 due_at=clock_timestamp()+make_interval(secs=>greatest(p_delay,least(3600,15*power(2,least(d.attempts,7))::integer))),
 lease=NULL,lease_until=NULL WHERE (environment,brand_id,id)=(d.environment,d.brand_id,d.id);
 RETURN true;
END;
$$;
REVOKE ALL ON FUNCTION public.enqueue_telegram_notification(),public.production_telegram_preference(text,boolean),
 public.lease_production_telegram_delivery(),public.finish_production_telegram_delivery(uuid,boolean,boolean,integer) FROM PUBLIC;
GRANT CREATE ON SCHEMA public TO fwd_voucher_executor;
ALTER FUNCTION public.enqueue_telegram_notification() OWNER TO fwd_voucher_executor;
ALTER FUNCTION public.production_telegram_preference(text,boolean) OWNER TO fwd_voucher_executor;
ALTER FUNCTION public.lease_production_telegram_delivery() OWNER TO fwd_voucher_executor;
ALTER FUNCTION public.finish_production_telegram_delivery(uuid,boolean,boolean,integer) OWNER TO fwd_voucher_executor;
REVOKE CREATE ON SCHEMA public FROM fwd_voucher_executor;
GRANT EXECUTE ON FUNCTION public.production_telegram_preference(text,boolean) TO fwd_runtime;
GRANT EXECUTE ON FUNCTION public.lease_production_telegram_delivery(),
 public.finish_production_telegram_delivery(uuid,boolean,boolean,integer) TO fwd_telegram_delivery_worker;
COMMIT;
