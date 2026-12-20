-- Production wallet-funded voucher issuance. Apply after voucher-runtime-boundary.sql.
-- Runtime has only EXECUTE. The issuer is always derived from an authenticated session.
BEGIN;

GRANT SELECT ON public.sessions, public.users, public.wallets, public.vip_grants,
    public.financial_policies, public.active_financial_policies, public.voucher_policies,
    public.usage_buckets, public.ledger_accounts, public.journals, public.ledger_entries,
    public.vouchers, public.voucher_results, public.public_financial_references
TO fwd_voucher_executor;
GRANT UPDATE (id) ON public.users TO fwd_voucher_executor;
GRANT UPDATE (enabled) ON public.wallets TO fwd_voucher_executor;
GRANT UPDATE (version) ON public.active_financial_policies TO fwd_voucher_executor;
-- Row locking requires a column UPDATE privilege. No balance UPDATE is granted.
GRANT UPDATE (reserved) ON public.ledger_accounts TO fwd_voucher_executor;
GRANT INSERT ON public.usage_buckets TO fwd_voucher_executor;
GRANT UPDATE (consumed) ON public.usage_buckets TO fwd_voucher_executor;
GRANT INSERT ON public.vouchers, public.voucher_results, public.voucher_events,
    public.voucher_notices, public.financial_outbox, public.public_financial_references,
    public.ledger_entries TO fwd_voucher_executor;
GRANT INSERT (environment,brand_id,kind,reference) ON public.journals TO fwd_voucher_executor;
GRANT UPDATE (posted) ON public.journals TO fwd_voucher_executor;

CREATE FUNCTION public.issue_wallet_voucher(
    p_token text, p_key text, p_currency text, p_amount bigint, p_kind text,
    p_days integer, p_key_version integer, p_digest bytea, p_envelope bytea,
    p_masked text, p_reference text
) RETURNS jsonb
LANGUAGE plpgsql SECURITY DEFINER
SET search_path = pg_catalog, public, pg_temp
AS $$
DECLARE
    actor uuid;
    now_at timestamptz;
    expires timestamptz;
    wallet public.wallets%ROWTYPE;
    prices public.voucher_policies%ROWTYPE;
    financial public.financial_policies%ROWTYPE;
    fingerprint bytea;
    previous_fingerprint bytea;
    outcome jsonb;
    dollars numeric;
    bucket_month date;
    wallet_account uuid;
    control_account uuid;
    available bigint;
    new_voucher_id uuid := gen_random_uuid();
    new_journal_id uuid;
