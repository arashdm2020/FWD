-- Document bytes stay in a separately controlled encrypted evidence store.
BEGIN;
CREATE TABLE public.production_kyc_evidence (
 environment text NOT NULL CHECK(environment='production'),brand_id text NOT NULL,review_id uuid NOT NULL,
 evidence_ref text NOT NULL CHECK(evidence_ref ~ '^[A-Za-z0-9._:-]{1,100}$'),
 PRIMARY KEY(environment,brand_id,review_id),
 FOREIGN KEY(environment,brand_id,review_id) REFERENCES public.treasury_identity_reviews
);
CREATE TABLE public.production_kyc_revocations (
 environment text NOT NULL CHECK(environment='production'),brand_id text NOT NULL,id uuid NOT NULL,
 user_id uuid NOT NULL,actor uuid NOT NULL,reason text NOT NULL,recorded_at timestamptz NOT NULL DEFAULT clock_timestamp(),
 PRIMARY KEY(environment,brand_id,id),FOREIGN KEY(environment,brand_id,user_id) REFERENCES public.wallets,
 FOREIGN KEY(environment,brand_id,actor) REFERENCES public.users
);
-- Stable keyed identity fingerprints are supplied by the independent reviewer
-- from the verified evidence system. Never store document numbers here.
CREATE TABLE public.production_verified_identities (
 environment text NOT NULL CHECK(environment='production'),brand_id text NOT NULL CHECK(brand_id='fwd'),
 user_id uuid NOT NULL,identity_digest bytea NOT NULL CHECK(octet_length(identity_digest)=32),
 first_review uuid NOT NULL,reviewer uuid NOT NULL,created_at timestamptz NOT NULL DEFAULT clock_timestamp(),
 PRIMARY KEY(environment,brand_id,user_id),UNIQUE(environment,brand_id,identity_digest),
 FOREIGN KEY(environment,brand_id,user_id) REFERENCES public.wallets,
 FOREIGN KEY(environment,brand_id,first_review) REFERENCES public.treasury_identity_reviews,
 FOREIGN KEY(environment,brand_id,reviewer) REFERENCES public.users
);
CREATE TRIGGER verified_identity_immutable BEFORE UPDATE OR DELETE ON public.production_verified_identities
 FOR EACH ROW EXECUTE FUNCTION public.immutable_financial_record();
GRANT SELECT,INSERT ON public.production_verified_identities TO fwd_voucher_executor;
CREATE TRIGGER kyc_evidence_immutable BEFORE UPDATE OR DELETE ON public.production_kyc_evidence
 FOR EACH ROW EXECUTE FUNCTION public.immutable_financial_record();
CREATE TRIGGER kyc_revocation_immutable BEFORE UPDATE OR DELETE ON public.production_kyc_revocations
 FOR EACH ROW EXECUTE FUNCTION public.immutable_financial_record();
CREATE FUNCTION public.guard_kyc_decision() RETURNS trigger LANGUAGE plpgsql
SET search_path=pg_catalog,public,pg_temp AS $$
BEGIN
 IF TG_OP='DELETE' OR OLD.decision IS NOT NULL OR NEW.decision IS NULL OR
 (NEW.environment,NEW.brand_id,NEW.user_id,NEW.id,NEW.country,NEW.document_type,NEW.submitted_at)
 IS DISTINCT FROM (OLD.environment,OLD.brand_id,OLD.user_id,OLD.id,OLD.country,OLD.document_type,OLD.submitted_at)
 THEN RAISE EXCEPTION 'immutable_kyc_review' USING ERRCODE='23514'; END IF;
 RETURN NEW;
END;
$$;
CREATE TRIGGER kyc_review_guard BEFORE UPDATE OR DELETE ON public.treasury_identity_reviews
 FOR EACH ROW EXECUTE FUNCTION public.guard_kyc_decision();
