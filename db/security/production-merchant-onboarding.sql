-- Two-person merchant onboarding. Settlement remains disabled.
BEGIN;
CREATE TABLE public.production_merchant_applications (
 environment text NOT NULL CHECK(environment='production'), brand_id text NOT NULL,
 id uuid NOT NULL, manager uuid NOT NULL, proposer uuid NOT NULL, name text NOT NULL,
 reason text NOT NULL, created_at timestamptz NOT NULL DEFAULT clock_timestamp(),
 PRIMARY KEY(environment,brand_id,id),
 FOREIGN KEY(environment,brand_id,manager) REFERENCES public.users,
 FOREIGN KEY(environment,brand_id,proposer) REFERENCES public.users
);
CREATE TABLE public.production_merchant_decisions (
 environment text NOT NULL, brand_id text NOT NULL, application_id uuid NOT NULL,
 reviewer uuid NOT NULL, approved boolean NOT NULL, decided_at timestamptz NOT NULL DEFAULT clock_timestamp(),
 PRIMARY KEY(environment,brand_id,application_id),
 FOREIGN KEY(environment,brand_id,application_id) REFERENCES public.production_merchant_applications,
 FOREIGN KEY(environment,brand_id,reviewer) REFERENCES public.users
);
CREATE TRIGGER merchant_application_immutable BEFORE UPDATE OR DELETE ON public.production_merchant_applications
 FOR EACH ROW EXECUTE FUNCTION public.immutable_financial_record();
CREATE TRIGGER merchant_decision_immutable BEFORE UPDATE OR DELETE ON public.production_merchant_decisions
 FOR EACH ROW EXECUTE FUNCTION public.immutable_financial_record();
GRANT SELECT,INSERT ON public.production_merchant_applications,public.production_merchant_decisions TO fwd_voucher_executor;
GRANT INSERT ON public.merchants,public.merchant_services,public.merchant_roles,public.merchant_audit TO fwd_voucher_executor;
GRANT SELECT ON public.merchants,public.merchant_services,public.merchant_roles TO fwd_voucher_executor;
GRANT INSERT (environment,brand_id,service_id,currency,purpose) ON public.ledger_accounts TO fwd_voucher_executor;

CREATE FUNCTION public.propose_production_merchant(p_token text,p_id uuid,p_manager uuid,p_name text,p_reason text)
RETURNS uuid LANGUAGE plpgsql SECURITY DEFINER SET search_path=pg_catalog,public,pg_temp AS $$
DECLARE actor uuid; a public.production_merchant_applications%ROWTYPE;
BEGIN
 actor:=public.production_admin_actor(p_token,ARRAY['finance']);
 IF p_id IS NULL OR p_manager IS NULL OR p_name IS NULL OR length(btrim(p_name)) NOT BETWEEN 1 AND 100
 OR p_reason IS NULL OR length(btrim(p_reason)) NOT BETWEEN 1 AND 300 OR actor=p_manager
 THEN RAISE EXCEPTION 'invalid_merchant_application' USING ERRCODE='22023'; END IF;
 PERFORM pg_advisory_xact_lock(hashtextextended('fwd:merchant:application:'||p_id::text,0));
 SELECT * INTO a FROM public.production_merchant_applications WHERE (environment,brand_id,id)=('production','fwd',p_id);
 IF FOUND THEN
  IF (a.proposer,a.manager,a.name,a.reason) IS DISTINCT FROM (actor,p_manager,btrim(p_name),btrim(p_reason))
  THEN RAISE EXCEPTION 'idempotency_conflict' USING ERRCODE='P0001'; END IF;
  RETURN p_id;
 END IF;
 IF NOT EXISTS (SELECT 1 FROM public.wallets WHERE (environment,brand_id,user_id)=('production','fwd',p_manager)
 AND enabled AND verified AND NOT admin_risk_blocked)
 THEN RAISE EXCEPTION 'merchant_scope_denied' USING ERRCODE='P0001'; END IF;
 INSERT INTO public.production_merchant_applications(environment,brand_id,id,manager,proposer,name,reason)
 VALUES ('production','fwd',p_id,p_manager,actor,btrim(p_name),btrim(p_reason));
 RETURN p_id;
