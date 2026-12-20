BEGIN;
ALTER TABLE public.merchant_destinations DROP CONSTRAINT merchant_destinations_consumer_check;
ALTER TABLE public.merchant_destinations ADD CHECK (
 (environment='sandbox' AND consumer='sandbox_local') OR
 (environment='production' AND consumer ~ '^endpoint:[A-Za-z0-9._-]{1,80}$'));
CREATE ROLE fwd_merchant_delivery_worker NOLOGIN NOINHERIT;
GRANT USAGE ON SCHEMA public TO fwd_merchant_delivery_worker;
GRANT SELECT,INSERT ON public.merchant_deliveries,public.merchant_delivery_attempts TO fwd_merchant_executor;
GRANT SELECT ON public.merchant_destinations TO fwd_merchant_executor;
CREATE FUNCTION public.enqueue_production_merchant_delivery() RETURNS trigger
LANGUAGE plpgsql SECURITY DEFINER SET search_path=pg_catalog,public,pg_temp AS $$
BEGIN
 IF NEW.environment='production' THEN
  INSERT INTO public.merchant_deliveries(environment,brand_id,service_id,destination_id,event_id,due_at)
   SELECT environment,brand_id,service_id,id,NEW.id,NEW.occurred_at FROM public.merchant_destinations
   WHERE (environment,brand_id,service_id)=(NEW.environment,NEW.brand_id,NEW.service_id) AND enabled;
 END IF;
 RETURN NULL;
END;
$$;
REVOKE ALL ON FUNCTION public.enqueue_production_merchant_delivery() FROM PUBLIC;
CREATE TRIGGER production_merchant_delivery AFTER INSERT ON public.merchant_events
 FOR EACH ROW EXECUTE FUNCTION public.enqueue_production_merchant_delivery();
GRANT SELECT ON public.merchant_deliveries,public.merchant_delivery_attempts TO fwd_merchant_executor;
GRANT UPDATE (status,attempts,retry_count,due_at,lease,lease_until,safe_error,acknowledged_at)
 ON public.merchant_deliveries TO fwd_merchant_executor;
GRANT UPDATE (finished_at,outcome) ON public.merchant_delivery_attempts TO fwd_merchant_executor;

CREATE FUNCTION public.lease_production_merchant_delivery()
RETURNS jsonb LANGUAGE plpgsql SECURITY DEFINER SET search_path=pg_catalog,public,pg_temp AS $$
DECLARE d public.merchant_deliveries%ROWTYPE; e public.merchant_events%ROWTYPE; dest public.merchant_destinations%ROWTYPE;
 now_at timestamptz:=clock_timestamp(); lease_id uuid:=gen_random_uuid();
BEGIN
 SELECT x.* INTO d FROM public.merchant_deliveries x JOIN public.merchant_destinations m
 ON (x.environment,x.brand_id,x.service_id,x.destination_id)=(m.environment,m.brand_id,m.service_id,m.id)
 WHERE x.environment='production' AND x.brand_id='fwd' AND m.enabled
 AND ((x.status='pending' AND x.due_at<=now_at) OR (x.status='leased' AND x.lease_until<=now_at))
 ORDER BY x.due_at,x.event_id LIMIT 1 FOR UPDATE OF x SKIP LOCKED;
 IF NOT FOUND THEN RETURN NULL; END IF;
 IF d.status='leased' THEN
  UPDATE public.merchant_delivery_attempts SET finished_at=now_at,outcome='lease_expired'
  WHERE (environment,brand_id,service_id,destination_id,event_id,attempt)=(d.environment,d.brand_id,d.service_id,d.destination_id,d.event_id,d.attempts)
   AND finished_at IS NULL;
 END IF;
 IF d.attempts>=12 THEN
  UPDATE public.merchant_deliveries SET status='dead',lease=NULL,lease_until=NULL,safe_error='attempt_limit'
  WHERE (environment,brand_id,service_id,destination_id,event_id)=(d.environment,d.brand_id,d.service_id,d.destination_id,d.event_id);
  RETURN jsonb_build_object('dead',true);
 END IF;
 UPDATE public.merchant_deliveries SET status='leased',attempts=attempts+1,lease=lease_id,lease_until=now_at+interval '60 seconds'
 WHERE (environment,brand_id,service_id,destination_id,event_id)=(d.environment,d.brand_id,d.service_id,d.destination_id,d.event_id);
 INSERT INTO public.merchant_delivery_attempts VALUES
 (d.environment,d.brand_id,d.service_id,d.destination_id,d.event_id,d.attempts+1,now_at,NULL,NULL);
 SELECT * INTO STRICT e FROM public.merchant_events WHERE (environment,brand_id,service_id,id)=(d.environment,d.brand_id,d.service_id,d.event_id);
 SELECT * INTO STRICT dest FROM public.merchant_destinations WHERE (environment,brand_id,service_id,id)=(d.environment,d.brand_id,d.service_id,d.destination_id);
 RETURN jsonb_build_object('lease',lease_id,'destination',dest.consumer,'keyVersion',dest.key_version,
 'event',jsonb_build_object('id',e.id,'serviceId',e.service_id,'aggregateId',e.aggregate_id,'stateVersion',e.state_version,
 'schemaVersion',1,'type',e.event_type,'occurredAt',e.occurred_at,'reference',e.reference,'payload',e.payload));
