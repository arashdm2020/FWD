-- Register a claim for an externally received code, without changing ownership
-- or refund rights. The owner must authorize a subsequent formal transfer.
BEGIN;
GRANT SELECT,INSERT ON public.voucher_claims, public.voucher_rate TO fwd_voucher_executor;
GRANT UPDATE (window_start,hits) ON public.voucher_rate TO fwd_voucher_executor;

CREATE FUNCTION public.claim_received_voucher(
    p_token text,p_key text,p_digests jsonb,p_reference text
) RETURNS jsonb LANGUAGE plpgsql SECURITY DEFINER
SET search_path=pg_catalog,public,pg_temp
AS $$
DECLARE
    actor uuid;
    now_at timestamptz;
    fingerprint bytea;
    previous_fingerprint bytea;
    outcome jsonb;
    key_version_one bytea;
    matched_id uuid;
    match_count integer;
    voucher public.vouchers%ROWTYPE;
    claim_id uuid;
BEGIN
    IF p_token IS NULL OR p_token !~ '^[A-Za-z0-9_-]{43}$' THEN
        RAISE EXCEPTION 'unauthenticated' USING ERRCODE='28000';
    END IF;
    IF p_key IS NULL OR p_key !~ '^[A-Za-z0-9._-]{1,100}$' OR p_digests IS NULL
        OR jsonb_typeof(p_digests)<>'object' OR p_reference IS NULL
        OR p_reference !~ '^TR-[0-9A-HJKMNP-TV-Z]{8}-[0-9A-HJKMNP-TV-Z]{3}-[0-9A-HJKMNP-TV-Z]{2}-[0-9A-HJKMNP-TV-Z]{5}$'
    THEN RAISE EXCEPTION 'invalid_voucher' USING ERRCODE='22023'; END IF;
    IF (SELECT count(*) FROM jsonb_each_text(p_digests)) NOT BETWEEN 1 AND 32 OR EXISTS (
        SELECT 1 FROM jsonb_each_text(p_digests) d WHERE d.key !~ '^[1-9][0-9]{0,9}$'
        OR CASE WHEN d.key ~ '^[1-9][0-9]{0,9}$' THEN d.key::numeric>2147483647 ELSE true END
        OR d.value IS NULL OR d.value !~ '^[0-9a-f]{64}$'
    ) OR NOT (p_digests ? '1') THEN
        RAISE EXCEPTION 'invalid_voucher' USING ERRCODE='22023';
    END IF;
    key_version_one := decode(p_digests->>'1','hex');
    SELECT user_id INTO actor FROM public.sessions WHERE environment='production' AND brand_id='fwd'
        AND digest=sha256(convert_to(p_token,'UTF8')) AND expires_at>clock_timestamp();
    IF NOT FOUND THEN RAISE EXCEPTION 'unauthenticated' USING ERRCODE='28000'; END IF;
    PERFORM id FROM public.users WHERE (environment,brand_id,id)=('production','fwd',actor) FOR UPDATE;
    IF NOT FOUND THEN RAISE EXCEPTION 'unauthenticated' USING ERRCODE='28000'; END IF;
    now_at := clock_timestamp();
    IF NOT EXISTS (SELECT 1 FROM public.sessions WHERE environment='production' AND brand_id='fwd'
        AND user_id=actor AND digest=sha256(convert_to(p_token,'UTF8')) AND expires_at>now_at)
    THEN RAISE EXCEPTION 'unauthenticated' USING ERRCODE='28000'; END IF;
    fingerprint := sha256(key_version_one);
    SELECT r.fingerprint,r.result INTO previous_fingerprint,outcome FROM public.voucher_results r
        WHERE (r.environment,r.brand_id,r.actor_id,r.action,r.key)=('production','fwd',actor,'claim',p_key);
    IF FOUND THEN
        IF previous_fingerprint IS DISTINCT FROM fingerprint THEN
            RAISE EXCEPTION 'idempotency_conflict' USING ERRCODE='P0001';
        END IF;
        RETURN outcome;
    END IF;
    PERFORM user_id FROM public.wallets WHERE (environment,brand_id,user_id)=('production','fwd',actor) AND enabled AND NOT admin_risk_blocked FOR SHARE;
    IF NOT FOUND THEN RAISE EXCEPTION 'voucher_restricted' USING ERRCODE='P0001'; END IF;
    -- A failed search must still consume the rate budget. Return a typed
    -- application error instead of aborting the transaction after increment.
    INSERT INTO public.voucher_rate VALUES ('production','fwd',actor,'claim',now_at,1)
    ON CONFLICT (environment,brand_id,user_id,lane) DO UPDATE SET
        window_start=CASE WHEN voucher_rate.window_start<=now_at-interval '1 minute' THEN now_at ELSE voucher_rate.window_start END,
        hits=CASE WHEN voucher_rate.window_start<=now_at-interval '1 minute' THEN 1 ELSE voucher_rate.hits+1 END
    WHERE voucher_rate.window_start<=now_at-interval '1 minute' OR voucher_rate.hits<8;
    IF NOT FOUND THEN RETURN jsonb_build_object('error','voucher_rate_limited'); END IF;
    SELECT count(*),(array_agg(v.id))[1] INTO match_count,matched_id
    FROM public.vouchers v JOIN jsonb_each_text(p_digests) d
        ON v.key_version=d.key::integer AND v.digest=decode(d.value,'hex')
    WHERE v.environment='production' AND v.brand_id='fwd';
    IF match_count<>1 THEN RETURN jsonb_build_object('error','not_found'); END IF;
    SELECT * INTO voucher FROM public.vouchers WHERE (environment,brand_id,id)=('production','fwd',matched_id) FOR UPDATE;
    IF NOT FOUND OR voucher.owner_id=actor OR voucher.state<>'active' OR voucher.expires_at<=clock_timestamp()
        OR voucher.owner_locked OR voucher.admin_blocked OR EXISTS (
            SELECT 1 FROM public.voucher_offers WHERE (environment,brand_id,voucher_id)=('production','fwd',matched_id)
            AND status='open' AND deadline>clock_timestamp()
        )
    THEN RETURN jsonb_build_object('error','not_found'); END IF;
    INSERT INTO public.voucher_claims (environment,brand_id,voucher_id,claimant_id)
        VALUES ('production','fwd',matched_id,actor) ON CONFLICT DO NOTHING RETURNING id INTO claim_id;
    IF NOT FOUND THEN RETURN jsonb_build_object('error','voucher_disposed'); END IF;
    INSERT INTO public.public_financial_references VALUES ('production','fwd',p_reference,'voucher_event') ON CONFLICT DO NOTHING;
    IF NOT FOUND THEN RAISE EXCEPTION 'reference_collision' USING ERRCODE='23505'; END IF;
    outcome := jsonb_build_object('reference',p_reference,'voucherId',matched_id,'relatedId',claim_id,'status','pending_owner');
    INSERT INTO public.voucher_events VALUES ('production','fwd',p_reference,matched_id,actor,voucher.owner_id,'claim',NULL,now_at,outcome);
    INSERT INTO public.voucher_results VALUES ('production','fwd',actor,'claim',p_key,fingerprint,outcome);
    RETURN outcome;
END;
$$;
REVOKE ALL ON FUNCTION public.claim_received_voucher(text,text,jsonb,text) FROM PUBLIC;
GRANT CREATE ON SCHEMA public TO fwd_voucher_executor;
ALTER FUNCTION public.claim_received_voucher(text,text,jsonb,text) OWNER TO fwd_voucher_executor;
REVOKE CREATE ON SCHEMA public FROM fwd_voucher_executor;
GRANT EXECUTE ON FUNCTION public.claim_received_voucher(text,text,jsonb,text) TO fwd_runtime;
COMMIT;
