BEGIN;
CREATE TABLE public.production_admin_roles (
 environment text NOT NULL CHECK(environment='production'),brand_id text NOT NULL,user_id uuid NOT NULL,
 role text NOT NULL CHECK(role IN ('support','risk','finance','auditor')),enabled boolean NOT NULL DEFAULT true,
 PRIMARY KEY(environment,brand_id,user_id,role),FOREIGN KEY(environment,brand_id,user_id) REFERENCES public.users
);
CREATE TABLE public.production_admin_actions (
 environment text NOT NULL CHECK(environment='production'),brand_id text NOT NULL,id uuid NOT NULL DEFAULT gen_random_uuid(),
 target_id uuid NOT NULL,proposer uuid NOT NULL,blocked boolean NOT NULL,reason text NOT NULL,
 evidence text NOT NULL,created_at timestamptz NOT NULL DEFAULT clock_timestamp(),
 PRIMARY KEY(environment,brand_id,id),FOREIGN KEY(environment,brand_id,target_id) REFERENCES public.wallets,
 FOREIGN KEY(environment,brand_id,proposer) REFERENCES public.users,
 CHECK(proposer<>target_id),CHECK(length(btrim(reason)) BETWEEN 1 AND 300),
 CHECK(evidence ~ '^[A-Za-z0-9._:-]{1,100}$')
);
CREATE TABLE public.production_admin_decisions (
 environment text NOT NULL CHECK(environment='production'),brand_id text NOT NULL,action_id uuid NOT NULL,
 reviewer uuid NOT NULL,approved boolean NOT NULL,decided_at timestamptz NOT NULL DEFAULT clock_timestamp(),
 PRIMARY KEY(environment,brand_id,action_id),FOREIGN KEY(environment,brand_id,action_id) REFERENCES public.production_admin_actions,
 FOREIGN KEY(environment,brand_id,reviewer) REFERENCES public.users
);
CREATE TRIGGER production_admin_action_immutable BEFORE UPDATE OR DELETE ON public.production_admin_actions
 FOR EACH ROW EXECUTE FUNCTION public.immutable_financial_record();
CREATE TRIGGER production_admin_decision_immutable BEFORE UPDATE OR DELETE ON public.production_admin_decisions
 FOR EACH ROW EXECUTE FUNCTION public.immutable_financial_record();
GRANT UPDATE (admin_risk_blocked) ON public.wallets TO fwd_voucher_executor;
GRANT SELECT ON public.production_admin_roles,public.production_admin_actions,public.production_admin_decisions TO fwd_voucher_executor;
GRANT INSERT ON public.production_admin_actions,public.production_admin_decisions TO fwd_voucher_executor;
CREATE FUNCTION public.production_admin_actor(p_token text,p_roles text[]) RETURNS uuid
LANGUAGE plpgsql SET search_path=pg_catalog,public,pg_temp AS $$
DECLARE actor uuid;
BEGIN
 IF p_token IS NULL OR p_token !~ '^[A-Za-z0-9_-]{43}$' THEN RAISE EXCEPTION 'unauthenticated' USING ERRCODE='28000'; END IF;
 SELECT user_id INTO actor FROM public.sessions WHERE environment='production' AND brand_id='fwd'
 AND digest=sha256(convert_to(p_token,'UTF8')) AND expires_at>clock_timestamp();
 IF NOT FOUND THEN RAISE EXCEPTION 'unauthenticated' USING ERRCODE='28000'; END IF;
 IF NOT EXISTS (SELECT 1 FROM public.production_admin_roles WHERE (environment,brand_id,user_id)=('production','fwd',actor)
 AND enabled AND role=ANY(p_roles)) THEN RAISE EXCEPTION 'admin_forbidden' USING ERRCODE='P0001'; END IF;
 RETURN actor;
