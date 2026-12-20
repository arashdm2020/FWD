-- In-app notifications contain identifiers and event categories only.
BEGIN;
CREATE TABLE public.production_notifications (
 environment text NOT NULL CHECK(environment='production'),brand_id text NOT NULL CHECK(brand_id='fwd'),
 id uuid NOT NULL DEFAULT gen_random_uuid(),recipient uuid NOT NULL,kind text NOT NULL CHECK(kind IN ('voucher','support')),
 source text NOT NULL,resource_id uuid NOT NULL,created_at timestamptz NOT NULL DEFAULT clock_timestamp(),
 PRIMARY KEY(environment,brand_id,id), UNIQUE(environment,brand_id,recipient,kind,source),
 FOREIGN KEY(environment,brand_id,recipient) REFERENCES public.users
);
CREATE INDEX ON public.production_notifications(environment,brand_id,recipient,created_at DESC,id);
CREATE TABLE public.production_notification_reads (
 environment text NOT NULL,brand_id text NOT NULL,id uuid NOT NULL,read_at timestamptz NOT NULL DEFAULT clock_timestamp(),
 PRIMARY KEY(environment,brand_id,id),FOREIGN KEY(environment,brand_id,id) REFERENCES public.production_notifications
);
CREATE TRIGGER notification_immutable BEFORE UPDATE OR DELETE ON public.production_notifications
 FOR EACH ROW EXECUTE FUNCTION public.immutable_financial_record();
CREATE TRIGGER notification_read_immutable BEFORE UPDATE OR DELETE ON public.production_notification_reads
 FOR EACH ROW EXECUTE FUNCTION public.immutable_financial_record();
REVOKE ALL ON public.production_notifications,public.production_notification_reads FROM PUBLIC,fwd_runtime;
GRANT SELECT,INSERT ON public.production_notifications,public.production_notification_reads TO fwd_voucher_executor;
CREATE FUNCTION public.enqueue_production_notification() RETURNS trigger
LANGUAGE plpgsql SECURITY DEFINER SET search_path=pg_catalog,public,pg_temp AS $$
DECLARE recipient_id uuid;
BEGIN
 IF NEW.environment<>'production' OR NEW.brand_id<>'fwd' THEN RETURN NEW; END IF;
 IF TG_TABLE_NAME='production_support_events' THEN
  IF NEW.action NOT IN ('staff_reply','close') THEN RETURN NEW; END IF;
  SELECT owner_id INTO recipient_id FROM public.production_support_tickets
   WHERE (environment,brand_id,id)=(NEW.environment,NEW.brand_id,NEW.ticket_id);
  INSERT INTO public.production_notifications(environment,brand_id,recipient,kind,source,resource_id)
   VALUES (NEW.environment,NEW.brand_id,recipient_id,'support',NEW.id::text,NEW.ticket_id) ON CONFLICT DO NOTHING;
 ELSE
  IF NEW.counterparty_id IS NULL OR NEW.counterparty_id=NEW.actor_id THEN RETURN NEW; END IF;
  INSERT INTO public.production_notifications(environment,brand_id,recipient,kind,source,resource_id)
   VALUES (NEW.environment,NEW.brand_id,NEW.counterparty_id,'voucher',NEW.reference,NEW.voucher_id) ON CONFLICT DO NOTHING;
 END IF;
 RETURN NEW;
END;
$$;
REVOKE ALL ON FUNCTION public.enqueue_production_notification() FROM PUBLIC;
CREATE TRIGGER support_notification AFTER INSERT ON public.production_support_events
 FOR EACH ROW EXECUTE FUNCTION public.enqueue_production_notification();
CREATE TRIGGER voucher_notification AFTER INSERT ON public.voucher_events
 FOR EACH ROW EXECUTE FUNCTION public.enqueue_production_notification();
CREATE FUNCTION public.read_production_notifications(p_token text) RETURNS jsonb
LANGUAGE plpgsql SECURITY DEFINER SET search_path=pg_catalog,public,pg_temp AS $$
DECLARE actor uuid; result jsonb;
BEGIN
 actor:=public.production_support_actor(p_token);
 SELECT coalesce(jsonb_agg(jsonb_build_object('id',n.id,'kind',n.kind,'resource',n.resource_id,
  'createdAt',n.created_at,'read',r.id IS NOT NULL) ORDER BY n.created_at DESC,n.id),'[]'::jsonb)
 INTO result FROM (
  SELECT * FROM public.production_notifications WHERE (environment,brand_id,recipient)=('production','fwd',actor)
  ORDER BY created_at DESC,id LIMIT 100
 ) n LEFT JOIN public.production_notification_reads r ON (r.environment,r.brand_id,r.id)=(n.environment,n.brand_id,n.id);
 RETURN result;
END;
$$;
CREATE FUNCTION public.mark_production_notification_read(p_token text,p_id uuid) RETURNS void
LANGUAGE plpgsql SECURITY DEFINER SET search_path=pg_catalog,public,pg_temp AS $$
DECLARE actor uuid;
BEGIN
 actor:=public.production_support_actor(p_token);
 IF NOT EXISTS (SELECT 1 FROM public.production_notifications WHERE (environment,brand_id,id,recipient)=('production','fwd',p_id,actor))
 THEN RAISE EXCEPTION 'not_found' USING ERRCODE='P0001'; END IF;
 INSERT INTO public.production_notification_reads(environment,brand_id,id) VALUES ('production','fwd',p_id) ON CONFLICT DO NOTHING;
END;
$$;
REVOKE ALL ON FUNCTION public.read_production_notifications(text),public.mark_production_notification_read(text,uuid) FROM PUBLIC;
GRANT CREATE ON SCHEMA public TO fwd_voucher_executor;
ALTER FUNCTION public.enqueue_production_notification() OWNER TO fwd_voucher_executor;
ALTER FUNCTION public.read_production_notifications(text) OWNER TO fwd_voucher_executor;
ALTER FUNCTION public.mark_production_notification_read(text,uuid) OWNER TO fwd_voucher_executor;
REVOKE CREATE ON SCHEMA public FROM fwd_voucher_executor;
GRANT EXECUTE ON FUNCTION public.read_production_notifications(text),public.mark_production_notification_read(text,uuid) TO fwd_runtime;
COMMIT;
