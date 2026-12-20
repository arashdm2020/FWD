-- Separate administrative review principal. The normal runtime cannot
-- provision reviewers, change restrictions or release a blocked voucher.
BEGIN;
CREATE ROLE fwd_voucher_review_runtime NOLOGIN NOINHERIT;
GRANT USAGE ON SCHEMA public TO fwd_voucher_review_runtime;
CREATE TABLE public.production_voucher_reviewers (
    environment text NOT NULL CHECK(environment='production'), brand_id text NOT NULL,
    user_id uuid NOT NULL, restriction_class text NOT NULL CHECK(restriction_class IN ('risk','dispute','legal','security')),
    enabled boolean NOT NULL DEFAULT true, PRIMARY KEY(environment,brand_id,user_id,restriction_class),
    FOREIGN KEY(environment,brand_id,user_id) REFERENCES public.users
);
CREATE TABLE public.production_voucher_restriction_audit (
    environment text NOT NULL CHECK(environment='production'), brand_id text NOT NULL,
    review_id uuid NOT NULL, voucher_id uuid NOT NULL, reviewer_id uuid NOT NULL,
    blocked boolean NOT NULL, restriction_class text NOT NULL CHECK(restriction_class IN ('risk','dispute','legal','security')),
    evidence_ref text NOT NULL CHECK(evidence_ref ~ '^[A-Za-z0-9._:-]{1,100}$'),
    reason text NOT NULL CHECK(length(btrim(reason)) BETWEEN 1 AND 300),
    occurred_at timestamptz NOT NULL, review_due timestamptz NOT NULL,
    releases uuid, PRIMARY KEY(environment,brand_id,review_id),
    FOREIGN KEY(environment,brand_id,voucher_id) REFERENCES public.vouchers,
    FOREIGN KEY(environment,brand_id,reviewer_id,restriction_class) REFERENCES public.production_voucher_reviewers,
    FOREIGN KEY(environment,brand_id,releases) REFERENCES public.production_voucher_restriction_audit,
    CHECK(blocked=(releases IS NULL)), UNIQUE(environment,brand_id,releases)
);
CREATE TRIGGER production_voucher_review_immutable BEFORE UPDATE OR DELETE ON public.production_voucher_restriction_audit
FOR EACH ROW EXECUTE FUNCTION public.immutable_financial_record();
GRANT SELECT ON public.production_voucher_reviewers,public.production_voucher_restriction_audit TO fwd_voucher_executor;
GRANT INSERT ON public.production_voucher_restriction_audit TO fwd_voucher_executor;
GRANT UPDATE (admin_blocked) ON public.vouchers TO fwd_voucher_executor;
CREATE FUNCTION public.review_wallet_voucher(
    p_token text,p_review uuid,p_voucher uuid,p_blocked boolean,p_class text,p_evidence text,p_reason text,p_due timestamptz
) RETURNS jsonb LANGUAGE plpgsql SECURITY DEFINER SET search_path=pg_catalog,public,pg_temp
AS $$
DECLARE actor uuid; v public.vouchers%ROWTYPE; original public.production_voucher_restriction_audit%ROWTYPE;
    existing public.production_voucher_restriction_audit%ROWTYPE; release_id uuid; now_at timestamptz;
