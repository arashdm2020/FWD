-- Finance-owned policy publication with independent approval.
BEGIN;
ALTER TABLE public.voucher_policies ALTER COLUMN eur_per_usd_num DROP NOT NULL;
ALTER TABLE public.voucher_policies ALTER COLUMN eur_per_usd_den DROP NOT NULL;
ALTER TABLE public.voucher_policies ADD CONSTRAINT production_fx_pair
 CHECK ((eur_per_usd_num IS NULL)=(eur_per_usd_den IS NULL));

CREATE TABLE public.production_financial_policy_proposals (
 environment text NOT NULL CHECK(environment='production'),brand_id text NOT NULL CHECK(brand_id='fwd'),
 id uuid NOT NULL,proposer uuid NOT NULL,financial_version integer NOT NULL,voucher_version integer NOT NULL,
 issuance bigint NOT NULL CHECK(issuance>=0),withdrawal bigint NOT NULL CHECK(withdrawal>=0),
 verified_withdrawal bigint NOT NULL CHECK(verified_withdrawal>=0),
 fx_num bigint,fx_den bigint,fx_until timestamptz,reason text NOT NULL CHECK(length(btrim(reason)) BETWEEN 1 AND 300),
 created_at timestamptz NOT NULL DEFAULT clock_timestamp(),PRIMARY KEY(environment,brand_id,id),
 FOREIGN KEY(environment,brand_id,proposer) REFERENCES public.users,
 CHECK((fx_num IS NULL AND fx_den IS NULL AND fx_until IS NULL) OR
       (fx_num IS NOT NULL AND fx_den IS NOT NULL AND fx_until IS NOT NULL AND fx_num>0 AND fx_den>0
        AND fx_num::numeric<=1000*fx_den::numeric))
);
CREATE TABLE public.production_financial_policy_decisions (
 environment text NOT NULL,brand_id text NOT NULL,proposal uuid NOT NULL,reviewer uuid NOT NULL,
 approved boolean NOT NULL,financial_version integer,voucher_version integer,
 decided_at timestamptz NOT NULL DEFAULT clock_timestamp(),PRIMARY KEY(environment,brand_id,proposal),
 FOREIGN KEY(environment,brand_id,proposal) REFERENCES public.production_financial_policy_proposals,
 FOREIGN KEY(environment,brand_id,reviewer) REFERENCES public.users
);
CREATE TRIGGER financial_proposal_immutable BEFORE UPDATE OR DELETE ON public.production_financial_policy_proposals
 FOR EACH ROW EXECUTE FUNCTION public.immutable_financial_record();
CREATE TRIGGER financial_decision_immutable BEFORE UPDATE OR DELETE ON public.production_financial_policy_decisions
 FOR EACH ROW EXECUTE FUNCTION public.immutable_financial_record();
GRANT SELECT,INSERT ON public.production_financial_policy_proposals,public.production_financial_policy_decisions,
 public.financial_policies,public.voucher_policies TO fwd_voucher_executor;

CREATE FUNCTION public.propose_production_financial_policy(p_token text,p_id uuid,p_fin integer,p_voucher integer,
 p_issue bigint,p_withdraw bigint,p_verified bigint,p_num bigint,p_den bigint,p_until timestamptz,p_reason text)