END;
$$;
CREATE FUNCTION public.finish_production_merchant_delivery(p_lease uuid,p_delivered boolean)
RETURNS boolean LANGUAGE plpgsql SECURITY DEFINER SET search_path=pg_catalog,public,pg_temp AS $$
DECLARE d public.merchant_deliveries%ROWTYPE; now_at timestamptz:=clock_timestamp();
BEGIN
 IF p_lease IS NULL OR p_delivered IS NULL THEN RETURN false; END IF;
 SELECT * INTO d FROM public.merchant_deliveries WHERE environment='production' AND brand_id='fwd'
 AND lease=p_lease AND status='leased' AND lease_until>now_at FOR UPDATE;
 IF NOT FOUND THEN RETURN false; END IF;
 UPDATE public.merchant_delivery_attempts SET finished_at=now_at,outcome=CASE WHEN p_delivered THEN 'delivered' ELSE 'failed' END
 WHERE (environment,brand_id,service_id,destination_id,event_id,attempt)=(d.environment,d.brand_id,d.service_id,d.destination_id,d.event_id,d.attempts);
 UPDATE public.merchant_deliveries SET status=CASE WHEN p_delivered THEN 'delivered' WHEN d.attempts>=12 THEN 'dead' ELSE 'pending' END,
 acknowledged_at=CASE WHEN p_delivered THEN now_at END, safe_error=CASE WHEN NOT p_delivered THEN 'delivery_failed' END,
 due_at=now_at+make_interval(secs=>least(3600,30*power(2,least(d.attempts,7))::integer)),
 lease=NULL,lease_until=NULL,retry_count=retry_count+CASE WHEN p_delivered THEN 0 ELSE 1 END
 WHERE (environment,brand_id,service_id,destination_id,event_id)=(d.environment,d.brand_id,d.service_id,d.destination_id,d.event_id);
 RETURN true;
END;
$$;
REVOKE ALL ON FUNCTION public.lease_production_merchant_delivery(),public.finish_production_merchant_delivery(uuid,boolean) FROM PUBLIC,fwd_runtime;
GRANT CREATE ON SCHEMA public TO fwd_merchant_executor;
ALTER FUNCTION public.enqueue_production_merchant_delivery() OWNER TO fwd_merchant_executor;
ALTER FUNCTION public.lease_production_merchant_delivery() OWNER TO fwd_merchant_executor;
ALTER FUNCTION public.finish_production_merchant_delivery(uuid,boolean) OWNER TO fwd_merchant_executor;
REVOKE CREATE ON SCHEMA public FROM fwd_merchant_executor;
GRANT EXECUTE ON FUNCTION public.lease_production_merchant_delivery(),public.finish_production_merchant_delivery(uuid,boolean) TO fwd_merchant_delivery_worker;
COMMIT;
