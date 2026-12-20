-- Owner/counterparty-scoped projections. Secret material is never selected.
BEGIN;
GRANT SELECT ON public.voucher_notices TO fwd_voucher_executor;
CREATE FUNCTION public.read_wallet_voucher_records(p_token text,p_view text,p_ref text)
RETURNS jsonb LANGUAGE plpgsql SECURITY DEFINER SET search_path=pg_catalog,public,pg_temp
AS $$
DECLARE actor uuid; now_at timestamptz:=clock_timestamp(); result jsonb;
BEGIN
    IF p_token IS NULL OR p_token !~ '^[A-Za-z0-9_-]{43}$' THEN RAISE EXCEPTION 'unauthenticated' USING ERRCODE='28000'; END IF;
    IF p_view IS NULL OR p_view NOT IN ('history','inbox','notices') OR
       (coalesce(p_ref,'')<>'' AND (p_view<>'history' OR p_ref !~ '^TR-[0-9A-HJKMNP-TV-Z]{8}-[0-9A-HJKMNP-TV-Z]{3}-[0-9A-HJKMNP-TV-Z]{2}-[0-9A-HJKMNP-TV-Z]{5}$'))
    THEN RAISE EXCEPTION 'invalid_voucher' USING ERRCODE='22023'; END IF;
    SELECT user_id INTO actor FROM public.sessions WHERE environment='production' AND brand_id='fwd'
       AND digest=sha256(convert_to(p_token,'UTF8')) AND expires_at>now_at;
    IF NOT FOUND THEN RAISE EXCEPTION 'unauthenticated' USING ERRCODE='28000'; END IF;
    IF p_view='history' THEN
        SELECT jsonb_agg(item ORDER BY occurred_at DESC,reference) INTO result FROM (
            SELECT occurred_at,reference,
              -- Reconstruct the public receipt using an allowlist rather than
              -- exposing internal audit evidence or other parties' attributes.
              jsonb_strip_nulls(jsonb_build_object('reference',reference,'voucherId',voucher_id,'action',action,
              'at',occurred_at,'relatedId',detail->'relatedId','children',detail->'children','fee',detail->'fee',
              'net',detail->'net','source',detail->'source','savings',detail->'savings','status',detail->'status')) AS item
            FROM public.voucher_events WHERE environment='production' AND brand_id='fwd' AND actor IN (actor_id,counterparty_id)
                AND action<>'reveal' AND (coalesce(p_ref,'')='' OR reference=p_ref)
            ORDER BY occurred_at DESC,reference LIMIT 100
        ) history;
    ELSIF p_view='notices' THEN
        SELECT jsonb_agg(item ORDER BY due_at DESC,voucher_id) INTO result FROM (
            SELECT n.due_at,n.voucher_id,jsonb_build_object('voucherId',n.voucher_id,'kind',n.kind,'dueAt',n.due_at) AS item
            FROM public.voucher_notices n WHERE (n.environment,n.brand_id,n.recipient_id)=('production','fwd',actor)
              AND n.processed_at IS NOT NULL ORDER BY n.due_at DESC,n.voucher_id LIMIT 50
        ) notices;
    ELSE
        SELECT jsonb_agg(item ORDER BY deadline DESC,id) INTO result FROM (
            SELECT o.id,o.deadline,jsonb_build_object('id',o.id,'voucherId',o.voucher_id,'category','offer',
              'status',CASE WHEN o.status='open' AND o.deadline<=now_at THEN 'expired' ELSE o.status END,
              'direction',CASE WHEN o.recipient_id=actor THEN 'incoming' ELSE 'outgoing' END,
              'party',jsonb_build_object('id',u.id,'username',u.username,'displayName',u.display_name),
              'deadline',o.deadline,'net',p.terms->>'net','currency',p.terms->>'currency') AS item
            FROM public.voucher_offers o JOIN public.vouchers v ON (o.environment,o.brand_id,o.voucher_id)=(v.environment,v.brand_id,v.id)
            JOIN public.voucher_previews p ON (o.environment,o.brand_id,o.preview_id)=(p.environment,p.brand_id,p.id)
            JOIN public.users u ON (o.environment,o.brand_id,CASE WHEN o.recipient_id=actor THEN v.owner_id ELSE o.recipient_id END)=(u.environment,u.brand_id,u.id)
            WHERE o.environment='production' AND o.brand_id='fwd' AND actor IN (o.recipient_id,v.owner_id)
            UNION ALL
            SELECT c.id,v.expires_at,jsonb_strip_nulls(jsonb_build_object('id',c.id,'category','claim',
              'voucherId',CASE WHEN v.owner_id=actor THEN v.id END,
              'status',CASE WHEN c.status='pending' AND (v.expires_at<=now_at OR v.state<>'active') THEN 'closed' ELSE c.status END,
              'direction',CASE WHEN v.owner_id=actor THEN 'incoming' ELSE 'outgoing' END,
              'party',CASE WHEN v.owner_id=actor THEN jsonb_build_object('id',u.id,'username',u.username,'displayName',u.display_name) END,
              'deadline',v.expires_at)) AS item
            FROM public.voucher_claims c JOIN public.vouchers v ON (c.environment,c.brand_id,c.voucher_id)=(v.environment,v.brand_id,v.id)
            JOIN public.users u ON (c.environment,c.brand_id,c.claimant_id)=(u.environment,u.brand_id,u.id)
            WHERE c.environment='production' AND c.brand_id='fwd' AND actor IN (c.claimant_id,v.owner_id)
            ORDER BY deadline DESC,id LIMIT 100
        ) inbox;
    END IF;
    RETURN coalesce(result,'[]'::jsonb);
