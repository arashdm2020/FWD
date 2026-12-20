-- Consume the registered owner's voucher into their own wallet.
-- Requires production-voucher-issue.sql and its restricted principal.
BEGIN;
GRANT SELECT ON public.voucher_offers, public.merchant_issued_vouchers TO fwd_voucher_executor;
GRANT UPDATE (state,version,owner_locked) ON public.vouchers TO fwd_voucher_executor;
GRANT SELECT,INSERT ON public.voucher_refunds TO fwd_voucher_executor;
GRANT UPDATE (journal_id) ON public.voucher_refunds TO fwd_voucher_executor;

CREATE FUNCTION public.dispose_wallet_voucher(
    p_token text,p_key text,p_action text,p_voucher uuid,p_reference text
) RETURNS jsonb LANGUAGE plpgsql SECURITY DEFINER
SET search_path = pg_catalog, public, pg_temp
AS $$
DECLARE
    actor uuid;
    now_at timestamptz;
    voucher public.vouchers%ROWTYPE;
    financial public.financial_policies%ROWTYPE;
    fingerprint bytea;
    previous_fingerprint bytea;
    outcome jsonb;
    rate integer := 0;
    fee bigint := 0;
    weighted numeric;
    whole numeric;
    remainder numeric;
    wallet_account uuid;
    control_account uuid;
    fee_account uuid;
    liability bigint;
    new_journal_id uuid;
    disposition text;
    wallet_enabled boolean;
    blocked boolean;