END;
$$;
REVOKE ALL ON FUNCTION public.production_admin_actor(text,text[]) FROM PUBLIC;
CREATE FUNCTION public.propose_production_wallet_restriction(p_token text,p_id uuid,p_target uuid,p_block boolean,p_reason text,p_evidence text)
RETURNS uuid LANGUAGE plpgsql SECURITY DEFINER SET search_path=pg_catalog,public,pg_temp AS $$
DECLARE actor uuid; previous public.production_admin_actions%ROWTYPE;
BEGIN
 actor:=public.production_admin_actor(p_token,ARRAY['risk']);
 IF p_id IS NULL OR p_target IS NULL OR p_target=actor OR p_block IS NULL OR p_reason IS NULL OR length(btrim(p_reason)) NOT BETWEEN 1 AND 300
 OR p_evidence IS NULL OR p_evidence !~ '^[A-Za-z0-9._:-]{1,100}$' THEN RAISE EXCEPTION 'invalid_admin_action' USING ERRCODE='22023'; END IF;
 PERFORM id FROM public.users WHERE (environment,brand_id,id)=('production','fwd',actor) FOR UPDATE;
 IF public.production_admin_actor(p_token,ARRAY['risk'])<>actor THEN RAISE EXCEPTION 'admin_forbidden' USING ERRCODE='P0001'; END IF;
 SELECT * INTO previous FROM public.production_admin_actions WHERE (environment,brand_id,id)=('production','fwd',p_id);
 IF FOUND THEN
  IF (previous.proposer,previous.target_id,previous.blocked,previous.reason,previous.evidence) IS DISTINCT FROM
    (actor,p_target,p_block,p_reason,p_evidence) THEN RAISE EXCEPTION 'idempotency_conflict' USING ERRCODE='P0001'; END IF;
  RETURN p_id;
 END IF;
 INSERT INTO public.production_admin_actions(environment,brand_id,id,target_id,proposer,blocked,reason,evidence)
 VALUES ('production','fwd',p_id,p_target,actor,p_block,p_reason,p_evidence);
 RETURN p_id;
END;
$$;
CREATE FUNCTION public.decide_production_wallet_restriction(p_token text,p_id uuid,p_approve boolean)
RETURNS boolean LANGUAGE plpgsql SECURITY DEFINER SET search_path=pg_catalog,public,pg_temp AS $$
DECLARE actor uuid; a public.production_admin_actions%ROWTYPE; d public.production_admin_decisions%ROWTYPE;
BEGIN
 actor:=public.production_admin_actor(p_token,ARRAY['risk']);
 IF p_id IS NULL OR p_approve IS NULL THEN RAISE EXCEPTION 'invalid_admin_action' USING ERRCODE='22023'; END IF;
 SELECT * INTO a FROM public.production_admin_actions WHERE (environment,brand_id,id)=('production','fwd',p_id);
 IF NOT FOUND OR actor IN (a.proposer,a.target_id) THEN RAISE EXCEPTION 'admin_forbidden' USING ERRCODE='P0001'; END IF;
 PERFORM id FROM public.users WHERE environment='production' AND brand_id='fwd' AND id IN (actor,a.proposer,a.target_id) ORDER BY id FOR UPDATE;
 PERFORM public.production_admin_actor(p_token,ARRAY['risk']);
 SELECT * INTO d FROM public.production_admin_decisions WHERE (environment,brand_id,action_id)=('production','fwd',p_id);
 IF FOUND THEN
  IF d.reviewer<>actor OR d.approved<>p_approve THEN RAISE EXCEPTION 'idempotency_conflict' USING ERRCODE='P0001'; END IF;
  RETURN d.approved;
 END IF;
 IF p_approve THEN
  UPDATE public.wallets SET admin_risk_blocked=a.blocked WHERE (environment,brand_id,user_id)=('production','fwd',a.target_id);
  IF NOT FOUND THEN RAISE EXCEPTION 'not_found' USING ERRCODE='P0001'; END IF;
 END IF;
 INSERT INTO public.production_admin_decisions(environment,brand_id,action_id,reviewer,approved)
 VALUES ('production','fwd',p_id,actor,p_approve);
 RETURN p_approve;