GRANT SELECT,INSERT ON public.treasury_identity_reviews,public.production_kyc_evidence,public.production_kyc_revocations TO fwd_voucher_executor;
GRANT UPDATE (reviewer_id,decision,decided_at,reason) ON public.treasury_identity_reviews TO fwd_voucher_executor;
GRANT UPDATE (verified) ON public.wallets TO fwd_voucher_executor;
CREATE FUNCTION public.production_kyc_actor(p_token text) RETURNS uuid LANGUAGE plpgsql
SET search_path=pg_catalog,public,pg_temp AS $$
DECLARE actor uuid;
BEGIN
 IF p_token IS NULL OR p_token !~ '^[A-Za-z0-9_-]{43}$' THEN RAISE EXCEPTION 'unauthenticated' USING ERRCODE='28000'; END IF;
 SELECT user_id INTO actor FROM public.sessions WHERE environment='production' AND brand_id='fwd'
 AND digest=sha256(convert_to(p_token,'UTF8')) AND expires_at>clock_timestamp();
 IF NOT FOUND THEN RAISE EXCEPTION 'unauthenticated' USING ERRCODE='28000'; END IF;
 RETURN actor;
END;
$$;
CREATE FUNCTION public.submit_production_kyc(p_token text,p_id uuid,p_country text,p_document text,p_evidence text)
RETURNS uuid LANGUAGE plpgsql SECURITY DEFINER SET search_path=pg_catalog,public,pg_temp AS $$
DECLARE actor uuid; prior public.treasury_identity_reviews%ROWTYPE; evidence text;
BEGIN
 actor:=public.production_kyc_actor(p_token);
 IF p_id IS NULL OR p_country IS NULL OR p_country NOT IN ('IR','TR','OTHER') OR p_document IS NULL
 OR p_document NOT IN ('identity_card','passport') OR p_evidence IS NULL OR p_evidence !~ '^[A-Za-z0-9._:-]{1,100}$'
 THEN RAISE EXCEPTION 'invalid_kyc' USING ERRCODE='22023'; END IF;
 PERFORM id FROM public.users WHERE (environment,brand_id,id)=('production','fwd',actor) FOR UPDATE;
 PERFORM public.production_kyc_actor(p_token);
 SELECT * INTO prior FROM public.treasury_identity_reviews WHERE (environment,brand_id,id)=('production','fwd',p_id);
 IF FOUND THEN
  SELECT evidence_ref INTO evidence FROM public.production_kyc_evidence WHERE (environment,brand_id,review_id)=('production','fwd',p_id);
  IF (prior.user_id,prior.country,prior.document_type,evidence) IS DISTINCT FROM (actor,p_country,p_document,p_evidence)
  THEN RAISE EXCEPTION 'idempotency_conflict' USING ERRCODE='P0001'; END IF;
  RETURN p_id;
 END IF;
 IF NOT EXISTS (SELECT 1 FROM public.wallets WHERE (environment,brand_id,user_id)=('production','fwd',actor) AND enabled AND NOT admin_risk_blocked)
 THEN RAISE EXCEPTION 'admin_forbidden' USING ERRCODE='P0001'; END IF;
 IF EXISTS (SELECT 1 FROM public.treasury_identity_reviews WHERE (environment,brand_id,user_id)=('production','fwd',actor) AND decision IS NULL)
 THEN RAISE EXCEPTION 'idempotency_conflict' USING ERRCODE='P0001'; END IF;
 INSERT INTO public.treasury_identity_reviews(environment,brand_id,user_id,id,country,document_type,submitted_at)
 VALUES ('production','fwd',actor,p_id,p_country,p_document,clock_timestamp());
 INSERT INTO public.production_kyc_evidence VALUES ('production','fwd',p_id,p_evidence);
 RETURN p_id;