BEGIN
    IF p_token IS NULL OR p_token !~ '^[A-Za-z0-9_-]{43}$' THEN
        RAISE EXCEPTION 'unauthenticated' USING ERRCODE='28000';
    END IF;
    IF p_key IS NULL OR p_key !~ '^[A-Za-z0-9._-]{1,100}$'
        OR p_action IS NULL OR p_action NOT IN ('redeem','cancel','refund','freeze')
        OR p_voucher IS NULL OR p_reference IS NULL
        OR p_reference !~ '^TR-[0-9A-HJKMNP-TV-Z]{8}-[0-9A-HJKMNP-TV-Z]{3}-[0-9A-HJKMNP-TV-Z]{2}-[0-9A-HJKMNP-TV-Z]{5}$'
    THEN RAISE EXCEPTION 'invalid_voucher' USING ERRCODE='22023'; END IF;

    SELECT user_id INTO actor FROM public.sessions WHERE environment='production'
        AND brand_id='fwd' AND digest=sha256(convert_to(p_token,'UTF8')) AND expires_at>clock_timestamp();
    IF NOT FOUND THEN RAISE EXCEPTION 'unauthenticated' USING ERRCODE='28000'; END IF;
    PERFORM id FROM public.users WHERE (environment,brand_id,id)=('production','fwd',actor) FOR UPDATE;
    IF NOT FOUND THEN RAISE EXCEPTION 'unauthenticated' USING ERRCODE='28000'; END IF;
    now_at := clock_timestamp();
    IF NOT EXISTS (SELECT 1 FROM public.sessions WHERE environment='production' AND brand_id='fwd'
        AND user_id=actor AND digest=sha256(convert_to(p_token,'UTF8')) AND expires_at>now_at)
    THEN RAISE EXCEPTION 'unauthenticated' USING ERRCODE='28000'; END IF;

    fingerprint := sha256(convert_to(p_voucher::text,'UTF8'));
    SELECT r.fingerprint,r.result INTO previous_fingerprint,outcome FROM public.voucher_results r
    WHERE (r.environment,r.brand_id,r.actor_id,r.action,r.key)=('production','fwd',actor,p_action,p_key);
    IF FOUND THEN
        IF previous_fingerprint IS DISTINCT FROM fingerprint THEN
            RAISE EXCEPTION 'idempotency_conflict' USING ERRCODE='P0001';
        END IF;
        RETURN outcome;
    END IF;

    -- Protective owner freeze never requires an active fee policy or
    -- unlocked wallet. Unfreeze requires a separately verified strong factor.
    IF p_action='freeze' THEN
        SELECT * INTO voucher FROM public.vouchers
            WHERE (environment,brand_id,id,owner_id)=('production','fwd',p_voucher,actor) FOR UPDATE;
        IF NOT FOUND THEN RAISE EXCEPTION 'not_found' USING ERRCODE='P0001'; END IF;
        IF voucher.state<>'active' OR voucher.expires_at<=clock_timestamp() THEN
            RAISE EXCEPTION 'voucher_disposed' USING ERRCODE='P0001';
        END IF;
        IF NOT voucher.owner_locked THEN
            UPDATE public.vouchers SET owner_locked=true,version=version+1
                WHERE (environment,brand_id,id)=('production','fwd',p_voucher);
        END IF;
        INSERT INTO public.public_financial_references VALUES ('production','fwd',p_reference,'voucher_event')
            ON CONFLICT DO NOTHING;
        IF NOT FOUND THEN RAISE EXCEPTION 'reference_collision' USING ERRCODE='23505'; END IF;
        outcome := jsonb_build_object('reference',p_reference,'voucherId',p_voucher,'status','frozen');
        INSERT INTO public.voucher_events VALUES ('production','fwd',p_reference,p_voucher,actor,NULL,'freeze',NULL,now_at,outcome);
        INSERT INTO public.voucher_results VALUES ('production','fwd',actor,'freeze',p_key,fingerprint,outcome);
        SET CONSTRAINTS public.voucher_liability_on_voucher IMMEDIATE;
        SET CONSTRAINTS public.voucher_liability_on_voucher DEFERRED;
        RETURN outcome;
    END IF;

    SELECT fp.* INTO financial FROM public.active_financial_policies ap
    JOIN public.financial_policies fp USING (environment,brand_id,version)
    WHERE ap.environment='production' AND ap.brand_id='fwd' FOR SHARE OF ap;
    IF NOT FOUND THEN RAISE EXCEPTION 'policy_unavailable' USING ERRCODE='P0001'; END IF;
    SELECT enabled AND NOT admin_risk_blocked INTO wallet_enabled FROM public.wallets
        WHERE (environment,brand_id,user_id)=('production','fwd',actor) FOR SHARE;
    IF NOT FOUND OR (NOT wallet_enabled AND p_action<>'refund') THEN
        RAISE EXCEPTION 'voucher_restricted' USING ERRCODE='P0001';
    END IF;

    SELECT * INTO voucher FROM public.vouchers
    WHERE (environment,brand_id,id,owner_id)=('production','fwd',p_voucher,actor) FOR UPDATE;
    IF NOT FOUND THEN RAISE EXCEPTION 'not_found' USING ERRCODE='P0001'; END IF;
    blocked := voucher.owner_locked OR voucher.admin_blocked OR EXISTS (
        SELECT 1 FROM public.voucher_offers WHERE (environment,brand_id,voucher_id)=('production','fwd',p_voucher)
        AND status='open' AND deadline>clock_timestamp()
    );
    IF p_action='refund' THEN
        IF voucher.beneficiary_id<>actor THEN RAISE EXCEPTION 'not_found' USING ERRCODE='P0001'; END IF;
        IF voucher.state NOT IN ('active','expired') OR now_at<voucher.expires_at
            OR now_at>=voucher.expires_at+interval '168 hours' THEN
            RAISE EXCEPTION 'voucher_window_closed' USING ERRCODE='P0001';
        END IF;
        INSERT INTO public.voucher_refunds (environment,brand_id,voucher_id,beneficiary_id,requested_at)
            VALUES ('production','fwd',p_voucher,actor,now_at) ON CONFLICT DO NOTHING;
        IF NOT FOUND THEN RAISE EXCEPTION 'voucher_disposed' USING ERRCODE='P0001'; END IF;
        IF blocked OR NOT wallet_enabled THEN
            IF voucher.state='active' THEN
                UPDATE public.vouchers SET state='expired',version=version+1
                    WHERE (environment,brand_id,id)=('production','fwd',p_voucher);
            END IF;
            INSERT INTO public.public_financial_references VALUES ('production','fwd',p_reference,'voucher_event')
                ON CONFLICT DO NOTHING;
            IF NOT FOUND THEN RAISE EXCEPTION 'reference_collision' USING ERRCODE='23505'; END IF;
            outcome := jsonb_build_object('reference',p_reference,'voucherId',p_voucher,'status','pending_review');
            INSERT INTO public.voucher_events VALUES ('production','fwd',p_reference,p_voucher,actor,NULL,'refund',NULL,now_at,outcome);
            INSERT INTO public.voucher_results VALUES ('production','fwd',actor,'refund',p_key,fingerprint,outcome);
            SET CONSTRAINTS public.voucher_liability_on_voucher IMMEDIATE;
            SET CONSTRAINTS public.voucher_liability_on_voucher DEFERRED;
            RETURN outcome;
        END IF;
        disposition := 'refunded';
    ELSE
        IF voucher.state<>'active' OR voucher.expires_at<=clock_timestamp() THEN
            RAISE EXCEPTION 'voucher_disposed' USING ERRCODE='P0001';
        END IF;
        IF blocked THEN RAISE EXCEPTION 'voucher_restricted' USING ERRCODE='P0001'; END IF;
    END IF;
    IF p_action='cancel' THEN
        IF voucher.issuer_id<>actor OR voucher.transfer_count<>0 OR EXISTS (
            SELECT 1 FROM public.merchant_issued_vouchers WHERE (environment,brand_id,voucher_id)=('production','fwd',voucher.root_id)
        ) THEN RAISE EXCEPTION 'voucher_restricted' USING ERRCODE='P0001'; END IF;
        disposition := 'cancelled';
    ELSIF p_action='redeem' THEN
        disposition := 'redeemed';
        IF voucher.transfer_count>0 THEN
            -- Exact half-even arithmetic, matching Go charge().
            rate := CASE WHEN public.fwd_tier('production','fwd',actor,now_at)='vip'
                THEN financial.vip_bps ELSE financial.standard_bps END;
            weighted := voucher.amount::numeric*rate;
            whole := div(weighted,10000);
            remainder := mod(weighted,10000);
            fee := (whole+CASE WHEN remainder>5000 OR (remainder=5000 AND mod(whole,2)=1) THEN 1 ELSE 0 END)::bigint;
        END IF;
    END IF;
    IF fee>=voucher.amount THEN RAISE EXCEPTION 'policy_unavailable' USING ERRCODE='P0001'; END IF;

    PERFORM id FROM public.ledger_accounts WHERE environment='production' AND brand_id='fwd'
        AND currency=voucher.currency AND service_id IS NULL
        AND ((purpose='wallet' AND owner_id=actor) OR (purpose IN ('voucher','fee') AND owner_id IS NULL))
        ORDER BY id FOR UPDATE;
    SELECT id INTO wallet_account FROM public.ledger_accounts WHERE environment='production' AND brand_id='fwd'
        AND currency=voucher.currency AND service_id IS NULL AND purpose='wallet' AND owner_id=actor;
    SELECT id,balance INTO control_account,liability FROM public.ledger_accounts WHERE environment='production' AND brand_id='fwd'
        AND currency=voucher.currency AND service_id IS NULL AND purpose='voucher' AND owner_id IS NULL;
    SELECT id INTO fee_account FROM public.ledger_accounts WHERE environment='production' AND brand_id='fwd'
        AND currency=voucher.currency AND service_id IS NULL AND purpose='fee' AND owner_id IS NULL;
    IF wallet_account IS NULL OR control_account IS NULL OR fee_account IS NULL OR liability<voucher.amount THEN
        RAISE EXCEPTION 'policy_unavailable' USING ERRCODE='P0001';
    END IF;

    UPDATE public.vouchers SET state=disposition,version=version+1
        WHERE (environment,brand_id,id)=('production','fwd',p_voucher);
    INSERT INTO public.public_financial_references VALUES ('production','fwd',p_reference,'journal') ON CONFLICT DO NOTHING;
    IF NOT FOUND THEN RAISE EXCEPTION 'reference_collision' USING ERRCODE='23505'; END IF;
    INSERT INTO public.journals (environment,brand_id,kind,reference)
        VALUES ('production','fwd','voucher',p_reference) RETURNING id INTO new_journal_id;
    INSERT INTO public.ledger_entries VALUES
        ('production','fwd',new_journal_id,1,control_account,voucher.currency,'debit',voucher.amount),
        ('production','fwd',new_journal_id,2,wallet_account,voucher.currency,'credit',voucher.amount-fee);
    IF fee>0 THEN
        INSERT INTO public.ledger_entries VALUES ('production','fwd',new_journal_id,3,fee_account,voucher.currency,'credit',fee);
    END IF;
    UPDATE public.journals SET posted=true WHERE (environment,brand_id,id)=('production','fwd',new_journal_id);

    IF p_action='refund' THEN
        UPDATE public.voucher_refunds SET journal_id=new_journal_id
            WHERE (environment,brand_id,voucher_id)=('production','fwd',p_voucher);
    END IF;
    outcome := jsonb_build_object('reference',p_reference,'voucherId',p_voucher,'status',disposition,
        'fee',(fee::numeric/1000000)::numeric(25,6)::text,
        'net',((voucher.amount-fee)::numeric/1000000)::numeric(25,6)::text);
    INSERT INTO public.voucher_events VALUES ('production','fwd',p_reference,p_voucher,actor,NULL,p_action,
        new_journal_id,now_at,outcome||jsonb_build_object('financialPolicyVersion',financial.version));
    INSERT INTO public.voucher_results VALUES ('production','fwd',actor,p_action,p_key,fingerprint,outcome);
    INSERT INTO public.financial_outbox (environment,brand_id,journal_id,event_type,payload)
        VALUES ('production','fwd',new_journal_id,'voucher.'||p_action,outcome);
    SET CONSTRAINTS public.voucher_liability_on_voucher, public.voucher_liability_on_control, public.journal_commit_guard IMMEDIATE;
    SET CONSTRAINTS public.voucher_liability_on_voucher, public.voucher_liability_on_control, public.journal_commit_guard DEFERRED;
    RETURN outcome;
END;
$$;
REVOKE ALL ON FUNCTION public.dispose_wallet_voucher(text,text,text,uuid,text) FROM PUBLIC;
GRANT CREATE ON SCHEMA public TO fwd_voucher_executor;
ALTER FUNCTION public.dispose_wallet_voucher(text,text,text,uuid,text) OWNER TO fwd_voucher_executor;
REVOKE CREATE ON SCHEMA public FROM fwd_voucher_executor;
GRANT EXECUTE ON FUNCTION public.dispose_wallet_voucher(text,text,text,uuid,text) TO fwd_runtime;
COMMIT;