END;
$$;
CREATE FUNCTION public.decide_production_merchant(p_token text,p_id uuid,p_approved boolean)
RETURNS boolean LANGUAGE plpgsql SECURITY DEFINER SET search_path=pg_catalog,public,pg_temp AS $$
DECLARE actor uuid; a public.production_merchant_applications%ROWTYPE; d public.production_merchant_decisions%ROWTYPE;
BEGIN
 actor:=public.production_admin_actor(p_token,ARRAY['risk']);
 IF p_id IS NULL OR p_approved IS NULL THEN RAISE EXCEPTION 'invalid_merchant_application' USING ERRCODE='22023'; END IF;
 PERFORM pg_advisory_xact_lock(hashtextextended('fwd:merchant:application:'||p_id::text,0));
 SELECT * INTO a FROM public.production_merchant_applications WHERE (environment,brand_id,id)=('production','fwd',p_id);
 IF NOT FOUND OR actor IN (a.proposer,a.manager) THEN RAISE EXCEPTION 'admin_forbidden' USING ERRCODE='P0001'; END IF;
 PERFORM user_id FROM public.wallets WHERE environment='production' AND brand_id='fwd' AND user_id=a.manager FOR UPDATE;
 PERFORM public.production_admin_actor(p_token,ARRAY['risk']);
 SELECT * INTO d FROM public.production_merchant_decisions WHERE (environment,brand_id,application_id)=('production','fwd',p_id);
 IF FOUND THEN
  IF (d.reviewer,d.approved) IS DISTINCT FROM (actor,p_approved) THEN RAISE EXCEPTION 'idempotency_conflict' USING ERRCODE='P0001'; END IF;
  RETURN d.approved;
 END IF;
 IF clock_timestamp()>=a.created_at+interval '24 hours' THEN RAISE EXCEPTION 'stale_preview' USING ERRCODE='P0001'; END IF;
 IF p_approved THEN
  IF NOT EXISTS (SELECT 1 FROM public.wallets WHERE (environment,brand_id,user_id)=('production','fwd',a.manager)
   AND enabled AND verified AND NOT admin_risk_blocked)
  THEN RAISE EXCEPTION 'merchant_scope_denied' USING ERRCODE='P0001'; END IF;
  INSERT INTO public.merchants(environment,brand_id,id,name) VALUES ('production','fwd',p_id,a.name);
  INSERT INTO public.merchant_services(environment,brand_id,id,merchant_id,name,settlement_route)
   VALUES ('production','fwd',p_id,p_id,a.name,'disabled');
  INSERT INTO public.merchant_roles VALUES ('production','fwd',p_id,a.manager,'manager');
  INSERT INTO public.ledger_accounts(environment,brand_id,service_id,currency,purpose)
   SELECT 'production','fwd',p_id,c,'merchant' FROM unnest(ARRAY['USD','EUR']) c;
  INSERT INTO public.merchant_audit(environment,brand_id,service_id,actor,action,subject)
   VALUES ('production','fwd',p_id,actor::text,'service.onboarded',p_id::text);
 END IF;
 INSERT INTO public.production_merchant_decisions(environment,brand_id,application_id,reviewer,approved)
 VALUES ('production','fwd',p_id,actor,p_approved);
 RETURN p_approved;
END;
$$;
CREATE FUNCTION public.read_production_merchant_applications(p_token text)
RETURNS jsonb LANGUAGE plpgsql SECURITY DEFINER SET search_path=pg_catalog,public,pg_temp AS $$
BEGIN
 PERFORM public.production_admin_actor(p_token,ARRAY['finance','risk','auditor']);
 RETURN (SELECT coalesce(jsonb_agg(to_jsonb(x) ORDER BY x.created_at DESC,x.id),'[]'::jsonb) FROM (
 SELECT a.id,a.manager,a.proposer,a.name,a.reason,a.created_at,d.reviewer,d.approved
 FROM public.production_merchant_applications a LEFT JOIN public.production_merchant_decisions d
 ON (d.environment,d.brand_id,d.application_id)=(a.environment,a.brand_id,a.id)
 WHERE a.environment='production' AND a.brand_id='fwd' ORDER BY a.created_at DESC,a.id LIMIT 100) x);
END;
$$;
REVOKE ALL ON FUNCTION public.propose_production_merchant(text,uuid,uuid,text,text),
 public.decide_production_merchant(text,uuid,boolean),public.read_production_merchant_applications(text) FROM PUBLIC;
GRANT CREATE ON SCHEMA public TO fwd_voucher_executor;
ALTER FUNCTION public.propose_production_merchant(text,uuid,uuid,text,text) OWNER TO fwd_voucher_executor;
ALTER FUNCTION public.decide_production_merchant(text,uuid,boolean) OWNER TO fwd_voucher_executor;
ALTER FUNCTION public.read_production_merchant_applications(text) OWNER TO fwd_voucher_executor;
REVOKE CREATE ON SCHEMA public FROM fwd_voucher_executor;
GRANT EXECUTE ON FUNCTION public.propose_production_merchant(text,uuid,uuid,text,text),
 public.decide_production_merchant(text,uuid,boolean),public.read_production_merchant_applications(text) TO fwd_runtime;
COMMIT;