END;
$$;
CREATE FUNCTION public.decide_production_kyc(p_token text,p_id uuid,p_approve boolean,p_reason text,p_identity text)
RETURNS boolean LANGUAGE plpgsql SECURITY DEFINER SET search_path=pg_catalog,public,pg_temp AS $$
DECLARE actor uuid; r public.treasury_identity_reviews%ROWTYPE; outcome text; existing bytea;
BEGIN
 actor:=public.production_admin_actor(p_token,ARRAY['risk']);
 IF p_id IS NULL OR p_approve IS NULL OR p_reason IS NULL OR length(btrim(p_reason)) NOT BETWEEN 1 AND 300
 OR (p_approve AND (p_identity IS NULL OR p_identity !~ '^[0-9a-f]{64}$'))
 OR (NOT p_approve AND p_identity IS NOT NULL)
 THEN RAISE EXCEPTION 'invalid_kyc' USING ERRCODE='22023'; END IF;
 SELECT * INTO r FROM public.treasury_identity_reviews WHERE (environment,brand_id,id)=('production','fwd',p_id);
 IF NOT FOUND OR r.user_id=actor THEN RAISE EXCEPTION 'admin_forbidden' USING ERRCODE='P0001'; END IF;
 PERFORM id FROM public.users WHERE environment='production' AND brand_id='fwd' AND id IN (actor,r.user_id) ORDER BY id FOR UPDATE;
 PERFORM public.production_admin_actor(p_token,ARRAY['risk']);
 SELECT * INTO r FROM public.treasury_identity_reviews WHERE (environment,brand_id,id)=('production','fwd',p_id) FOR UPDATE;
 outcome:=CASE WHEN p_approve THEN 'approved' ELSE 'rejected' END;
 IF r.decision IS NOT NULL THEN
  IF p_approve THEN
   SELECT identity_digest INTO existing FROM public.production_verified_identities
    WHERE (environment,brand_id,user_id)=('production','fwd',r.user_id);
   IF existing IS DISTINCT FROM decode(p_identity,'hex') THEN RAISE EXCEPTION 'idempotency_conflict' USING ERRCODE='P0001'; END IF;
  END IF;
  IF (r.reviewer_id,r.decision,r.reason) IS DISTINCT FROM (actor,outcome,btrim(p_reason))
  THEN RAISE EXCEPTION 'idempotency_conflict' USING ERRCODE='P0001'; END IF;
  RETURN p_approve;
 END IF;
 IF NOT EXISTS (SELECT 1 FROM public.production_kyc_evidence WHERE (environment,brand_id,review_id)=('production','fwd',p_id))
 THEN RAISE EXCEPTION 'invalid_kyc' USING ERRCODE='P0001'; END IF;
 IF p_approve THEN
  INSERT INTO public.production_verified_identities(environment,brand_id,user_id,identity_digest,first_review,reviewer)
   VALUES ('production','fwd',r.user_id,decode(p_identity,'hex'),p_id,actor) ON CONFLICT DO NOTHING;
  SELECT identity_digest INTO existing FROM public.production_verified_identities
   WHERE (environment,brand_id,user_id)=('production','fwd',r.user_id);
  IF existing IS DISTINCT FROM decode(p_identity,'hex') THEN RAISE EXCEPTION 'identity_duplicate' USING ERRCODE='P0001'; END IF;
 END IF;
 UPDATE public.treasury_identity_reviews SET reviewer_id=actor,decision=outcome,decided_at=clock_timestamp(),reason=btrim(p_reason)
 WHERE (environment,brand_id,id)=('production','fwd',p_id);
 IF p_approve THEN
  UPDATE public.wallets SET verified=true WHERE (environment,brand_id,user_id)=('production','fwd',r.user_id);
 END IF;
 RETURN p_approve;
