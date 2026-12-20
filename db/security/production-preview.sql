BEGIN;

GRANT INSERT ON public.transfer_previews
TO fwd_transfer_executor;

CREATE FUNCTION public.create_wallet_transfer_preview(
    p_session_token text,
    p_recipient uuid,
    p_currency text,
    p_amount bigint
)
RETURNS jsonb
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = pg_catalog, public, pg_temp
AS $$
DECLARE
    v_actor uuid;
    v_recipient public.users%ROWTYPE;
    v_policy public.financial_policies%ROWTYPE;
    v_tier text;
    v_rate integer;
    v_fee numeric;
    v_remainder numeric;
    v_total numeric;
    v_preview uuid;
    v_expiry timestamptz;
BEGIN
    IF p_session_token IS NULL
       OR p_session_token !~ '^[A-Za-z0-9_-]{43}$'
    THEN
        RAISE EXCEPTION 'unauthenticated'
            USING ERRCODE='28000';
    END IF;

    IF p_amount IS NULL OR p_amount <= 0
       OR p_currency IS NULL
       OR p_currency NOT IN ('USD','EUR')
       OR p_recipient IS NULL
    THEN
        RAISE EXCEPTION 'invalid_transfer'
            USING ERRCODE='22023';
    END IF;

    SELECT user_id INTO v_actor
    FROM public.sessions
    WHERE environment='production'
      AND brand_id='fwd'
      AND digest=sha256(
          convert_to(p_session_token,'UTF8')
      )
      AND expires_at > clock_timestamp();

    IF NOT FOUND THEN
        RAISE EXCEPTION 'unauthenticated'
            USING ERRCODE='28000';
    END IF;

    IF v_actor=p_recipient THEN
        RAISE EXCEPTION 'invalid_transfer'
            USING ERRCODE='22023';
    END IF;

    SELECT fp.* INTO v_policy
    FROM public.active_financial_policies ap
    JOIN public.financial_policies fp
      USING (environment,brand_id,version)
    WHERE ap.environment='production'
      AND ap.brand_id='fwd'
    FOR SHARE OF ap;

    IF NOT FOUND THEN
        RAISE EXCEPTION 'policy_unavailable'
            USING ERRCODE='P0001';
    END IF;

    PERFORM user_id
    FROM public.wallets
    WHERE environment='production'
      AND brand_id='fwd'
      AND user_id IN (v_actor,p_recipient)
    ORDER BY user_id
    FOR SHARE;

    IF (
        SELECT count(*)
        FROM public.wallets
        WHERE environment='production'
          AND brand_id='fwd'
          AND user_id IN (v_actor,p_recipient)
          AND enabled AND NOT admin_risk_blocked
    ) <> 2 THEN
        RAISE EXCEPTION 'not_found'
            USING ERRCODE='P0001';
    END IF;

    SELECT *
    INTO STRICT v_recipient
    FROM public.users
    WHERE environment='production'
      AND brand_id='fwd'
      AND id=p_recipient;

    v_tier := public.fwd_tier(
        'production','fwd',
        v_actor,clock_timestamp()
    );

    IF v_tier IS NULL
       OR v_tier NOT IN ('standard','vip')
    THEN
        RAISE EXCEPTION 'policy_unavailable'
            USING ERRCODE='P0001';
    END IF;

    v_rate := CASE WHEN v_tier='vip'
        THEN v_policy.vip_bps
        ELSE v_policy.standard_bps
    END;

    IF v_rate IS NULL
       OR v_rate NOT BETWEEN 0 AND 10000
    THEN
        RAISE EXCEPTION 'policy_unavailable'
            USING ERRCODE='P0001';
    END IF;

    v_fee := div(
        p_amount::numeric * v_rate,10000
    );

    v_remainder := mod(
        p_amount::numeric * v_rate,10000
    );

    IF v_remainder > 5000
       OR (
           v_remainder=5000
           AND mod(v_fee,2)=1
       )
    THEN
        v_fee := v_fee+1;
    END IF;

    v_total := p_amount::numeric+v_fee;

    IF v_total > 9223372036854775807 THEN
        RAISE EXCEPTION 'invalid_transfer'
            USING ERRCODE='22023';
    END IF;

    IF NOT EXISTS (
        SELECT 1 FROM public.sessions
        WHERE environment='production'
          AND brand_id='fwd'
          AND user_id=v_actor
          AND digest=sha256(
              convert_to(p_session_token,'UTF8')
          )
          AND expires_at > clock_timestamp()
    ) THEN
        RAISE EXCEPTION 'unauthenticated'
            USING ERRCODE='28000';
    END IF;

    INSERT INTO public.transfer_previews (
        environment,brand_id,actor_id,recipient_id,
        currency,tier,principal,fee,total,net,
        policy_version,expires_at
    )
    VALUES (
        'production','fwd',v_actor,p_recipient,
        p_currency,v_tier,p_amount,
        v_fee::bigint,v_total::bigint,p_amount,
        v_policy.version,
        clock_timestamp()+interval '5 minutes'
    )
    RETURNING id,expires_at
    INTO v_preview,v_expiry;

    RETURN jsonb_build_object(
        'id',v_preview::text,
        'recipient',jsonb_build_object(
            'id',v_recipient.id::text,
            'username',v_recipient.username,
            'displayName',v_recipient.display_name
        ),
        'currency',p_currency,
        'tier',v_tier,
        'principal',
            (p_amount::numeric/1000000)
                ::numeric(19,6)::text,
        'fee',
            (v_fee/1000000)
                ::numeric(19,6)::text,
        'total',
            (v_total/1000000)
                ::numeric(19,6)::text,
        'net',
            (p_amount::numeric/1000000)
                ::numeric(19,6)::text,
        'policyVersion',v_policy.version,
        'expiresAt',v_expiry
    );
END;
$$;

REVOKE ALL ON FUNCTION
public.create_wallet_transfer_preview(
    text,uuid,text,bigint
)
FROM PUBLIC;

GRANT CREATE ON SCHEMA public
TO fwd_transfer_executor;

ALTER FUNCTION
public.create_wallet_transfer_preview(
    text,uuid,text,bigint
)
OWNER TO fwd_transfer_executor;

REVOKE CREATE ON SCHEMA public
FROM fwd_transfer_executor;

GRANT EXECUTE ON FUNCTION
public.create_wallet_transfer_preview(
    text,uuid,text,bigint
)
TO fwd_runtime;

GRANT SELECT ON
    public.users,
    public.wallets,
    public.locale_preferences,
    public.sessions,
    public.transfer_previews,
    public.transfers
TO fwd_runtime;

REVOKE INSERT,UPDATE,DELETE,TRUNCATE
ON public.sessions,
   public.transfer_previews,
   public.wallets,
   public.users,
   public.vip_grants,
   public.financial_policies,
   public.active_financial_policies
FROM fwd_runtime;

REVOKE INSERT (
    environment,brand_id,owner_id,purpose,currency
)
ON public.ledger_accounts
FROM fwd_runtime;

COMMIT;
