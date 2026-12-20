-- Session-scoped support conversations. Messages are immutable and never
-- interpreted as markup. Support roles cannot change financial records.
BEGIN;
CREATE TABLE public.production_support_tickets (
 environment text NOT NULL CHECK(environment='production'), brand_id text NOT NULL CHECK(brand_id='fwd'),
 id uuid NOT NULL, owner_id uuid NOT NULL, status text NOT NULL CHECK(status IN ('open','closed')),
 created_at timestamptz NOT NULL DEFAULT clock_timestamp(),
 PRIMARY KEY(environment,brand_id,id),
 FOREIGN KEY(environment,brand_id,owner_id) REFERENCES public.users
);
CREATE TABLE public.production_support_events (
 environment text NOT NULL CHECK(environment='production'), brand_id text NOT NULL CHECK(brand_id='fwd'),
 id uuid NOT NULL, ticket_id uuid NOT NULL, actor_id uuid NOT NULL,
 action text NOT NULL CHECK(action IN ('create','reply','staff_reply','close')),
 body text NOT NULL CHECK(length(body)<=2000),
 occurred_at timestamptz NOT NULL DEFAULT clock_timestamp(),
 PRIMARY KEY(environment,brand_id,id),
 FOREIGN KEY(environment,brand_id,ticket_id) REFERENCES public.production_support_tickets,
 FOREIGN KEY(environment,brand_id,actor_id) REFERENCES public.users
);
CREATE INDEX ON public.production_support_events(environment,brand_id,ticket_id,occurred_at,id);
CREATE INDEX ON public.production_support_events(environment,brand_id,actor_id,occurred_at);
CREATE TRIGGER support_events_immutable BEFORE UPDATE OR DELETE ON public.production_support_events
 FOR EACH ROW EXECUTE FUNCTION public.immutable_financial_record();
REVOKE ALL ON public.production_support_tickets,public.production_support_events FROM PUBLIC,fwd_runtime;
GRANT SELECT,INSERT,UPDATE(status) ON public.production_support_tickets TO fwd_voucher_executor;
GRANT SELECT,INSERT ON public.production_support_events TO fwd_voucher_executor;

CREATE FUNCTION public.production_support_actor(p_token text) RETURNS uuid
LANGUAGE plpgsql SET search_path=pg_catalog,public,pg_temp AS $$
DECLARE actor uuid;
BEGIN
 IF p_token IS NULL OR p_token !~ '^[A-Za-z0-9_-]{43}$' THEN RAISE EXCEPTION 'unauthenticated' USING ERRCODE='28000'; END IF;
 SELECT user_id INTO actor FROM public.sessions WHERE environment='production' AND brand_id='fwd'
  AND digest=sha256(convert_to(p_token,'UTF8')) AND expires_at>clock_timestamp();
 IF NOT FOUND THEN RAISE EXCEPTION 'unauthenticated' USING ERRCODE='28000'; END IF;
 RETURN actor;
END;
$$;
REVOKE ALL ON FUNCTION public.production_support_actor(text) FROM PUBLIC;
CREATE FUNCTION public.write_production_support(p_token text,p_id uuid,p_ticket uuid,p_action text,p_body text)
RETURNS jsonb LANGUAGE plpgsql SECURITY DEFINER SET search_path=pg_catalog,public,pg_temp AS $$
DECLARE actor uuid; ticket public.production_support_tickets%ROWTYPE; old public.production_support_events%ROWTYPE;
 staff boolean;
