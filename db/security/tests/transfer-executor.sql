\set ON_ERROR_STOP on

-- Disposable database fixtures only.
-- Never execute against an operational database.

BEGIN;

INSERT INTO users (
    environment,brand_id,id,username,display_name
)
VALUES
('production','fwd',
 '20000000-0000-4000-8000-000000000001',
 'testsender','Test Sender'),
('production','fwd',
 '20000000-0000-4000-8000-000000000002',
 'testrecipient','Test Recipient');

INSERT INTO wallets (environment,brand_id,user_id)
SELECT environment,brand_id,id
FROM users
WHERE environment='production';

-- Synthetic balances are restricted to this disposable
-- regression database and rolled back after testing.

INSERT INTO ledger_accounts (
    environment,brand_id,id,owner_id,purpose,currency,balance
)
VALUES
('production','fwd',
 '10000000-0000-4000-8000-000000000001',
 '20000000-0000-4000-8000-000000000001',
 'wallet','USD',100000000),
('production','fwd',
 '10000000-0000-4000-8000-000000000002',
 '20000000-0000-4000-8000-000000000002',
 'wallet','USD',0);

INSERT INTO transfer_previews (
    environment,brand_id,id,actor_id,recipient_id,
    currency,tier,principal,fee,total,net,
    policy_version,expires_at
)
VALUES (
    'production','fwd',
    '30000000-0000-4000-8000-000000000001',
    '20000000-0000-4000-8000-000000000001',
    '20000000-0000-4000-8000-000000000002',
    'USD','standard',
    10000000,100000,10100000,10000000,
    1,clock_timestamp()+interval '5 minutes'
);


INSERT INTO sessions (
    environment,brand_id,digest,user_id,expires_at
)
VALUES
(
    'production','fwd',
    sha256(convert_to(repeat('A',43),'UTF8')),
    '20000000-0000-4000-8000-000000000001',
    clock_timestamp()+interval '20 minutes'
),
(
    'production','fwd',
    sha256(convert_to(repeat('B',43),'UTF8')),
    '20000000-0000-4000-8000-000000000002',
    clock_timestamp()+interval '20 minutes'
);

SET LOCAL ROLE fwd_runtime;

DO $$
DECLARE
    token text := repeat('A',43);
    other_token text := repeat('B',43);
    preview uuid :=
        '30000000-0000-4000-8000-000000000001';
    receipt jsonb;
    replay jsonb;
BEGIN
    -- Reject an invalid session.
    BEGIN
        PERFORM public.execute_wallet_transfer(
            repeat('C',43),preview,'invalid-session'
        );

        RAISE EXCEPTION 'Invalid session accepted';
    EXCEPTION WHEN invalid_authorization_specification THEN
        RAISE NOTICE 'PASS: Invalid session rejected';
    END;

    -- Reject a valid session belonging to another user.
    BEGIN
        PERFORM public.execute_wallet_transfer(
            other_token,preview,'foreign-preview'
        );

        RAISE EXCEPTION 'Foreign preview accepted';
    EXCEPTION WHEN raise_exception THEN
        IF SQLERRM <> 'not_found' THEN
            RAISE;
        END IF;

        RAISE NOTICE 'PASS: Foreign preview rejected';
    END;

    -- Direct journal creation must be denied.
    BEGIN
        INSERT INTO public.journals (
            environment,brand_id,kind,reference
        )
        VALUES (
            'production','fwd','transfer',
            'TR-00000001-001-01-00001'
        );

        RAISE EXCEPTION 'Direct journal creation accepted';
    EXCEPTION WHEN insufficient_privilege THEN
        RAISE NOTICE 'PASS: Direct journal creation denied';
    END;

    -- Direct reserved balance mutation must be denied.
    BEGIN
        UPDATE public.ledger_accounts
        SET reserved=reserved+1
        WHERE environment='production';

        RAISE EXCEPTION 'Direct reservation mutation accepted';
    EXCEPTION WHEN insufficient_privilege THEN
        RAISE NOTICE 'PASS: Direct reservation mutation denied';
    END;

    -- Execute the authorized transfer.
    receipt := public.execute_wallet_transfer(
        token,preview,'valid-transfer'
    );

    IF receipt IS NULL
       OR receipt->>'reference' IS NULL
       OR (receipt->>'principal')::numeric
          IS DISTINCT FROM 10::numeric
       OR (receipt->>'fee')::numeric
          IS DISTINCT FROM 0.1::numeric
       OR (receipt->>'total')::numeric
          IS DISTINCT FROM 10.1::numeric
    THEN
        RAISE EXCEPTION 'Invalid transfer receipt: %',receipt;
    END IF;

    RAISE NOTICE 'PASS: Authorized transfer accepted';

    -- Identical retry must return the original receipt.
    replay := public.execute_wallet_transfer(
        token,preview,'valid-transfer'
    );

    IF replay IS DISTINCT FROM receipt THEN
        RAISE EXCEPTION 'Idempotency receipt mismatch';
    END IF;

    RAISE NOTICE 'PASS: Identical idempotent retry';

    -- Reusing the key with a different preview must fail.
    BEGIN
        PERFORM public.execute_wallet_transfer(
            token,
            '30000000-0000-4000-8000-000000000099',
            'valid-transfer'
        );

        RAISE EXCEPTION 'Idempotency conflict accepted';
    EXCEPTION WHEN raise_exception THEN
        IF SQLERRM <> 'idempotency_conflict' THEN
            RAISE;
        END IF;

        RAISE NOTICE 'PASS: Idempotency conflict rejected';
    END;

    -- A consumed preview cannot be reused with a new key.
    BEGIN
        PERFORM public.execute_wallet_transfer(
            token,preview,'second-transfer'
        );

        RAISE EXCEPTION 'Consumed preview accepted';
    EXCEPTION WHEN raise_exception THEN
        IF SQLERRM <> 'preview_consumed' THEN
            RAISE;
        END IF;

        RAISE NOTICE 'PASS: Consumed preview rejected';
    END;
END;
$$;

RESET ROLE;

SET CONSTRAINTS ALL IMMEDIATE;

DO $$
BEGIN
    IF (SELECT count(*) FROM journals) <> 1
       OR (SELECT count(*) FROM ledger_entries) <> 3
       OR (SELECT count(*) FROM transfers) <> 1
       OR (SELECT count(*) FROM operation_results) <> 1
       OR (SELECT count(*) FROM financial_outbox) <> 1
    THEN
        RAISE EXCEPTION 'Atomic posting count mismatch';
    END IF;

    IF (
        SELECT balance FROM ledger_accounts
        WHERE id='10000000-0000-4000-8000-000000000001'
    ) IS DISTINCT FROM 89900000::bigint
    OR (
        SELECT balance FROM ledger_accounts
        WHERE id='10000000-0000-4000-8000-000000000002'
    ) IS DISTINCT FROM 10000000::bigint
    OR (
        SELECT balance FROM ledger_accounts
        WHERE purpose='fee' AND currency='USD'
    ) IS DISTINCT FROM 100000::bigint
    THEN
        RAISE EXCEPTION 'Unexpected final balances';
    END IF;

    IF (
        SELECT sum(balance) FROM ledger_accounts
        WHERE currency='USD'
    ) IS DISTINCT FROM 100000000::numeric
    THEN
        RAISE EXCEPTION 'Ledger conservation failure';
    END IF;

    RAISE NOTICE 'PASS: Atomic posting and ledger conservation';
END;
$$;

SELECT purpose,currency,balance,reserved
FROM ledger_accounts
ORDER BY currency,purpose,id;

ROLLBACK;
