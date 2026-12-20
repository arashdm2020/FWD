-- Atomic replacement of an owned voucher by 2–10 funded children.
BEGIN;
GRANT SELECT ON public.voucher_events TO fwd_voucher_executor;
CREATE FUNCTION public.split_wallet_voucher(
    p_token text,p_key text,p_voucher uuid,p_weights integer[],p_material jsonb,p_reference text
) RETURNS jsonb LANGUAGE plpgsql SECURITY DEFINER
SET search_path=pg_catalog,public,pg_temp
AS $$
DECLARE
    actor uuid;
    now_at timestamptz;
    voucher public.vouchers%ROWTYPE;
    root uuid;
    prices public.voucher_policies%ROWTYPE;
    fingerprint bytea;
    previous_fingerprint bytea;
    outcome jsonb;
    output_count integer;
    weight_total numeric;
    weighted_fee numeric;
    fee_num numeric;
    fee_den numeric;
    fee_whole numeric;
    fee_remainder numeric;
    fee bigint;
    net bigint;
    amounts bigint[];
    item jsonb;
    child uuid;
    child_ids jsonb := '[]'::jsonb;
    i integer;
    child_digest bytea;
    child_envelope bytea;
    child_version integer;
    child_masked text;
    local_day timestamp;
    control_account uuid;
    fee_account uuid;
    new_journal_id uuid;
