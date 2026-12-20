-- Publish merchant fee and abuse limits only after independent review.
BEGIN;
CREATE TABLE public.production_merchant_policy_proposals (
 environment text NOT NULL CHECK(environment='production'), brand_id text NOT NULL, id uuid NOT NULL,
 proposer uuid NOT NULL, daily_orders integer NOT NULL CHECK(daily_orders>0),
 daily_small_change integer NOT NULL CHECK(daily_small_change>0), reason text NOT NULL,
 created_at timestamptz NOT NULL DEFAULT clock_timestamp(), PRIMARY KEY(environment,brand_id,id),
 FOREIGN KEY(environment,brand_id,proposer) REFERENCES public.users
);
CREATE TABLE public.production_merchant_policy_decisions (
 environment text NOT NULL, brand_id text NOT NULL, proposal uuid NOT NULL, reviewer uuid NOT NULL,
 approved boolean NOT NULL, version integer, decided_at timestamptz NOT NULL DEFAULT clock_timestamp(),
 PRIMARY KEY(environment,brand_id,proposal),
 FOREIGN KEY(environment,brand_id,proposal) REFERENCES public.production_merchant_policy_proposals,
 FOREIGN KEY(environment,brand_id,reviewer) REFERENCES public.users
);
CREATE TRIGGER merchant_policy_proposal_immutable BEFORE UPDATE OR DELETE ON public.production_merchant_policy_proposals
 FOR EACH ROW EXECUTE FUNCTION public.immutable_financial_record();
CREATE TRIGGER merchant_policy_decision_immutable BEFORE UPDATE OR DELETE ON public.production_merchant_policy_decisions
 FOR EACH ROW EXECUTE FUNCTION public.immutable_financial_record();
GRANT SELECT,INSERT ON public.production_merchant_policy_proposals,public.production_merchant_policy_decisions,
 public.merchant_policy TO fwd_voucher_executor;

CREATE FUNCTION public.propose_production_merchant_policy(p_token text,p_id uuid,p_orders integer,p_small integer,p_reason text)
RETURNS uuid LANGUAGE plpgsql SECURITY DEFINER SET search_path=pg_catalog,public,pg_temp AS $$
DECLARE actor uuid; p public.production_merchant_policy_proposals%ROWTYPE;
BEGIN
 actor:=public.production_admin_actor(p_token,ARRAY['finance']);
 IF p_id IS NULL OR p_orders IS NULL OR p_orders NOT BETWEEN 1 AND 100000 OR p_small IS NULL
 OR p_small NOT BETWEEN 1 AND p_orders OR p_reason IS NULL OR length(btrim(p_reason)) NOT BETWEEN 1 AND 300
 THEN RAISE EXCEPTION 'invalid_merchant_policy' USING ERRCODE='22023'; END IF;
 PERFORM pg_advisory_xact_lock(hashtextextended('fwd:merchant:policy:'||p_id::text,0));
 SELECT * INTO p FROM public.production_merchant_policy_proposals WHERE (environment,brand_id,id)=('production','fwd',p_id);
 IF FOUND THEN
  IF (p.proposer,p.daily_orders,p.daily_small_change,p.reason) IS DISTINCT FROM (actor,p_orders,p_small,btrim(p_reason))
  THEN RAISE EXCEPTION 'idempotency_conflict' USING ERRCODE='P0001'; END IF;
  RETURN p_id;
 END IF;
 INSERT INTO public.production_merchant_policy_proposals(environment,brand_id,id,proposer,daily_orders,daily_small_change,reason)
 VALUES ('production','fwd',p_id,actor,p_orders,p_small,btrim(p_reason));
 RETURN p_id;
