-- Two-person administration affects only admin-sourced VIP grants.
BEGIN;
CREATE TABLE public.production_vip_actions (
 environment text NOT NULL CHECK(environment='production'),brand_id text NOT NULL CHECK(brand_id='fwd'),
 id uuid NOT NULL,target uuid NOT NULL,proposer uuid NOT NULL,
 action text NOT NULL CHECK(action IN ('grant','revoke')),months integer,grant_key uuid,
 reason text NOT NULL CHECK(length(btrim(reason)) BETWEEN 1 AND 300),
 created_at timestamptz NOT NULL DEFAULT clock_timestamp(),
 PRIMARY KEY(environment,brand_id,id),
 FOREIGN KEY(environment,brand_id,target) REFERENCES public.wallets,
 FOREIGN KEY(environment,brand_id,proposer) REFERENCES public.users,
 CHECK(target<>proposer),
 CHECK((action='grant' AND months IN (3,6,12) AND grant_key IS NULL)
    OR (action='revoke' AND months IS NULL AND grant_key IS NOT NULL))
);
CREATE TABLE public.production_vip_decisions (
 environment text NOT NULL,brand_id text NOT NULL,action_id uuid NOT NULL,reviewer uuid NOT NULL,
 approved boolean NOT NULL,decided_at timestamptz NOT NULL DEFAULT clock_timestamp(),
 PRIMARY KEY(environment,brand_id,action_id),
 FOREIGN KEY(environment,brand_id,action_id) REFERENCES public.production_vip_actions,
 FOREIGN KEY(environment,brand_id,reviewer) REFERENCES public.users
);
CREATE TRIGGER vip_action_immutable BEFORE UPDATE OR DELETE ON public.production_vip_actions
 FOR EACH ROW EXECUTE FUNCTION public.immutable_financial_record();
CREATE TRIGGER vip_decision_immutable BEFORE UPDATE OR DELETE ON public.production_vip_decisions
 FOR EACH ROW EXECUTE FUNCTION public.immutable_financial_record();
REVOKE ALL ON public.production_vip_actions,public.production_vip_decisions FROM PUBLIC,fwd_runtime;
GRANT SELECT,INSERT ON public.production_vip_actions,public.production_vip_decisions,public.vip_grants TO fwd_voucher_executor;
GRANT SELECT ON public.vip_plans TO fwd_voucher_executor;
GRANT UPDATE(revoked_at) ON public.vip_grants TO fwd_voucher_executor;

CREATE FUNCTION public.propose_production_vip(p_token text,p_id uuid,p_target uuid,p_action text,p_months integer,p_grant uuid,p_reason text)
RETURNS uuid LANGUAGE plpgsql SECURITY DEFINER SET search_path=pg_catalog,public,pg_temp AS $$
DECLARE actor uuid; old public.production_vip_actions%ROWTYPE;
BEGIN
 actor:=public.production_admin_actor(p_token,ARRAY['finance']);
 IF p_id IS NULL OR p_target IS NULL OR p_action IS NULL OR p_reason IS NULL OR length(btrim(p_reason)) NOT BETWEEN 1 AND 300
 OR NOT coalesce((p_action='grant' AND p_months IN (3,6,12) AND p_grant IS NULL)
    OR (p_action='revoke' AND p_months IS NULL AND p_grant IS NOT NULL),false)
 THEN RAISE EXCEPTION 'invalid_vip_action' USING ERRCODE='22023'; END IF;
 IF actor=p_target THEN RAISE EXCEPTION 'admin_forbidden' USING ERRCODE='P0001'; END IF;
 PERFORM pg_advisory_xact_lock(hashtextextended('fwd:vip:action:'||p_id::text,0));
 SELECT * INTO old FROM public.production_vip_actions WHERE (environment,brand_id,id)=('production','fwd',p_id);
 IF FOUND THEN
  IF (old.proposer,old.target,old.action,old.months,old.grant_key,old.reason)
    IS DISTINCT FROM (actor,p_target,p_action,p_months,p_grant,btrim(p_reason))
  THEN RAISE EXCEPTION 'idempotency_conflict' USING ERRCODE='P0001'; END IF;
  RETURN p_id;
 END IF;
 IF NOT EXISTS (SELECT 1 FROM public.wallets WHERE (environment,brand_id,user_id)=('production','fwd',p_target))
 THEN RAISE EXCEPTION 'not_found' USING ERRCODE='P0001'; END IF;
 INSERT INTO public.production_vip_actions(environment,brand_id,id,target,proposer,action,months,grant_key,reason)
 VALUES ('production','fwd',p_id,p_target,actor,p_action,p_months,p_grant,btrim(p_reason));
 RETURN p_id;