RETURNS uuid LANGUAGE plpgsql SECURITY DEFINER SET search_path=pg_catalog,public,pg_temp AS $$
DECLARE actor uuid; p public.production_financial_policy_proposals%ROWTYPE;
BEGIN
 actor:=public.production_admin_actor(p_token,ARRAY['finance']);
 IF p_id IS NULL OR p_fin IS NULL OR p_fin<1 OR p_voucher IS NULL OR p_voucher<0 OR
 p_issue IS NULL OR p_issue<0 OR p_withdraw IS NULL OR p_withdraw<0 OR p_verified IS NULL OR p_verified<0 OR
 p_reason IS NULL OR length(btrim(p_reason)) NOT BETWEEN 1 AND 300 OR
 NOT ((p_num IS NULL AND p_den IS NULL AND p_until IS NULL) OR
      (p_num IS NOT NULL AND p_den IS NOT NULL AND p_until IS NOT NULL AND p_num>0 AND p_den>0
       AND p_num::numeric<=1000*p_den::numeric AND p_until>clock_timestamp()))
 THEN RAISE EXCEPTION 'invalid_policy' USING ERRCODE='22023'; END IF;
 PERFORM pg_advisory_xact_lock(743996528);
 PERFORM public.production_admin_actor(p_token,ARRAY['finance']);
 SELECT * INTO p FROM public.production_financial_policy_proposals WHERE (environment,brand_id,id)=('production','fwd',p_id);
 IF FOUND THEN
  IF (p.proposer,p.financial_version,p.voucher_version,p.issuance,p.withdrawal,p.verified_withdrawal,p.fx_num,p.fx_den,p.fx_until,p.reason)
    IS DISTINCT FROM (actor,p_fin,p_voucher,p_issue,p_withdraw,p_verified,p_num,p_den,p_until,btrim(p_reason))
  THEN RAISE EXCEPTION 'idempotency_conflict' USING ERRCODE='P0001'; END IF;
  RETURN p_id;
 END IF;
 INSERT INTO public.production_financial_policy_proposals
  (environment,brand_id,id,proposer,financial_version,voucher_version,issuance,withdrawal,verified_withdrawal,fx_num,fx_den,fx_until,reason)
 VALUES ('production','fwd',p_id,actor,p_fin,p_voucher,p_issue,p_withdraw,p_verified,p_num,p_den,p_until,btrim(p_reason));
 RETURN p_id;
END;
$$;
CREATE FUNCTION public.decide_production_financial_policy(p_token text,p_id uuid,p_approved boolean)
RETURNS jsonb LANGUAGE plpgsql SECURITY DEFINER SET search_path=pg_catalog,public,pg_temp AS $$
DECLARE actor uuid; p public.production_financial_policy_proposals%ROWTYPE;
 d public.production_financial_policy_decisions%ROWTYPE; fv integer; vv integer; previous public.financial_policies%ROWTYPE;
BEGIN
 actor:=public.production_admin_actor(p_token,ARRAY['finance']);
 IF p_id IS NULL OR p_approved IS NULL THEN RAISE EXCEPTION 'invalid_policy' USING ERRCODE='22023'; END IF;
 PERFORM pg_advisory_xact_lock(743996528);
 PERFORM public.production_admin_actor(p_token,ARRAY['finance']);
 SELECT * INTO p FROM public.production_financial_policy_proposals WHERE (environment,brand_id,id)=('production','fwd',p_id);
 IF NOT FOUND OR p.proposer=actor THEN RAISE EXCEPTION 'admin_forbidden' USING ERRCODE='P0001'; END IF;
 SELECT * INTO d FROM public.production_financial_policy_decisions WHERE (environment,brand_id,proposal)=('production','fwd',p_id);
 IF FOUND THEN
  IF (d.reviewer,d.approved) IS DISTINCT FROM (actor,p_approved) THEN RAISE EXCEPTION 'idempotency_conflict' USING ERRCODE='P0001'; END IF;
  RETURN jsonb_build_object('approved',d.approved,'financialVersion',d.financial_version,'voucherVersion',d.voucher_version);
 END IF;
 IF p_approved THEN
  SELECT fp.* INTO previous FROM public.active_financial_policies ap JOIN public.financial_policies fp
    USING(environment,brand_id,version) WHERE (ap.environment,ap.brand_id)=('production','fwd') FOR UPDATE OF ap;
  IF NOT FOUND OR previous.version<>p.financial_version THEN RAISE EXCEPTION 'stale_preview' USING ERRCODE='P0001'; END IF;
  SELECT coalesce(max(version),0) INTO vv FROM public.voucher_policies WHERE environment='production' AND brand_id='fwd';
  IF vv<>p.voucher_version OR (p.fx_until IS NOT NULL AND p.fx_until<=clock_timestamp())
  THEN RAISE EXCEPTION 'stale_preview' USING ERRCODE='P0001'; END IF;
  fv:=previous.version+1; vv:=vv+1;
  INSERT INTO public.financial_policies VALUES ('production','fwd',fv,100,10,p.issuance,p.withdrawal,p.verified_withdrawal);
  INSERT INTO public.voucher_policies VALUES ('production','fwd',vv,100,false,p.fx_num,p.fx_den,coalesce(p.fx_until,'1970-01-01 UTC'));
  UPDATE public.active_financial_policies SET version=fv WHERE (environment,brand_id)=('production','fwd');
 END IF;
 INSERT INTO public.production_financial_policy_decisions(environment,brand_id,proposal,reviewer,approved,financial_version,voucher_version)
 VALUES ('production','fwd',p_id,actor,p_approved,fv,vv);
 RETURN jsonb_build_object('approved',p_approved,'financialVersion',fv,'voucherVersion',vv);
