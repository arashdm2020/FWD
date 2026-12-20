-- Restricted expiry classification. This function never posts a financial
-- journal or releases a pending refund. External voucher reservation routes
-- must integrate their protective holds before this worker is activated.
BEGIN;
CREATE ROLE fwd_voucher_expiry_worker NOLOGIN NOINHERIT;
GRANT USAGE ON SCHEMA public TO fwd_voucher_expiry_worker;

CREATE FUNCTION public.expire_next_wallet_voucher()
RETURNS jsonb LANGUAGE plpgsql SECURITY DEFINER
SET search_path=pg_catalog,public,pg_temp
AS $$
DECLARE
    v public.vouchers%ROWTYPE;
    now_at timestamptz := clock_timestamp();
    next_state text;
    reference text;
    outcome jsonb;
    raw text;
BEGIN
    SELECT candidate.* INTO v FROM public.vouchers candidate
    WHERE candidate.environment='production' AND candidate.brand_id='fwd'
      AND candidate.expires_at<=now_at
      AND (candidate.state='active' OR
        (candidate.state='expired' AND candidate.expires_at+interval '168 hours'<=now_at
          AND NOT EXISTS (SELECT 1 FROM public.voucher_refunds r
            WHERE (r.environment,r.brand_id,r.voucher_id)=(candidate.environment,candidate.brand_id,candidate.id))))
      AND NOT EXISTS (SELECT 1 FROM public.voucher_offers o
        WHERE (o.environment,o.brand_id,o.voucher_id)=(candidate.environment,candidate.brand_id,candidate.id)
          AND o.status='open' AND o.deadline>now_at)
    ORDER BY candidate.expires_at,candidate.id LIMIT 1 FOR UPDATE OF candidate SKIP LOCKED;
    IF NOT FOUND THEN RETURN NULL; END IF;
    -- The voucher row lock serializes classification against refunds and
    -- financial commands. A timely request keeps the liability in expired.
    IF v.expires_at+interval '168 hours'<=now_at AND NOT EXISTS (
        SELECT 1 FROM public.voucher_refunds r WHERE (r.environment,r.brand_id,r.voucher_id)=('production','fwd',v.id)
    ) THEN next_state := 'unclaimed';
    ELSIF v.state='active' THEN next_state := 'expired';
    ELSE RETURN NULL;
    END IF;
    -- UUID-derived reference uses only the intersection of hex and the
    -- public reference alphabet. The unique registry fails closed.
    raw := upper(replace(gen_random_uuid()::text,'-',''));
    reference := 'TR-'||substr(raw,1,8)||'-'||substr(raw,9,3)||'-'||substr(raw,12,2)||'-'||substr(raw,14,5);
    INSERT INTO public.public_financial_references VALUES ('production','fwd',reference,'voucher_event')
        ON CONFLICT DO NOTHING;
    IF NOT FOUND THEN RAISE EXCEPTION 'reference_collision' USING ERRCODE='23505'; END IF;
    UPDATE public.vouchers SET state=next_state,version=version+1
        WHERE (environment,brand_id,id)=('production','fwd',v.id);
    outcome := jsonb_build_object('reference',reference,'voucherId',v.id,'status',next_state,
        'beneficiaryId',v.beneficiary_id,'expiresAt',v.expires_at,
        'refundDeadline',v.expires_at+interval '168 hours');
    INSERT INTO public.voucher_events VALUES ('production','fwd',reference,v.id,v.beneficiary_id,NULL,
        next_state,NULL,now_at,outcome);
    SET CONSTRAINTS public.voucher_liability_on_voucher IMMEDIATE;
    SET CONSTRAINTS public.voucher_liability_on_voucher DEFERRED;
    RETURN outcome;
END;
$$;
REVOKE ALL ON FUNCTION public.expire_next_wallet_voucher() FROM PUBLIC,fwd_runtime;
GRANT CREATE ON SCHEMA public TO fwd_voucher_executor;
ALTER FUNCTION public.expire_next_wallet_voucher() OWNER TO fwd_voucher_executor;
REVOKE CREATE ON SCHEMA public FROM fwd_voucher_executor;
GRANT EXECUTE ON FUNCTION public.expire_next_wallet_voucher() TO fwd_voucher_expiry_worker;
COMMIT;