END;
$$;
CREATE FUNCTION public.revoke_production_kyc(p_token text,p_id uuid,p_user uuid,p_reason text)
RETURNS void LANGUAGE plpgsql SECURITY DEFINER SET search_path=pg_catalog,public,pg_temp AS $$
DECLARE actor uuid; old public.production_kyc_revocations%ROWTYPE;
BEGIN
 actor:=public.production_admin_actor(p_token,ARRAY['risk']);
 IF p_id IS NULL OR p_user IS NULL OR actor=p_user OR p_reason IS NULL OR length(btrim(p_reason)) NOT BETWEEN 1 AND 300
 THEN RAISE EXCEPTION 'invalid_kyc' USING ERRCODE='22023'; END IF;
 PERFORM pg_advisory_xact_lock(hashtextextended('fwd:kyc:revoke:'||p_id::text,0));
 SELECT * INTO old FROM public.production_kyc_revocations WHERE (environment,brand_id,id)=('production','fwd',p_id);
 IF FOUND THEN
  IF (old.actor,old.user_id,old.reason) IS DISTINCT FROM (actor,p_user,btrim(p_reason))
  THEN RAISE EXCEPTION 'idempotency_conflict' USING ERRCODE='P0001'; END IF;
  RETURN;
 END IF;
 PERFORM id FROM public.users WHERE environment='production' AND brand_id='fwd' AND id IN (actor,p_user) ORDER BY id FOR UPDATE;
 PERFORM public.production_admin_actor(p_token,ARRAY['risk']);
 UPDATE public.wallets SET verified=false WHERE (environment,brand_id,user_id)=('production','fwd',p_user);
 IF NOT FOUND THEN RAISE EXCEPTION 'not_found' USING ERRCODE='P0001'; END IF;
 UPDATE public.treasury_identity_reviews SET reviewer_id=actor,decision='rejected',decided_at=clock_timestamp(),reason='Verification revoked'
 WHERE (environment,brand_id,user_id)=('production','fwd',p_user) AND decision IS NULL;
 INSERT INTO public.production_kyc_revocations(environment,brand_id,id,user_id,actor,reason)
 VALUES ('production','fwd',p_id,p_user,actor,btrim(p_reason));
END;
$$;
CREATE FUNCTION public.read_production_kyc(p_token text,p_staff boolean) RETURNS jsonb
LANGUAGE plpgsql SECURITY DEFINER SET search_path=pg_catalog,public,pg_temp AS $$
DECLARE actor uuid;
BEGIN
 actor:=public.production_kyc_actor(p_token);
 IF p_staff THEN PERFORM public.production_admin_actor(p_token,ARRAY['risk','auditor']); END IF;
 RETURN (SELECT coalesce(jsonb_agg(to_jsonb(x) ORDER BY x.submitted_at DESC,x.id),'[]'::jsonb) FROM
 (SELECT r.id,r.user_id,r.country,r.document_type,r.submitted_at,r.reviewer_id,r.decision,r.decided_at,r.reason,
 CASE WHEN p_staff THEN e.evidence_ref END AS evidence_ref
 FROM public.treasury_identity_reviews r LEFT JOIN public.production_kyc_evidence e
 ON (e.environment,e.brand_id,e.review_id)=(r.environment,r.brand_id,r.id)
 WHERE r.environment='production' AND r.brand_id='fwd'
 AND (p_staff OR r.user_id=actor) ORDER BY r.submitted_at DESC,r.id LIMIT 100) x);
END;
$$;
REVOKE ALL ON FUNCTION public.production_kyc_actor(text),public.submit_production_kyc(text,uuid,text,text,text),
 public.decide_production_kyc(text,uuid,boolean,text,text),public.revoke_production_kyc(text,uuid,uuid,text),
 public.read_production_kyc(text,boolean) FROM PUBLIC;
GRANT CREATE ON SCHEMA public TO fwd_voucher_executor;
ALTER FUNCTION public.production_kyc_actor(text) OWNER TO fwd_voucher_executor;
ALTER FUNCTION public.submit_production_kyc(text,uuid,text,text,text) OWNER TO fwd_voucher_executor;
ALTER FUNCTION public.decide_production_kyc(text,uuid,boolean,text,text) OWNER TO fwd_voucher_executor;
ALTER FUNCTION public.revoke_production_kyc(text,uuid,uuid,text) OWNER TO fwd_voucher_executor;
ALTER FUNCTION public.read_production_kyc(text,boolean) OWNER TO fwd_voucher_executor;
REVOKE CREATE ON SCHEMA public FROM fwd_voucher_executor;
GRANT EXECUTE ON FUNCTION public.submit_production_kyc(text,uuid,text,text,text),
 public.decide_production_kyc(text,uuid,boolean,text,text),public.revoke_production_kyc(text,uuid,uuid,text),
 public.read_production_kyc(text,boolean) TO fwd_runtime;
COMMIT;