END;
$$;
REVOKE ALL ON FUNCTION public.read_wallet_voucher_records(text,text,text) FROM PUBLIC;
GRANT CREATE ON SCHEMA public TO fwd_voucher_executor;
ALTER FUNCTION public.read_wallet_voucher_records(text,text,text) OWNER TO fwd_voucher_executor;
REVOKE CREATE ON SCHEMA public FROM fwd_voucher_executor;
GRANT EXECUTE ON FUNCTION public.read_wallet_voucher_records(text,text,text) TO fwd_runtime;
-- Persist a due in-app notice. This is not a Telegram delivery receipt.
GRANT UPDATE (processed_at,recipient_id) ON public.voucher_notices TO fwd_voucher_executor;
CREATE FUNCTION public.process_next_wallet_voucher_notice()
RETURNS jsonb LANGUAGE plpgsql SECURITY DEFINER SET search_path=pg_catalog,public,pg_temp
AS $$
DECLARE
    item record;
    recipient uuid;
    now_at timestamptz:=clock_timestamp();
BEGIN
    SELECT n.voucher_id,n.kind,n.due_at,v.state,v.owner_id,v.beneficiary_id,v.expires_at INTO item
      FROM public.voucher_notices n JOIN public.vouchers v
        ON (n.environment,n.brand_id,n.voucher_id)=(v.environment,v.brand_id,v.id)
      WHERE n.environment='production' AND n.brand_id='fwd' AND n.processed_at IS NULL AND n.due_at<=now_at
      ORDER BY n.due_at,n.voucher_id,n.kind LIMIT 1 FOR UPDATE OF v SKIP LOCKED;
    IF NOT FOUND THEN RETURN NULL; END IF;
    IF item.kind IN ('expires_72h','expires_24h') AND item.state='active' AND now_at<item.expires_at THEN recipient:=item.owner_id;
    ELSIF item.kind='expired' AND item.state IN ('active','expired','unclaimed') THEN recipient:=item.beneficiary_id;
    ELSIF item.kind IN ('refund_48h','refund_6h') AND item.state IN ('active','expired')
        AND now_at<item.expires_at+interval '168 hours'
        AND NOT EXISTS (SELECT 1 FROM public.voucher_refunds WHERE (environment,brand_id,voucher_id)=('production','fwd',item.voucher_id))
    THEN recipient:=item.beneficiary_id;
    END IF;
    UPDATE public.voucher_notices SET processed_at=now_at,recipient_id=recipient
      WHERE (environment,brand_id,voucher_id,kind)=('production','fwd',item.voucher_id,item.kind) AND processed_at IS NULL;
    IF NOT FOUND THEN RETURN NULL; END IF;
    RETURN jsonb_build_object('voucherId',item.voucher_id,'kind',item.kind,'dueAt',item.due_at,'visible',recipient IS NOT NULL);
END;
$$;
REVOKE ALL ON FUNCTION public.process_next_wallet_voucher_notice() FROM PUBLIC,fwd_runtime;
GRANT CREATE ON SCHEMA public TO fwd_voucher_executor;
ALTER FUNCTION public.process_next_wallet_voucher_notice() OWNER TO fwd_voucher_executor;
REVOKE CREATE ON SCHEMA public FROM fwd_voucher_executor;
GRANT EXECUTE ON FUNCTION public.process_next_wallet_voucher_notice() TO fwd_voucher_expiry_worker;
COMMIT;
