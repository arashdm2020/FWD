-- Authenticated owner-only masked inventory. Requires the voucher executor role.
BEGIN;
GRANT SELECT ON public.voucher_refunds TO fwd_voucher_executor;
CREATE FUNCTION public.list_owner_vouchers(p_token text)
RETURNS jsonb LANGUAGE plpgsql SECURITY DEFINER
SET search_path=pg_catalog,public,pg_temp
AS $$
DECLARE
    actor uuid;
    now_at timestamptz := clock_timestamp();
    outcome jsonb;
BEGIN
    IF p_token IS NULL OR p_token !~ '^[A-Za-z0-9_-]{43}$' THEN
        RAISE EXCEPTION 'unauthenticated' USING ERRCODE='28000';
    END IF;
    SELECT user_id INTO actor FROM public.sessions WHERE environment='production'
        AND brand_id='fwd' AND digest=sha256(convert_to(p_token,'UTF8')) AND expires_at>now_at;
    IF NOT FOUND THEN RAISE EXCEPTION 'unauthenticated' USING ERRCODE='28000'; END IF;

    SELECT coalesce(jsonb_agg(jsonb_build_object(
        'id',v.id,'root',v.root_id,'parent',v.parent_id,
        'amount',(v.amount::numeric/1000000)::numeric(25,6)::text,
        'currency',v.currency,'kind',v.kind,'masked',v.masked,'expiresAt',v.expires_at,
        'state',CASE
            WHEN v.state IN ('active','expired') AND NOT v.refund_pending
                 AND now_at>=v.expires_at+interval '168 hours' THEN 'unclaimed'
            WHEN v.state='active' AND now_at>=v.expires_at THEN 'expired'
            ELSE v.state END,
        'depth',v.depth,'transfers',v.transfer_count,'version',v.version,
        'locked',v.owner_locked,'restricted',v.admin_blocked,'offered',v.offered,
        'refundPending',v.refund_pending
        ) ORDER BY v.expires_at DESC,v.id),'[]'::jsonb)
    INTO outcome FROM (
        SELECT x.id,x.root_id,x.parent_id,x.amount,x.currency,x.kind,x.masked,x.expires_at,
            x.state,x.depth,x.transfer_count,x.version,x.owner_locked,x.admin_blocked,
            EXISTS (SELECT 1 FROM public.voucher_offers o
                WHERE (o.environment,o.brand_id,o.voucher_id)=(x.environment,x.brand_id,x.id)
                AND o.status='open' AND o.deadline>now_at) AS offered,
            EXISTS (SELECT 1 FROM public.voucher_refunds r
                WHERE (r.environment,r.brand_id,r.voucher_id)=(x.environment,x.brand_id,x.id)
                AND r.journal_id IS NULL) AS refund_pending
        FROM public.vouchers x WHERE (x.environment,x.brand_id,x.owner_id)=('production','fwd',actor)
        ORDER BY x.expires_at DESC,x.id LIMIT 200
    ) v;
    RETURN outcome;
END;
$$;
REVOKE ALL ON FUNCTION public.list_owner_vouchers(text) FROM PUBLIC;
GRANT CREATE ON SCHEMA public TO fwd_voucher_executor;
ALTER FUNCTION public.list_owner_vouchers(text) OWNER TO fwd_voucher_executor;
REVOKE CREATE ON SCHEMA public FROM fwd_voucher_executor;
GRANT EXECUTE ON FUNCTION public.list_owner_vouchers(text) TO fwd_runtime;
COMMIT;