BEGIN
    IF p_token IS NULL OR p_token !~ '^[A-Za-z0-9_-]{43}$' THEN
        RAISE EXCEPTION 'unauthenticated' USING ERRCODE='28000';
    END IF;
    IF p_key IS NULL OR p_key !~ '^[A-Za-z0-9._-]{1,100}$'
       OR p_currency IS NULL OR p_currency NOT IN ('USD','EUR')
       OR p_amount IS NULL OR p_amount < 5000000
       OR p_kind IS NULL OR p_kind NOT IN ('standard','vip')
       OR p_days IS NULL OR p_days NOT BETWEEN 1 AND 184
       OR (p_kind='standard' AND p_days<>30)
       OR p_key_version IS NULL OR p_key_version<1
       OR p_digest IS NULL OR octet_length(p_digest)<>32
       OR p_envelope IS NULL OR octet_length(p_envelope)<>(CASE WHEN p_kind='vip' THEN 117 ELSE 112 END)
       OR p_masked IS NULL OR p_masked !~ '^FWD-••••-[0-9A-HJKMNP-TV-Z]{4}$'
       OR p_reference IS NULL OR p_reference !~ '^TR-[0-9A-HJKMNP-TV-Z]{8}-[0-9A-HJKMNP-TV-Z]{3}-[0-9A-HJKMNP-TV-Z]{2}-[0-9A-HJKMNP-TV-Z]{5}$'
    THEN
        RAISE EXCEPTION 'invalid_voucher' USING ERRCODE='22023';
    END IF;

    SELECT user_id INTO actor FROM public.sessions
    WHERE environment='production' AND brand_id='fwd'
      AND digest=sha256(convert_to(p_token,'UTF8'))
      AND expires_at>clock_timestamp();
    IF NOT FOUND THEN
        RAISE EXCEPTION 'unauthenticated' USING ERRCODE='28000';
    END IF;
    -- Same actor lock as the production wallet transfer executor.
    PERFORM id FROM public.users
    WHERE (environment,brand_id,id)=('production','fwd',actor) FOR UPDATE;
    IF NOT FOUND THEN
        RAISE EXCEPTION 'unauthenticated' USING ERRCODE='28000';
    END IF;
    now_at := clock_timestamp();
    IF NOT EXISTS (SELECT 1 FROM public.sessions WHERE environment='production'
        AND brand_id='fwd' AND user_id=actor AND digest=sha256(convert_to(p_token,'UTF8'))
        AND expires_at>now_at) THEN
        RAISE EXCEPTION 'unauthenticated' USING ERRCODE='28000';
    END IF;

    fingerprint := sha256(convert_to(jsonb_build_array(p_currency,p_amount,p_kind,p_days)::text,'UTF8'));
    SELECT r.fingerprint,r.result INTO previous_fingerprint,outcome
    FROM public.voucher_results r
    WHERE (r.environment,r.brand_id,r.actor_id,r.action,r.key)=('production','fwd',actor,'issue',p_key);
    IF FOUND THEN
        IF previous_fingerprint IS DISTINCT FROM fingerprint THEN
            RAISE EXCEPTION 'idempotency_conflict' USING ERRCODE='P0001';
        END IF;
        RETURN outcome;
    END IF;

    SELECT fp.* INTO financial FROM public.active_financial_policies ap
    JOIN public.financial_policies fp USING (environment,brand_id,version)
    WHERE ap.environment='production' AND ap.brand_id='fwd' FOR SHARE OF ap;
    IF NOT FOUND THEN
        RAISE EXCEPTION 'policy_unavailable' USING ERRCODE='P0001';
    END IF;
    SELECT * INTO wallet FROM public.wallets
    WHERE (environment,brand_id,user_id)=('production','fwd',actor) AND enabled AND NOT admin_risk_blocked FOR SHARE;
    IF NOT FOUND THEN
        RAISE EXCEPTION 'voucher_restricted' USING ERRCODE='P0001';
    END IF;
    IF p_kind='vip' AND (NOT wallet.vip_issue_allowed OR public.fwd_tier('production','fwd',actor,now_at)<>'vip') THEN
        RAISE EXCEPTION 'voucher_restricted' USING ERRCODE='P0001';
    END IF;
    -- UTC calendar days and six calendar months match the Go lifecycle.
    expires := ((now_at AT TIME ZONE 'UTC') + make_interval(days=>p_days)) AT TIME ZONE 'UTC';
    IF expires > (((now_at AT TIME ZONE 'UTC') + interval '6 months') AT TIME ZONE 'UTC') THEN
        RAISE EXCEPTION 'invalid_voucher' USING ERRCODE='22023';
    END IF;
    SELECT * INTO prices FROM public.voucher_policies
    WHERE environment='production' AND brand_id='fwd' ORDER BY version DESC LIMIT 1;
    IF NOT FOUND OR (p_currency='EUR' AND prices.quote_until<=now_at) THEN
        RAISE EXCEPTION 'policy_unavailable' USING ERRCODE='P0001';
    END IF;
    dollars := CASE WHEN p_currency='USD' THEN p_amount::numeric
        ELSE ceil(p_amount::numeric*prices.eur_per_usd_den/prices.eur_per_usd_num) END;
    IF dollars>9223372036854775807 OR
       (wallet.verified AND p_kind='standard' AND dollars>2000000000) THEN
        RAISE EXCEPTION 'voucher_limit' USING ERRCODE='P0001';
    END IF;

    IF NOT wallet.verified THEN
        bucket_month := date_trunc('month',now_at AT TIME ZONE 'Europe/Istanbul')::date;
        INSERT INTO public.usage_buckets (environment,brand_id,user_id,kind,month)
        VALUES ('production','fwd',actor,'issuance',bucket_month) ON CONFLICT DO NOTHING;
        UPDATE public.usage_buckets b SET consumed=(b.consumed::numeric+dollars)::bigint
        WHERE (b.environment,b.brand_id,b.user_id,b.kind,b.month)=('production','fwd',actor,'issuance',bucket_month)
          AND b.consumed::numeric+b.reserved+dollars<=financial.issuance_unverified;
        IF NOT FOUND THEN
            RAISE EXCEPTION 'voucher_limit' USING ERRCODE='P0001';
        END IF;
    END IF;
    -- Lock accounts in UUID order, including the shared liability account.
    PERFORM id FROM public.ledger_accounts
    WHERE environment='production' AND brand_id='fwd' AND currency=p_currency
      AND service_id IS NULL AND ((purpose='wallet' AND owner_id=actor)
          OR (purpose='voucher' AND owner_id IS NULL)) ORDER BY id FOR UPDATE;
    SELECT id,balance-reserved INTO wallet_account,available FROM public.ledger_accounts
    WHERE environment='production' AND brand_id='fwd' AND currency=p_currency
      AND service_id IS NULL AND purpose='wallet' AND owner_id=actor;
    IF NOT FOUND THEN
        RAISE EXCEPTION 'policy_unavailable' USING ERRCODE='P0001';
    END IF;
    SELECT id INTO control_account FROM public.ledger_accounts
    WHERE environment='production' AND brand_id='fwd' AND currency=p_currency
      AND service_id IS NULL AND purpose='voucher' AND owner_id IS NULL;
    IF NOT FOUND THEN
        RAISE EXCEPTION 'policy_unavailable' USING ERRCODE='P0001';
    END IF;
    IF available<p_amount THEN
        RAISE EXCEPTION 'insufficient_funds' USING ERRCODE='P0001';
    END IF;

    INSERT INTO public.vouchers (environment,brand_id,id,owner_id,beneficiary_id,issuer_id,root_id,
        amount,currency,kind,expires_at,depth,transfer_count,key_version,digest,envelope,masked)
    VALUES ('production','fwd',new_voucher_id,actor,actor,actor,new_voucher_id,
        p_amount,p_currency,p_kind,expires,0,0,p_key_version,p_digest,p_envelope,p_masked);

    INSERT INTO public.public_financial_references VALUES ('production','fwd',p_reference,'journal')
    ON CONFLICT DO NOTHING;
    IF NOT FOUND THEN
        RAISE EXCEPTION 'reference_collision' USING ERRCODE='23505';
    END IF;
    INSERT INTO public.journals (environment,brand_id,kind,reference)
    VALUES ('production','fwd','voucher',p_reference) RETURNING id INTO new_journal_id;
    INSERT INTO public.ledger_entries VALUES
        ('production','fwd',new_journal_id,1,wallet_account,p_currency,'debit',p_amount),
        ('production','fwd',new_journal_id,2,control_account,p_currency,'credit',p_amount);
    UPDATE public.journals SET posted=true WHERE (environment,brand_id,id)=('production','fwd',new_journal_id);

    outcome := jsonb_build_object('reference',p_reference,'voucherId',new_voucher_id,'status','active',
        'net',(p_amount::numeric/1000000)::numeric(25,6)::text);
    INSERT INTO public.voucher_events VALUES ('production','fwd',p_reference,new_voucher_id,actor,NULL,'issue',
        new_journal_id,now_at,outcome||jsonb_build_object('voucherPolicyVersion',prices.version,'financialPolicyVersion',financial.version));
    INSERT INTO public.voucher_results VALUES ('production','fwd',actor,'issue',p_key,fingerprint,outcome);
    INSERT INTO public.financial_outbox (environment,brand_id,journal_id,event_type,payload)
    VALUES ('production','fwd',new_journal_id,'voucher.issue',outcome);
    INSERT INTO public.voucher_notices (environment,brand_id,voucher_id,kind,due_at)
    SELECT 'production','fwd',new_voucher_id,n.kind,expires+n.lag FROM
        (VALUES ('expires_72h',interval '-72 hours'),('expires_24h',interval '-24 hours'),
        ('expired',interval '0'),('refund_48h',interval '120 hours'),('refund_6h',interval '162 hours')) n(kind,lag);

    -- Evaluate deferred financial constraints while the restricted executor
    -- still has read access to the voucher rows. The runtime never gets it.
    SET CONSTRAINTS public.voucher_liability_on_voucher, public.voucher_liability_on_control, public.journal_commit_guard IMMEDIATE;
    SET CONSTRAINTS public.voucher_liability_on_voucher, public.voucher_liability_on_control, public.journal_commit_guard DEFERRED;
    RETURN outcome||jsonb_build_object('newlyIssued',true);
END;
$$;

REVOKE ALL ON FUNCTION public.issue_wallet_voucher(text,text,text,bigint,text,integer,integer,bytea,bytea,text,text) FROM PUBLIC;
GRANT CREATE ON SCHEMA public TO fwd_voucher_executor;
ALTER FUNCTION public.issue_wallet_voucher(text,text,text,bigint,text,integer,integer,bytea,bytea,text,text)
OWNER TO fwd_voucher_executor;
REVOKE CREATE ON SCHEMA public FROM fwd_voucher_executor;
GRANT EXECUTE ON FUNCTION public.issue_wallet_voucher(text,text,text,bigint,text,integer,integer,bytea,bytea,text,text)
TO fwd_runtime;
COMMIT;