END;
$$;
CREATE FUNCTION public.decide_production_merchant_policy(p_token text,p_id uuid,p_approved boolean)
RETURNS integer LANGUAGE plpgsql SECURITY DEFINER SET search_path=pg_catalog,public,pg_temp AS $$
DECLARE actor uuid; p public.production_merchant_policy_proposals%ROWTYPE; d public.production_merchant_policy_decisions%ROWTYPE; v integer;
BEGIN
 actor:=public.production_admin_actor(p_token,ARRAY['finance']);
 IF p_id IS NULL OR p_approved IS NULL THEN RAISE EXCEPTION 'invalid_merchant_policy' USING ERRCODE='22023'; END IF;
 PERFORM pg_advisory_xact_lock(hashtextextended('fwd:merchant:policy:'||p_id::text,0));
 SELECT * INTO p FROM public.production_merchant_policy_proposals WHERE (environment,brand_id,id)=('production','fwd',p_id);
 IF NOT FOUND OR actor=p.proposer THEN RAISE EXCEPTION 'admin_forbidden' USING ERRCODE='P0001'; END IF;
 SELECT * INTO d FROM public.production_merchant_policy_decisions WHERE (environment,brand_id,proposal)=('production','fwd',p_id);
 IF FOUND THEN
  IF (d.reviewer,d.approved) IS DISTINCT FROM (actor,p_approved) THEN RAISE EXCEPTION 'idempotency_conflict' USING ERRCODE='P0001'; END IF;
  RETURN d.version;
 END IF;
 IF clock_timestamp()>=p.created_at+interval '24 hours' THEN RAISE EXCEPTION 'stale_preview' USING ERRCODE='P0001'; END IF;
 IF p_approved THEN
  PERFORM pg_advisory_xact_lock(743996530);
  SELECT coalesce(max(version),0)+1 INTO v FROM public.merchant_policy WHERE environment='production' AND brand_id='fwd';
  INSERT INTO public.merchant_policy VALUES ('production','fwd',v,150,370,p.daily_orders,p.daily_small_change);
 END IF;
 INSERT INTO public.production_merchant_policy_decisions(environment,brand_id,proposal,reviewer,approved,version)
 VALUES ('production','fwd',p_id,actor,p_approved,v);
 RETURN v;
END;
$$;
CREATE FUNCTION public.read_production_merchant_policy(p_token text) RETURNS jsonb
LANGUAGE plpgsql SECURITY DEFINER SET search_path=pg_catalog,public,pg_temp AS $$
DECLARE actor uuid;
BEGIN
 actor:=public.production_admin_actor(p_token,ARRAY['finance','auditor']);
 RETURN jsonb_build_object('canManage',EXISTS(SELECT 1 FROM public.production_admin_roles WHERE (environment,brand_id,user_id,role)=('production','fwd',actor,'finance') AND enabled),'versions',(SELECT coalesce(jsonb_agg(to_jsonb(p) ORDER BY version DESC),'[]'::jsonb)
 FROM public.merchant_policy p WHERE environment='production' AND brand_id='fwd'),
 'proposals',(SELECT coalesce(jsonb_agg(to_jsonb(x) ORDER BY x.created_at DESC,x.id),'[]'::jsonb) FROM
 (SELECT p.id,p.proposer,p.daily_orders,p.daily_small_change,p.reason,p.created_at,d.reviewer,d.approved,d.version
 FROM public.production_merchant_policy_proposals p LEFT JOIN public.production_merchant_policy_decisions d
 ON (d.environment,d.brand_id,d.proposal)=(p.environment,p.brand_id,p.id)
 WHERE p.environment='production' AND p.brand_id='fwd' ORDER BY p.created_at DESC,p.id LIMIT 100) x));
END;
$$;
REVOKE ALL ON FUNCTION public.propose_production_merchant_policy(text,uuid,integer,integer,text),
 public.decide_production_merchant_policy(text,uuid,boolean),public.read_production_merchant_policy(text) FROM PUBLIC;
GRANT CREATE ON SCHEMA public TO fwd_voucher_executor;
ALTER FUNCTION public.propose_production_merchant_policy(text,uuid,integer,integer,text) OWNER TO fwd_voucher_executor;
ALTER FUNCTION public.decide_production_merchant_policy(text,uuid,boolean) OWNER TO fwd_voucher_executor;
ALTER FUNCTION public.read_production_merchant_policy(text) OWNER TO fwd_voucher_executor;
REVOKE CREATE ON SCHEMA public FROM fwd_voucher_executor;
GRANT EXECUTE ON FUNCTION public.propose_production_merchant_policy(text,uuid,integer,integer,text),
 public.decide_production_merchant_policy(text,uuid,boolean),public.read_production_merchant_policy(text) TO fwd_runtime;
COMMIT;
