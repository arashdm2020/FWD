-- Production wallet transfer execution boundary.
-- Apply only after transfer-executor.sql.
-- Not approved for operational deployment.

BEGIN;

CREATE FUNCTION public.execute_wallet_transfer(
    p_session_token text,
    p_preview_id uuid,
    p_idempotency_key text
)
RETURNS jsonb
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = pg_catalog, public, pg_temp
AS $$
DECLARE
    v_session_digest bytea;
    v_actor uuid;
    v_preview public.transfer_previews%ROWTYPE;

    v_sender uuid;
    v_recipient uuid;
    v_fee_account uuid;

    v_available bigint;
    v_journal uuid;

    v_entropy text;
    v_random bytea;
    v_index integer;
    v_bit integer;
    v_symbol integer;
    v_alphabet constant text :=
        '0123456789ABCDEFGHJKMNPQRSTVWXYZ';
    v_reference text;

    v_fingerprint bytea;
    v_saved_fingerprint bytea;
    v_result jsonb;

    v_occurred_at timestamptz;
    v_allocated boolean := false;
    v_attempt integer;
BEGIN
    IF p_session_token IS NULL
       OR p_session_token !~ '^[A-Za-z0-9_-]{43}$'
       OR p_preview_id IS NULL
       OR p_idempotency_key IS NULL
       OR p_idempotency_key !~ '^[A-Za-z0-9._-]{1,100}$'
    THEN
        RAISE EXCEPTION 'invalid_transfer'
            USING ERRCODE='22023';
    END IF;

    v_session_digest := sha256(convert_to(p_session_token,'UTF8'));

    -- Derive the actor from the authenticated session.

    SELECT user_id
    INTO v_actor
    FROM public.sessions
    WHERE environment='production'
      AND brand_id='fwd'
      AND digest=v_session_digest
      AND expires_at > clock_timestamp();

    IF NOT FOUND THEN
        RAISE EXCEPTION 'unauthenticated'
            USING ERRCODE='28000';
    END IF;

    -- Serialize confirmations for this actor.

    PERFORM id
    FROM public.users
    WHERE environment='production'
      AND brand_id='fwd'
      AND id=v_actor
    FOR UPDATE;

    IF NOT FOUND THEN
        RAISE EXCEPTION 'unauthenticated'
            USING ERRCODE='28000';
    END IF;

    v_fingerprint := sha256(
        convert_to(p_preview_id::text,'UTF8')
    );

    SELECT fingerprint,result
    INTO v_saved_fingerprint,v_result
    FROM public.operation_results
    WHERE environment='production'
      AND brand_id='fwd'
      AND actor_id=v_actor
      AND command='transfer'
      AND key=p_idempotency_key;

    IF FOUND THEN
        IF v_saved_fingerprint
           IS DISTINCT FROM v_fingerprint
        THEN
            RAISE EXCEPTION 'idempotency_conflict'
                USING ERRCODE='P0001';
        END IF;

        RETURN v_result;
    END IF;

    SELECT *
    INTO v_preview
    FROM public.transfer_previews
    WHERE environment='production'
      AND brand_id='fwd'
      AND id=p_preview_id
      AND actor_id=v_actor;

    IF NOT FOUND THEN
        RAISE EXCEPTION 'not_found'
            USING ERRCODE='P0001';
    END IF;

    IF EXISTS (
        SELECT 1
        FROM public.transfers
        WHERE environment='production'
          AND brand_id='fwd'
          AND preview_id=p_preview_id
    ) THEN
        RAISE EXCEPTION 'preview_consumed'
            USING ERRCODE='P0001';
    END IF;

    IF v_preview.expires_at <= clock_timestamp()
       OR v_preview.actor_id=v_preview.recipient_id
    THEN
        RAISE EXCEPTION 'stale_preview'
            USING ERRCODE='P0001';
    END IF;

    -- Lock policy and wallets before ledger accounts.
    -- Preserve the existing financial lock ordering.

    PERFORM version
    FROM public.active_financial_policies
    WHERE environment='production'
      AND brand_id='fwd'
    FOR SHARE;

    IF NOT FOUND THEN
        RAISE EXCEPTION 'policy_unavailable'
            USING ERRCODE='P0001';
    END IF;

    PERFORM user_id
    FROM public.wallets
    WHERE environment='production'
      AND brand_id='fwd'
      AND user_id IN (
          v_actor,v_preview.recipient_id
      )
    ORDER BY user_id
    FOR SHARE;

    -- Deterministic account locking.

    PERFORM id
    FROM public.ledger_accounts
    WHERE environment='production'
      AND brand_id='fwd'
      AND currency=v_preview.currency
      AND service_id IS NULL
      AND (
          (
              purpose='wallet'
              AND owner_id IN (
                  v_actor,v_preview.recipient_id
              )
          )
          OR (
              purpose='fee'
              AND owner_id IS NULL
          )
      )
    ORDER BY id
    FOR UPDATE;

    SELECT id,balance-reserved
    INTO STRICT v_sender,v_available
    FROM public.ledger_accounts
    WHERE environment='production'
      AND brand_id='fwd'
      AND currency=v_preview.currency
      AND purpose='wallet'
      AND owner_id=v_actor
      AND service_id IS NULL;

    SELECT id
    INTO STRICT v_recipient
    FROM public.ledger_accounts
    WHERE environment='production'
      AND brand_id='fwd'
      AND currency=v_preview.currency
      AND purpose='wallet'
      AND owner_id=v_preview.recipient_id
      AND service_id IS NULL;

    SELECT id
    INTO STRICT v_fee_account
    FROM public.ledger_accounts
    WHERE environment='production'
      AND brand_id='fwd'
      AND currency=v_preview.currency
      AND purpose='fee'
      AND owner_id IS NULL
      AND service_id IS NULL;

    IF v_available < v_preview.total THEN
        RAISE EXCEPTION 'insufficient_funds'
            USING ERRCODE='P0001';
    END IF;

    -- Recheck session and preview after waiting for locks.

    IF NOT EXISTS (
        SELECT 1
        FROM public.sessions
        WHERE environment='production'
          AND brand_id='fwd'
          AND digest=v_session_digest
          AND user_id=v_actor
          AND expires_at > clock_timestamp()
    ) THEN
        RAISE EXCEPTION 'unauthenticated'
            USING ERRCODE='28000';
    END IF;

    IF v_preview.expires_at <= clock_timestamp() THEN
        RAISE EXCEPTION 'stale_preview'
            USING ERRCODE='P0001';
    END IF;

    -- Allocate a unique public financial reference.

    FOR v_attempt IN 1..4 LOOP
        v_random := sha256(
            uuid_send(gen_random_uuid())
            || uuid_send(gen_random_uuid())
        );

        v_entropy := '';

        FOR v_index IN 0..17 LOOP
            v_symbol := 0;

            FOR v_bit IN 0..4 LOOP
                v_symbol := v_symbol * 2 +
                    (
                        (
                            get_byte(
                                v_random,
                                (v_index*5+v_bit)/8
                            )
                            >>
                            (7-(v_index*5+v_bit)%8)
                        ) & 1
                    );
            END LOOP;

            v_entropy := v_entropy ||
                substr(v_alphabet,v_symbol+1,1);
        END LOOP;

        v_reference :=
            'TR-' ||
            substr(v_entropy,1,8) || '-' ||
            substr(v_entropy,9,3) || '-' ||
            substr(v_entropy,12,2) || '-' ||
            substr(v_entropy,14,5);

        INSERT INTO public.public_financial_references
        VALUES (
            'production','fwd',
            v_reference,'journal'
        )
        ON CONFLICT DO NOTHING;

        IF FOUND THEN
            v_allocated := true;
            EXIT;
        END IF;
    END LOOP;

    IF NOT v_allocated THEN
        RAISE EXCEPTION 'reference_allocation_failed';
    END IF;

    INSERT INTO public.journals (
        environment,brand_id,kind,reference
    )
    VALUES (
        'production','fwd','transfer',v_reference
    )
    RETURNING id,occurred_at
    INTO v_journal,v_occurred_at;

    INSERT INTO public.ledger_entries VALUES
    (
        'production','fwd',v_journal,1,
        v_sender,v_preview.currency,
        'debit',v_preview.total
    ),
    (
        'production','fwd',v_journal,2,
        v_recipient,v_preview.currency,
        'credit',v_preview.net
    );

    IF v_preview.fee > 0 THEN
        INSERT INTO public.ledger_entries VALUES (
            'production','fwd',v_journal,3,
            v_fee_account,v_preview.currency,
            'credit',v_preview.fee
        );
    END IF;

    UPDATE public.journals
    SET posted=true
    WHERE environment='production'
      AND brand_id='fwd'
      AND id=v_journal;

    -- Independent policy enforcement occurs on this insert.

    INSERT INTO public.transfers VALUES (
        'production','fwd',
        v_journal,p_preview_id
    );

    SELECT jsonb_build_object(
        'reference',v_reference,
        'sender',jsonb_build_object(
            'id',s.id::text,
            'username',s.username,
            'displayName',s.display_name
        ),
        'recipient',jsonb_build_object(
            'id',r.id::text,
            'username',r.username,
            'displayName',r.display_name
        ),
        'currency',v_preview.currency,
        'tier',v_preview.tier,
        'principal',
            (v_preview.principal::numeric /
             1000000)::numeric(19,6)::text,
        'fee',
            (v_preview.fee::numeric /
             1000000)::numeric(19,6)::text,
        'total',
            (v_preview.total::numeric /
             1000000)::numeric(19,6)::text,
        'net',
            (v_preview.net::numeric /
             1000000)::numeric(19,6)::text,
        'policyVersion',v_preview.policy_version,
        'occurredAt',v_occurred_at
    )
    INTO STRICT v_result
    FROM public.users s
    JOIN public.users r
      ON (s.environment,s.brand_id)
       = (r.environment,r.brand_id)
    WHERE s.environment='production'
      AND s.brand_id='fwd'
      AND s.id=v_actor
      AND r.id=v_preview.recipient_id;

    INSERT INTO public.operation_results VALUES (
        'production','fwd',v_actor,
        'transfer',p_idempotency_key,
        v_fingerprint,v_journal,v_result
    );

    INSERT INTO public.financial_outbox (
        environment,brand_id,journal_id,
        event_type,payload
    )
    VALUES (
        'production','fwd',v_journal,
        'balance_transfer.posted',
        jsonb_build_object(
            'reference',v_reference,
            'version',1
        )
    );

    -- Execute the transfer binding check while the
    -- restricted executor security context is active.

    SET CONSTRAINTS
        public.validate_transfer_before_commit IMMEDIATE;

    SET CONSTRAINTS
        public.validate_transfer_before_commit DEFERRED;

    RETURN v_result;
END;
$$;

REVOKE ALL ON FUNCTION
public.execute_wallet_transfer(text,uuid,text)
FROM PUBLIC;

GRANT CREATE ON SCHEMA public
TO fwd_transfer_executor;

ALTER FUNCTION
public.execute_wallet_transfer(text,uuid,text)
OWNER TO fwd_transfer_executor;

REVOKE CREATE ON SCHEMA public
FROM fwd_transfer_executor;

GRANT EXECUTE ON FUNCTION
public.execute_wallet_transfer(text,uuid,text)
TO fwd_runtime;

COMMIT;