BEGIN
    IF p_token IS NULL OR p_token !~ '^[A-Za-z0-9_-]{43}$' THEN
        RAISE EXCEPTION 'unauthenticated' USING ERRCODE='28000';
    END IF;
    output_count := cardinality(p_weights);
    IF p_key IS NULL OR p_key !~ '^[A-Za-z0-9._-]{1,100}$' OR p_voucher IS NULL
        OR p_weights IS NULL OR array_ndims(p_weights)<>1 OR output_count NOT BETWEEN 2 AND 10
        OR EXISTS (SELECT 1 FROM unnest(p_weights) w WHERE w IS NULL OR w NOT BETWEEN 1 AND 1000000)
        OR p_material IS NULL OR jsonb_typeof(p_material)<>'array'
        OR jsonb_array_length(p_material)<>output_count
        OR p_reference IS NULL OR p_reference !~ '^TR-[0-9A-HJKMNP-TV-Z]{8}-[0-9A-HJKMNP-TV-Z]{3}-[0-9A-HJKMNP-TV-Z]{2}-[0-9A-HJKMNP-TV-Z]{5}$'
    THEN RAISE EXCEPTION 'invalid_voucher' USING ERRCODE='22023'; END IF;
    SELECT user_id INTO actor FROM public.sessions WHERE environment='production' AND brand_id='fwd'
        AND digest=sha256(convert_to(p_token,'UTF8')) AND expires_at>clock_timestamp();
    IF NOT FOUND THEN RAISE EXCEPTION 'unauthenticated' USING ERRCODE='28000'; END IF;
    PERFORM id FROM public.users WHERE (environment,brand_id,id)=('production','fwd',actor) FOR UPDATE;
    IF NOT FOUND THEN RAISE EXCEPTION 'unauthenticated' USING ERRCODE='28000'; END IF;
    now_at := clock_timestamp();
    IF NOT EXISTS (SELECT 1 FROM public.sessions WHERE environment='production' AND brand_id='fwd'
        AND user_id=actor AND digest=sha256(convert_to(p_token,'UTF8')) AND expires_at>now_at)
    THEN RAISE EXCEPTION 'unauthenticated' USING ERRCODE='28000'; END IF;
    fingerprint := sha256(convert_to(jsonb_build_array(p_voucher,p_weights)::text,'UTF8'));
    SELECT r.fingerprint,r.result INTO previous_fingerprint,outcome FROM public.voucher_results r
        WHERE (r.environment,r.brand_id,r.actor_id,r.action,r.key)=('production','fwd',actor,'split',p_key);
    IF FOUND THEN
        IF previous_fingerprint IS DISTINCT FROM fingerprint THEN
            RAISE EXCEPTION 'idempotency_conflict' USING ERRCODE='P0001';
        END IF;
        RETURN outcome;
    END IF;
    PERFORM user_id FROM public.wallets WHERE (environment,brand_id,user_id)=('production','fwd',actor)
        AND enabled AND NOT admin_risk_blocked FOR SHARE;
    IF NOT FOUND THEN RAISE EXCEPTION 'voucher_restricted' USING ERRCODE='P0001'; END IF;
    SELECT root_id INTO root FROM public.vouchers
        WHERE (environment,brand_id,id,owner_id)=('production','fwd',p_voucher,actor);
    IF NOT FOUND THEN RAISE EXCEPTION 'not_found' USING ERRCODE='P0001'; END IF;
    -- Serialize the root's descendant limit before locking an individual child.
    PERFORM id FROM public.vouchers WHERE (environment,brand_id,id)=('production','fwd',root) FOR UPDATE;
    SELECT * INTO voucher FROM public.vouchers
        WHERE (environment,brand_id,id,owner_id)=('production','fwd',p_voucher,actor) FOR UPDATE;
    IF NOT FOUND THEN RAISE EXCEPTION 'not_found' USING ERRCODE='P0001'; END IF;
    IF voucher.state<>'active' OR voucher.expires_at<=clock_timestamp() THEN
        RAISE EXCEPTION 'voucher_disposed' USING ERRCODE='P0001';
    END IF;
    IF voucher.owner_locked OR voucher.admin_blocked OR EXISTS (
        SELECT 1 FROM public.voucher_offers WHERE (environment,brand_id,voucher_id)=('production','fwd',p_voucher)
        AND status='open' AND deadline>clock_timestamp()
    ) THEN RAISE EXCEPTION 'voucher_restricted' USING ERRCODE='P0001'; END IF;
    IF voucher.depth>=10 THEN RAISE EXCEPTION 'voucher_limit' USING ERRCODE='P0001'; END IF;
    local_day := date_trunc('day',now_at AT TIME ZONE 'Europe/Istanbul');
    IF (SELECT count(*) FROM public.vouchers c JOIN public.vouchers par
        ON (c.environment,c.brand_id,c.parent_id)=(par.environment,par.brand_id,par.id)
        WHERE (c.environment,c.brand_id,c.root_id)=('production','fwd',root)
        AND c.depth=par.depth+1)+output_count>100
        OR (SELECT count(*) FROM public.voucher_events WHERE (environment,brand_id,actor_id,action)=('production','fwd',actor,'split')
        AND occurred_at>=local_day AT TIME ZONE 'Europe/Istanbul'
        AND occurred_at<(local_day+interval '1 day') AT TIME ZONE 'Europe/Istanbul')>=20
    THEN RAISE EXCEPTION 'voucher_limit' USING ERRCODE='P0001'; END IF;
    SELECT * INTO prices FROM public.voucher_policies WHERE environment='production' AND brand_id='fwd' ORDER BY version DESC LIMIT 1;
    IF NOT FOUND OR (voucher.currency='EUR' AND prices.quote_until<=now_at) THEN
        RAISE EXCEPTION 'policy_unavailable' USING ERRCODE='P0001';
    END IF;
    -- Exact rational rate min(5%, base × (5/4)^depth), then half-even rounding.
    fee_den := 10000;
    fee_num := prices.split_bps;
    FOR i IN 1..voucher.depth LOOP
        fee_den := fee_den*4;
        fee_num := fee_num*5;
    END LOOP;
    weighted_fee := voucher.amount::numeric*least(fee_num,fee_den/20);
    fee_whole := div(weighted_fee,fee_den);
    fee_remainder := mod(weighted_fee,fee_den);
    fee := (fee_whole+CASE WHEN 2*fee_remainder>fee_den OR
        (2*fee_remainder=fee_den AND mod(fee_whole,2)=1) THEN 1 ELSE 0 END)::bigint;
    net := voucher.amount-fee;
    SELECT sum(w) INTO weight_total FROM unnest(p_weights) w;
    -- Largest remainder allocation with deterministic output-order tie breaking.
    WITH allocations AS (
        SELECT ord,div(net::numeric*w,weight_total) AS base,mod(net::numeric*w,weight_total) AS remainder
        FROM unnest(p_weights) WITH ORDINALITY AS weights(w,ord)
    ), ranked AS (
        SELECT *,rank() OVER (ORDER BY remainder DESC,ord) AS priority,
            net::numeric-sum(base) OVER () AS residual FROM allocations
    )
    SELECT array_agg((base+CASE WHEN priority<=residual THEN 1 ELSE 0 END)::bigint ORDER BY ord)
        INTO amounts FROM ranked;
    IF EXISTS (SELECT 1 FROM unnest(amounts) a WHERE a<5000000) THEN
        RAISE EXCEPTION 'invalid_voucher' USING ERRCODE='22023';
    END IF;
    PERFORM id FROM public.ledger_accounts WHERE environment='production' AND brand_id='fwd'
        AND currency=voucher.currency AND service_id IS NULL AND owner_id IS NULL AND purpose IN ('voucher','fee')
        ORDER BY id FOR UPDATE;
    SELECT id INTO control_account FROM public.ledger_accounts WHERE environment='production' AND brand_id='fwd'
        AND currency=voucher.currency AND service_id IS NULL AND owner_id IS NULL AND purpose='voucher' AND balance>=voucher.amount;
    SELECT id INTO fee_account FROM public.ledger_accounts WHERE environment='production' AND brand_id='fwd'
        AND currency=voucher.currency AND service_id IS NULL AND owner_id IS NULL AND purpose='fee';
    IF control_account IS NULL OR fee_account IS NULL THEN RAISE EXCEPTION 'policy_unavailable' USING ERRCODE='P0001'; END IF;

    UPDATE public.vouchers SET state='split',version=version+1 WHERE (environment,brand_id,id)=('production','fwd',p_voucher);
    FOR i IN 1..output_count LOOP
        item := p_material->(i-1)->voucher.kind;
        child_version := (item->>'version')::integer;
        child_digest := decode(item->>'digest','base64');
        child_envelope := decode(item->>'envelope','base64');
        child_masked := item->>'masked';
        IF child_version IS NULL OR child_version<1 OR child_digest IS NULL OR octet_length(child_digest)<>32
            OR child_envelope IS NULL OR octet_length(child_envelope)<>(CASE WHEN voucher.kind='vip' THEN 117 ELSE 112 END)
            OR child_masked IS NULL OR child_masked !~ '^FWD-••••-[0-9A-HJKMNP-TV-Z]{4}$'
        THEN RAISE EXCEPTION 'invalid_voucher' USING ERRCODE='22023'; END IF;
        INSERT INTO public.vouchers (environment,brand_id,owner_id,beneficiary_id,issuer_id,root_id,parent_id,
            amount,currency,kind,expires_at,depth,transfer_count,key_version,digest,envelope,masked)
        VALUES ('production','fwd',actor,voucher.beneficiary_id,voucher.issuer_id,root,p_voucher,amounts[i],
            voucher.currency,voucher.kind,voucher.expires_at,voucher.depth+1,voucher.transfer_count,
            child_version,child_digest,child_envelope,child_masked) RETURNING id INTO child;
        child_ids := child_ids||jsonb_build_array(child);
        INSERT INTO public.voucher_notices (environment,brand_id,voucher_id,kind,due_at)
            SELECT 'production','fwd',child,n.kind,voucher.expires_at+n.lag FROM
            (VALUES ('expires_72h',interval '-72 hours'),('expires_24h',interval '-24 hours'),
            ('expired',interval '0'),('refund_48h',interval '120 hours'),('refund_6h',interval '162 hours')) n(kind,lag);
    END LOOP;
    INSERT INTO public.public_financial_references VALUES ('production','fwd',p_reference,'journal') ON CONFLICT DO NOTHING;
    IF NOT FOUND THEN RAISE EXCEPTION 'reference_collision' USING ERRCODE='23505'; END IF;
    INSERT INTO public.journals (environment,brand_id,kind,reference)
        VALUES ('production','fwd','voucher',p_reference) RETURNING id INTO new_journal_id;
    INSERT INTO public.ledger_entries VALUES
        ('production','fwd',new_journal_id,1,control_account,voucher.currency,'debit',fee),
        ('production','fwd',new_journal_id,2,fee_account,voucher.currency,'credit',fee);
    UPDATE public.journals SET posted=true WHERE (environment,brand_id,id)=('production','fwd',new_journal_id);
    outcome := jsonb_build_object('reference',p_reference,'voucherId',p_voucher,'status','split','children',child_ids,
        'fee',(fee::numeric/1000000)::numeric(25,6)::text,'net',(net::numeric/1000000)::numeric(25,6)::text);
    INSERT INTO public.voucher_events VALUES ('production','fwd',p_reference,p_voucher,actor,NULL,'split',new_journal_id,
        now_at,outcome||jsonb_build_object('voucherPolicyVersion',prices.version));
    INSERT INTO public.voucher_results VALUES ('production','fwd',actor,'split',p_key,fingerprint,outcome);
    INSERT INTO public.financial_outbox (environment,brand_id,journal_id,event_type,payload)
        VALUES ('production','fwd',new_journal_id,'voucher.split',outcome);
    SET CONSTRAINTS public.voucher_liability_on_voucher, public.voucher_liability_on_control, public.journal_commit_guard IMMEDIATE;
    SET CONSTRAINTS public.voucher_liability_on_voucher, public.voucher_liability_on_control, public.journal_commit_guard DEFERRED;
    RETURN outcome||jsonb_build_object('newlyIssued',true,'childKind',voucher.kind);
END;
$$;
REVOKE ALL ON FUNCTION public.split_wallet_voucher(text,text,uuid,integer[],jsonb,text) FROM PUBLIC;
GRANT CREATE ON SCHEMA public TO fwd_voucher_executor;
ALTER FUNCTION public.split_wallet_voucher(text,text,uuid,integer[],jsonb,text) OWNER TO fwd_voucher_executor;
REVOKE CREATE ON SCHEMA public FROM fwd_voucher_executor;
GRANT EXECUTE ON FUNCTION public.split_wallet_voucher(text,text,uuid,integer[],jsonb,text) TO fwd_runtime;
COMMIT;