END;
$$;
CREATE FUNCTION public.read_production_admin_health(p_token text) RETURNS jsonb
LANGUAGE plpgsql SECURITY DEFINER SET search_path=pg_catalog,public,pg_temp AS $$
DECLARE actor uuid;
BEGIN
 actor:=public.production_admin_actor(p_token,ARRAY['risk','finance','auditor']);
 RETURN jsonb_build_object('canManageRisk',EXISTS (SELECT 1 FROM public.production_admin_roles
 WHERE (environment,brand_id,user_id,role)=('production','fwd',actor,'risk') AND enabled),'pendingRestrictions',(SELECT count(*) FROM public.production_admin_actions a
 WHERE a.environment='production' AND a.brand_id='fwd' AND NOT EXISTS
 (SELECT 1 FROM public.production_admin_decisions d WHERE (d.environment,d.brand_id,d.action_id)=(a.environment,a.brand_id,a.id))),
 'ledgerDiscrepancies',(SELECT count(*) FROM (SELECT journal_id,currency FROM public.ledger_entries
 WHERE environment='production' AND brand_id='fwd' GROUP BY journal_id,currency
 HAVING sum(CASE side WHEN 'credit' THEN amount ELSE -amount END)<>0) x));
END;
$$;
CREATE FUNCTION public.read_production_admin_actions(p_token text) RETURNS jsonb
LANGUAGE plpgsql SECURITY DEFINER SET search_path=pg_catalog,public,pg_temp AS $$
BEGIN
 PERFORM public.production_admin_actor(p_token,ARRAY['risk','auditor']);
 RETURN (SELECT coalesce(jsonb_agg(to_jsonb(x) ORDER BY x.created_at DESC,x.id),'[]'::jsonb) FROM (
  SELECT a.id,a.target_id AS "targetId",a.proposer,a.blocked,a.reason,a.evidence,a.created_at,
   d.reviewer,d.approved,d.decided_at
  FROM public.production_admin_actions a LEFT JOIN public.production_admin_decisions d
   ON (d.environment,d.brand_id,d.action_id)=(a.environment,a.brand_id,a.id)
  WHERE a.environment='production' AND a.brand_id='fwd' ORDER BY a.created_at DESC,a.id LIMIT 100
 ) x);
END;
$$;
REVOKE ALL ON FUNCTION public.read_production_admin_actions(text) FROM PUBLIC;
REVOKE ALL ON FUNCTION public.propose_production_wallet_restriction(text,uuid,uuid,boolean,text,text),
 public.decide_production_wallet_restriction(text,uuid,boolean),public.read_production_admin_health(text) FROM PUBLIC;
GRANT CREATE ON SCHEMA public TO fwd_voucher_executor;
ALTER FUNCTION public.production_admin_actor(text,text[]) OWNER TO fwd_voucher_executor;
ALTER FUNCTION public.propose_production_wallet_restriction(text,uuid,uuid,boolean,text,text) OWNER TO fwd_voucher_executor;
ALTER FUNCTION public.decide_production_wallet_restriction(text,uuid,boolean) OWNER TO fwd_voucher_executor;
ALTER FUNCTION public.read_production_admin_health(text) OWNER TO fwd_voucher_executor;
ALTER FUNCTION public.read_production_admin_actions(text) OWNER TO fwd_voucher_executor;
REVOKE CREATE ON SCHEMA public FROM fwd_voucher_executor;
GRANT EXECUTE ON FUNCTION public.propose_production_wallet_restriction(text,uuid,uuid,boolean,text,text),
 public.decide_production_wallet_restriction(text,uuid,boolean),public.read_production_admin_health(text),public.read_production_admin_actions(text) TO fwd_runtime;
COMMIT;