BEGIN
    IF p_token IS NULL OR p_token !~ '^[A-Za-z0-9_-]{43}$' THEN RAISE EXCEPTION 'unauthenticated' USING ERRCODE='28000'; END IF;
    IF p_review IS NULL OR p_voucher IS NULL OR p_blocked IS NULL OR p_class IS NULL OR p_class NOT IN ('risk','dispute','legal','security')
      OR p_evidence IS NULL OR p_evidence !~ '^[A-Za-z0-9._:-]{1,100}$' OR p_reason IS NULL
      OR length(btrim(p_reason)) NOT BETWEEN 1 AND 300 OR p_due IS NULL
    THEN RAISE EXCEPTION 'invalid_voucher' USING ERRCODE='22023'; END IF;
    SELECT user_id INTO actor FROM public.sessions WHERE environment='production' AND brand_id='fwd'
      AND digest=sha256(convert_to(p_token,'UTF8')) AND expires_at>clock_timestamp();
    IF NOT FOUND THEN RAISE EXCEPTION 'unauthenticated' USING ERRCODE='28000'; END IF;
    PERFORM id FROM public.users WHERE (environment,brand_id,id)=('production','fwd',actor) FOR UPDATE;
    now_at:=clock_timestamp();
    IF NOT EXISTS (SELECT 1 FROM public.sessions WHERE environment='production' AND brand_id='fwd'
        AND user_id=actor AND digest=sha256(convert_to(p_token,'UTF8')) AND expires_at>now_at)
    THEN RAISE EXCEPTION 'unauthenticated' USING ERRCODE='28000'; END IF;
    IF NOT EXISTS (SELECT 1 FROM public.production_voucher_reviewers WHERE (environment,brand_id,user_id,restriction_class)=('production','fwd',actor,p_class) AND enabled)
    THEN RAISE EXCEPTION 'voucher_restricted' USING ERRCODE='P0001'; END IF;
    SELECT * INTO existing FROM public.production_voucher_restriction_audit WHERE (environment,brand_id,review_id)=('production','fwd',p_review);
    IF FOUND THEN
        IF (existing.voucher_id,existing.reviewer_id,existing.blocked,existing.restriction_class,existing.evidence_ref,existing.reason,existing.review_due)
           IS DISTINCT FROM (p_voucher,actor,p_blocked,p_class,p_evidence,p_reason,p_due)
        THEN RAISE EXCEPTION 'idempotency_conflict' USING ERRCODE='P0001'; END IF;
        RETURN jsonb_build_object('reviewId',p_review,'voucherId',p_voucher,'blocked',p_blocked);
    END IF;
    IF p_due<=now_at OR p_due>now_at+interval '90 days' THEN RAISE EXCEPTION 'invalid_voucher' USING ERRCODE='22023'; END IF;
    SELECT * INTO v FROM public.vouchers WHERE (environment,brand_id,id)=('production','fwd',p_voucher) FOR UPDATE;
    IF NOT FOUND THEN RAISE EXCEPTION 'not_found' USING ERRCODE='P0001'; END IF;
    IF actor IN (v.owner_id,v.beneficiary_id,v.issuer_id) OR v.state NOT IN ('active','expired','unclaimed')
    THEN RAISE EXCEPTION 'voucher_restricted' USING ERRCODE='P0001'; END IF;
    -- A second independent reviewer is required to release an exact block.
    IF p_blocked THEN
        IF EXISTS (SELECT 1 FROM public.production_voucher_restriction_audit a
          WHERE (a.environment,a.brand_id,a.voucher_id,a.restriction_class)=('production','fwd',v.id,p_class)
          AND a.blocked AND NOT EXISTS (SELECT 1 FROM public.production_voucher_restriction_audit b
            WHERE (b.environment,b.brand_id,b.releases)=(a.environment,a.brand_id,a.review_id)))
        THEN RAISE EXCEPTION 'idempotency_conflict' USING ERRCODE='P0001'; END IF;
    ELSE
        IF NOT v.admin_blocked THEN RAISE EXCEPTION 'idempotency_conflict' USING ERRCODE='P0001'; END IF;
        SELECT a.* INTO original FROM public.production_voucher_restriction_audit a
          WHERE (a.environment,a.brand_id,a.voucher_id)=('production','fwd',v.id)
            AND a.restriction_class=p_class AND a.blocked AND NOT EXISTS (SELECT 1 FROM public.production_voucher_restriction_audit b
              WHERE (b.environment,b.brand_id,b.releases)=(a.environment,a.brand_id,a.review_id))
          ORDER BY a.occurred_at DESC LIMIT 1;
        IF NOT FOUND OR original.reviewer_id=actor OR original.restriction_class<>p_class
        THEN RAISE EXCEPTION 'voucher_restricted' USING ERRCODE='P0001'; END IF;
        release_id:=original.review_id;
    END IF;
    INSERT INTO public.production_voucher_restriction_audit VALUES ('production','fwd',p_review,p_voucher,actor,p_blocked,
       p_class,p_evidence,p_reason,now_at,p_due,release_id);
    UPDATE public.vouchers SET admin_blocked=EXISTS (SELECT 1 FROM public.production_voucher_restriction_audit a
      WHERE (a.environment,a.brand_id,a.voucher_id)=('production','fwd',v.id) AND a.blocked
      AND NOT EXISTS (SELECT 1 FROM public.production_voucher_restriction_audit b
          WHERE (b.environment,b.brand_id,b.releases)=(a.environment,a.brand_id,a.review_id))),version=version+1 WHERE (environment,brand_id,id)=('production','fwd',v.id);
    SET CONSTRAINTS public.voucher_liability_on_voucher IMMEDIATE;
    SET CONSTRAINTS public.voucher_liability_on_voucher DEFERRED;
    RETURN jsonb_build_object('reviewId',p_review,'voucherId',p_voucher,'blocked',p_blocked);