BEGIN
 actor:=public.production_support_actor(p_token);
 IF p_id IS NULL OR p_action IS NULL OR p_action NOT IN ('create','reply','staff_reply','close')
  OR p_body IS NULL OR (p_action='close' AND p_body<>'')
  OR (p_action<>'close' AND length(btrim(p_body)) NOT BETWEEN 1 AND 2000)
  OR (p_action='create' AND p_ticket IS DISTINCT FROM p_id)
  OR p_ticket IS NULL THEN RAISE EXCEPTION 'invalid_support' USING ERRCODE='22023'; END IF;
 -- Serialize retries and per-actor limits, then lock the ticket.
 PERFORM pg_advisory_xact_lock(hashtextextended('fwd:support:actor:'||actor::text,0));
 IF public.production_support_actor(p_token)<>actor THEN RAISE EXCEPTION 'unauthenticated' USING ERRCODE='28000'; END IF;
 staff:=p_action IN ('staff_reply','close');
 IF staff AND NOT EXISTS (SELECT 1 FROM public.production_admin_roles
  WHERE (environment,brand_id,user_id)=('production','fwd',actor) AND role='support' AND enabled)
 THEN RAISE EXCEPTION 'admin_forbidden' USING ERRCODE='P0001'; END IF;
 SELECT * INTO old FROM public.production_support_events WHERE (environment,brand_id,id)=('production','fwd',p_id);
 IF FOUND THEN
  IF (old.actor_id,old.ticket_id,old.action,old.body) IS DISTINCT FROM (actor,p_ticket,p_action,p_body)
  THEN RAISE EXCEPTION 'idempotency_conflict' USING ERRCODE='P0001'; END IF;
  RETURN jsonb_build_object('ticket',p_ticket,'event',p_id);
 END IF;
 IF (SELECT count(*) FROM public.production_support_events WHERE (environment,brand_id,actor_id)=('production','fwd',actor)
  AND occurred_at>clock_timestamp()-interval '1 hour')>=30
 THEN RAISE EXCEPTION 'support_limit' USING ERRCODE='P0001'; END IF;
 IF p_action='create' THEN
  IF (SELECT count(*) FROM public.production_support_tickets WHERE (environment,brand_id,owner_id)=('production','fwd',actor) AND status='open')>=5
  THEN RAISE EXCEPTION 'support_limit' USING ERRCODE='P0001'; END IF;
  INSERT INTO public.production_support_tickets(environment,brand_id,id,owner_id,status)
   VALUES ('production','fwd',p_ticket,actor,'open');
 ELSE
  SELECT * INTO ticket FROM public.production_support_tickets WHERE (environment,brand_id,id)=('production','fwd',p_ticket) FOR UPDATE;
  IF NOT FOUND OR (NOT staff AND ticket.owner_id<>actor) THEN RAISE EXCEPTION 'not_found' USING ERRCODE='P0001'; END IF;
  IF ticket.status<>'open' THEN RAISE EXCEPTION 'idempotency_conflict' USING ERRCODE='P0001'; END IF;
  IF p_action='close' THEN UPDATE public.production_support_tickets SET status='closed'
   WHERE (environment,brand_id,id)=('production','fwd',p_ticket); END IF;
 END IF;
 INSERT INTO public.production_support_events(environment,brand_id,id,ticket_id,actor_id,action,body)
 VALUES ('production','fwd',p_id,p_ticket,actor,p_action,p_body);
 RETURN jsonb_build_object('ticket',p_ticket,'event',p_id);
END;
$$;
CREATE FUNCTION public.read_production_support(p_token text,p_staff boolean,p_ticket uuid)
RETURNS jsonb LANGUAGE plpgsql SECURITY DEFINER SET search_path=pg_catalog,public,pg_temp AS $$
DECLARE actor uuid; result jsonb;
BEGIN
 actor:=public.production_support_actor(p_token);
 IF p_staff IS NULL THEN RAISE EXCEPTION 'invalid_support' USING ERRCODE='22023'; END IF;
 IF p_staff AND NOT EXISTS (SELECT 1 FROM public.production_admin_roles
  WHERE (environment,brand_id,user_id)=('production','fwd',actor) AND role='support' AND enabled)
 THEN RAISE EXCEPTION 'admin_forbidden' USING ERRCODE='P0001'; END IF;
 SELECT coalesce(jsonb_agg(jsonb_build_object('id',t.id,'owner',CASE WHEN p_staff THEN t.owner_id ELSE NULL END,'status',t.status,'createdAt',t.created_at,
  'events',coalesce((SELECT jsonb_agg(jsonb_build_object('action',e.action,'body',e.body,'at',e.occurred_at)
    ORDER BY e.occurred_at,e.id) FROM (
      SELECT * FROM public.production_support_events x
      WHERE (x.environment,x.brand_id,x.ticket_id)=(t.environment,t.brand_id,t.id)
      ORDER BY x.occurred_at DESC,x.id DESC LIMIT 100
    ) e),'[]'::jsonb))
  ORDER BY t.created_at DESC,t.id),'[]'::jsonb) INTO result
 FROM (SELECT * FROM public.production_support_tickets WHERE (environment,brand_id)=('production','fwd')
  AND (p_staff OR owner_id=actor) AND (p_ticket IS NULL OR id=p_ticket)
  ORDER BY created_at DESC,id LIMIT 50) t;
 RETURN result;
END;
$$;
REVOKE ALL ON FUNCTION public.write_production_support(text,uuid,uuid,text,text),
 public.read_production_support(text,boolean,uuid) FROM PUBLIC;
GRANT CREATE ON SCHEMA public TO fwd_voucher_executor;
ALTER FUNCTION public.production_support_actor(text) OWNER TO fwd_voucher_executor;
ALTER FUNCTION public.write_production_support(text,uuid,uuid,text,text) OWNER TO fwd_voucher_executor;
ALTER FUNCTION public.read_production_support(text,boolean,uuid) OWNER TO fwd_voucher_executor;
REVOKE CREATE ON SCHEMA public FROM fwd_voucher_executor;
GRANT EXECUTE ON FUNCTION public.write_production_support(text,uuid,uuid,text,text),
 public.read_production_support(text,boolean,uuid) TO fwd_runtime;
COMMIT;
