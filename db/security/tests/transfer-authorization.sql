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

SET LOCAL ROLE fwd_runtime;

DO $$
DECLARE
    sender uuid :=
        '10000000-0000-4000-8000-000000000001';
    recipient uuid :=
        '10000000-0000-4000-8000-000000000002';
    preview uuid :=
        '30000000-0000-4000-8000-000000000001';
    fee_account uuid;
    jid uuid;
    scenario integer;
    rejected boolean;
    initial_total numeric;
BEGIN
    SELECT id INTO STRICT fee_account
    FROM ledger_accounts
    WHERE environment='production'
      AND brand_id='fwd'
      AND purpose='fee'
      AND currency='USD';

    SELECT sum(balance) INTO initial_total
    FROM ledger_accounts
    WHERE currency='USD';

    FOR scenario IN 1..6 LOOP
        rejected := false;

        BEGIN
            INSERT INTO journals (
                environment,brand_id,kind,reference
            )
            VALUES (
                'production','fwd','transfer',
                'TR-00000001-001-01-0000' || scenario
            )
            RETURNING id INTO jid;

            IF scenario = 2 THEN
                -- Unauthorized fee account debit.
                INSERT INTO ledger_entries VALUES
                ('production','fwd',jid,1,
                 fee_account,'USD','debit',1000000),
                ('production','fwd',jid,2,
                 recipient,'USD','credit',1000000);

            ELSIF scenario = 4 THEN
                -- Self-transfer.
                INSERT INTO ledger_entries VALUES
                ('production','fwd',jid,1,
                 sender,'USD','debit',1000000),
                ('production','fwd',jid,2,
                 sender,'USD','credit',1000000);

            ELSE
                INSERT INTO ledger_entries VALUES
                ('production','fwd',jid,1,
                 sender,'USD','debit',10100000),
                ('production','fwd',jid,2,
                 recipient,'USD','credit',
                 CASE
                    WHEN scenario=3 THEN 9900000
                    WHEN scenario=5 THEN 9000000
                    ELSE 10000000
                 END),
                ('production','fwd',jid,3,
                 fee_account,'USD','credit',
                 CASE WHEN scenario=3
                    THEN 200000 ELSE 100000 END);
            END IF;

            UPDATE journals
            SET posted=true
            WHERE environment='production'
              AND brand_id='fwd'
              AND id=jid;

            -- Scenario 1 deliberately omits preview binding.
            IF scenario IN (3,6) THEN
                INSERT INTO transfers VALUES
                ('production','fwd',jid,preview);
            END IF;

            SET CONSTRAINTS ALL IMMEDIATE;
            SET CONSTRAINTS ALL DEFERRED;

        EXCEPTION WHEN check_violation THEN
            IF scenario=6 THEN
                RAISE;
            END IF;

            rejected := true;
            RAISE NOTICE 'Scenario % rejected: %',
                scenario, SQLERRM;
        END;

        IF scenario < 6 AND NOT rejected THEN
            RAISE EXCEPTION
                'Unauthorized scenario % accepted',scenario;
        END IF;

        IF scenario=6 THEN
            RAISE NOTICE 'Valid transfer accepted';
        END IF;
    END LOOP;

    IF (SELECT balance FROM ledger_accounts
        WHERE id=sender) <> 89900000
    OR (SELECT balance FROM ledger_accounts
        WHERE id=recipient) <> 10000000
    OR (SELECT balance FROM ledger_accounts
        WHERE id=fee_account) <> 100000
    THEN
        RAISE EXCEPTION 'Unexpected final balances';
    END IF;

    IF (SELECT sum(balance) FROM ledger_accounts
        WHERE currency='USD')
        IS DISTINCT FROM initial_total
    THEN
        RAISE EXCEPTION 'Ledger conservation failure';
    END IF;

    BEGIN
        UPDATE ledger_accounts
        SET balance=balance+1000000
        WHERE id=recipient;

        RAISE EXCEPTION 'Direct balance mutation accepted';
    EXCEPTION WHEN insufficient_privilege THEN
        RAISE NOTICE 'Direct balance mutation denied';
    END;

    RAISE NOTICE 'Transfer authorization assertions passed';
END;
$$;

RESET ROLE;

SELECT purpose,currency,balance,reserved
FROM ledger_accounts
ORDER BY currency,purpose,id;

ROLLBACK;