END;
$$;
CREATE FUNCTION public.read_production_financial_policy(p_token text)
RETURNS jsonb LANGUAGE plpgsql SECURITY DEFINER SET search_path=pg_catalog,public,pg_temp AS $$
DECLARE actor uuid;
BEGIN
 actor:=public.production_admin_actor(p_token,ARRAY['finance','auditor']);
 RETURN jsonb_build_object(
 'canManage',EXISTS(SELECT 1 FROM public.production_admin_roles WHERE (environment,brand_id,user_id,role,enabled)=
   ('production','fwd',actor,'finance',true)),
 'financial', (SELECT to_jsonb(p)||jsonb_build_object('issuanceUnits',p.issuance_unverified::text,'withdrawalUnits',p.withdrawal_unverified::text,'verifiedWithdrawalUnits',p.withdrawal_verified::text) FROM public.financial_policies p JOIN public.active_financial_policies a USING(environment,brand_id,version)
  WHERE (a.environment,a.brand_id)=('production','fwd')),
 'voucher',(SELECT to_jsonb(p)||jsonb_build_object('fxNumerator',p.eur_per_usd_num::text,'fxDenominator',p.eur_per_usd_den::text) FROM public.voucher_policies p WHERE environment='production' AND brand_id='fwd' ORDER BY version DESC LIMIT 1),
 'proposals',coalesce((SELECT jsonb_agg(to_jsonb(p)||jsonb_build_object('issuance',p.issuance::text,'withdrawal',p.withdrawal::text,'verified_withdrawal',p.verified_withdrawal::text,'fx_num',p.fx_num::text,'fx_den',p.fx_den::text,'decision',to_jsonb(d)) ORDER BY p.created_at DESC)
  FROM public.production_financial_policy_proposals p LEFT JOIN public.production_financial_policy_decisions d
   ON (d.environment,d.brand_id,d.proposal)=(p.environment,p.brand_id,p.id) WHERE p.environment='production' AND p.brand_id='fwd'),'[]'::jsonb));
END;
$$;
REVOKE ALL ON FUNCTION public.propose_production_financial_policy(text,uuid,integer,integer,bigint,bigint,bigint,bigint,bigint,timestamptz,text),
 public.decide_production_financial_policy(text,uuid,boolean),public.read_production_financial_policy(text) FROM PUBLIC;
GRANT CREATE ON SCHEMA public TO fwd_voucher_executor;
ALTER FUNCTION public.propose_production_financial_policy(text,uuid,integer,integer,bigint,bigint,bigint,bigint,bigint,timestamptz,text) OWNER TO fwd_voucher_executor;
ALTER FUNCTION public.decide_production_financial_policy(text,uuid,boolean) OWNER TO fwd_voucher_executor;
ALTER FUNCTION public.read_production_financial_policy(text) OWNER TO fwd_voucher_executor;
REVOKE CREATE ON SCHEMA public FROM fwd_voucher_executor;
GRANT EXECUTE ON FUNCTION public.propose_production_financial_policy(text,uuid,integer,integer,bigint,bigint,bigint,bigint,bigint,timestamptz,text),
 public.decide_production_financial_policy(text,uuid,boolean),public.read_production_financial_policy(text) TO fwd_runtime;
COMMIT;