END;
$$;
CREATE FUNCTION public.decide_production_vip(p_token text,p_id uuid,p_approved boolean)
RETURNS boolean LANGUAGE plpgsql SECURITY DEFINER SET search_path=pg_catalog,public,pg_temp AS $$
DECLARE actor uuid; a public.production_vip_actions%ROWTYPE; d public.production_vip_decisions%ROWTYPE; at_time timestamptz;
BEGIN
 actor:=public.production_admin_actor(p_token,ARRAY['finance']);
 IF p_id IS NULL OR p_approved IS NULL THEN RAISE EXCEPTION 'invalid_vip_action' USING ERRCODE='22023'; END IF;
 PERFORM pg_advisory_xact_lock(hashtextextended('fwd:vip:action:'||p_id::text,0));
 SELECT * INTO a FROM public.production_vip_actions WHERE (environment,brand_id,id)=('production','fwd',p_id);
 IF NOT FOUND OR actor IN (a.proposer,a.target) THEN RAISE EXCEPTION 'admin_forbidden' USING ERRCODE='P0001'; END IF;
 PERFORM id FROM public.users WHERE environment='production' AND brand_id='fwd' AND id IN (actor,a.proposer,a.target) ORDER BY id FOR UPDATE;
 PERFORM public.production_admin_actor(p_token,ARRAY['finance']);
 SELECT * INTO d FROM public.production_vip_decisions WHERE (environment,brand_id,action_id)=('production','fwd',p_id);
 IF FOUND THEN
  IF (d.reviewer,d.approved) IS DISTINCT FROM (actor,p_approved) THEN RAISE EXCEPTION 'idempotency_conflict' USING ERRCODE='P0001'; END IF;
  RETURN d.approved;
 END IF;
 at_time:=clock_timestamp();
 IF at_time>=a.created_at+interval '24 hours' THEN RAISE EXCEPTION 'stale_preview' USING ERRCODE='P0001'; END IF;
 IF p_approved AND a.action='grant' THEN
  IF NOT EXISTS (SELECT 1 FROM public.vip_plans WHERE (environment,brand_id,months)=('production','fwd',a.months) AND enabled)
   OR EXISTS (SELECT 1 FROM public.vip_grants WHERE (environment,brand_id,subject_id,source)=('production','fwd',a.target,'admin')
    AND starts_at<=at_time AND ends_at>at_time AND revoked_at IS NULL)
  THEN RAISE EXCEPTION 'policy_unavailable' USING ERRCODE='P0001'; END IF;
  INSERT INTO public.vip_grants(environment,brand_id,subject_id,source,source_key,starts_at,ends_at,approved_by,reason)
  VALUES ('production','fwd',a.target,'admin',a.id::text,at_time,at_time+make_interval(months=>a.months),actor,a.reason);
 ELSIF p_approved AND a.action='revoke' THEN
  UPDATE public.vip_grants SET revoked_at=at_time WHERE (environment,brand_id,subject_id,source,source_key)=
   ('production','fwd',a.target,'admin',a.grant_key::text) AND revoked_at IS NULL AND ends_at>at_time;
  IF NOT FOUND THEN RAISE EXCEPTION 'not_found' USING ERRCODE='P0001'; END IF;
 END IF;
 INSERT INTO public.production_vip_decisions VALUES ('production','fwd',p_id,actor,p_approved,at_time);
 RETURN p_approved;
END;
$$;
CREATE FUNCTION public.read_production_vip_actions(p_token text) RETURNS jsonb
LANGUAGE plpgsql SECURITY DEFINER SET search_path=pg_catalog,public,pg_temp AS $$
DECLARE actor uuid;
BEGIN
 actor:=public.production_admin_actor(p_token,ARRAY['finance','auditor']);
 RETURN jsonb_build_object('canManage',EXISTS(SELECT 1 FROM public.production_admin_roles
  WHERE (environment,brand_id,user_id,role)=('production','fwd',actor,'finance') AND enabled),
  'actions',(SELECT coalesce(jsonb_agg(to_jsonb(x) ORDER BY x.created_at DESC,x.id),'[]'::jsonb) FROM (
  SELECT a.id,a.target,a.proposer,a.action,a.months,a.grant_key,a.reason,a.created_at,d.reviewer,d.approved
  FROM public.production_vip_actions a LEFT JOIN public.production_vip_decisions d
   ON (d.environment,d.brand_id,d.action_id)=(a.environment,a.brand_id,a.id)
  WHERE a.environment='production' AND a.brand_id='fwd' ORDER BY a.created_at DESC,a.id LIMIT 100
 ) x));
END;
$$;
REVOKE ALL ON FUNCTION public.propose_production_vip(text,uuid,uuid,text,integer,uuid,text),
 public.decide_production_vip(text,uuid,boolean),public.read_production_vip_actions(text) FROM PUBLIC;
GRANT CREATE ON SCHEMA public TO fwd_voucher_executor;
ALTER FUNCTION public.propose_production_vip(text,uuid,uuid,text,integer,uuid,text) OWNER TO fwd_voucher_executor;
ALTER FUNCTION public.decide_production_vip(text,uuid,boolean) OWNER TO fwd_voucher_executor;
ALTER FUNCTION public.read_production_vip_actions(text) OWNER TO fwd_voucher_executor;
REVOKE CREATE ON SCHEMA public FROM fwd_voucher_executor;
GRANT EXECUTE ON FUNCTION public.propose_production_vip(text,uuid,uuid,text,integer,uuid,text),
 public.decide_production_vip(text,uuid,boolean),public.read_production_vip_actions(text) TO fwd_runtime;
COMMIT;