END;
$$;
CREATE FUNCTION public.read_production_voucher_reviews(p_token text) RETURNS jsonb
LANGUAGE plpgsql SECURITY DEFINER SET search_path=pg_catalog,public,pg_temp AS $$
DECLARE v_actor uuid; result jsonb;
BEGIN
 v_actor:=public.production_support_actor(p_token);
 IF NOT EXISTS (SELECT 1 FROM public.production_voucher_reviewers WHERE (environment,brand_id,user_id)=
 ('production','fwd',v_actor) AND enabled) THEN RAISE EXCEPTION 'voucher_restricted' USING ERRCODE='P0001'; END IF;
 SELECT jsonb_build_object('classes',coalesce((SELECT jsonb_agg(restriction_class ORDER BY restriction_class)
  FROM public.production_voucher_reviewers WHERE (environment,brand_id,user_id)=('production','fwd',v_actor) AND enabled),'[]'::jsonb),
  'items',coalesce((SELECT jsonb_agg(jsonb_build_object('reviewId',a.review_id,'voucherId',a.voucher_id,
  'class',a.restriction_class,'blocked',a.blocked,'due',a.review_due,'reason',a.reason) ORDER BY a.occurred_at DESC)
  FROM (SELECT * FROM public.production_voucher_restriction_audit x WHERE x.environment='production' AND x.brand_id='fwd'
   AND EXISTS(SELECT 1 FROM public.production_voucher_reviewers r WHERE (r.environment,r.brand_id,r.user_id,r.restriction_class)=
    (x.environment,x.brand_id,v_actor,x.restriction_class) AND r.enabled)
   ORDER BY occurred_at DESC LIMIT 100) a),'[]'::jsonb)) INTO result;
 RETURN result;
END;
$$;
REVOKE ALL ON FUNCTION public.read_production_voucher_reviews(text) FROM PUBLIC;
REVOKE ALL ON FUNCTION public.review_wallet_voucher(text,uuid,uuid,boolean,text,text,text,timestamptz) FROM PUBLIC,fwd_runtime;
GRANT CREATE ON SCHEMA public TO fwd_voucher_executor;
ALTER FUNCTION public.read_production_voucher_reviews(text) OWNER TO fwd_voucher_executor;
ALTER FUNCTION public.review_wallet_voucher(text,uuid,uuid,boolean,text,text,text,timestamptz) OWNER TO fwd_voucher_executor;
REVOKE CREATE ON SCHEMA public FROM fwd_voucher_executor;
GRANT EXECUTE ON FUNCTION public.read_production_voucher_reviews(text),public.review_wallet_voucher(text,uuid,uuid,boolean,text,text,text,timestamptz) TO fwd_voucher_review_runtime;
COMMIT;
