INSERT INTO users (environment, brand_id, id, username, display_name)
VALUES ('sandbox','fwd','046a7ac5-3777-4d2d-8e58-1fc1cb0e03f5','SandboxRecipient','Sandbox Recipient');

INSERT INTO wallets (environment,brand_id,user_id,tier,verified) VALUES
    ('sandbox','fwd','046a7ac5-3777-4d2d-8e58-1fc1cb0e03f4','standard',false),
    ('sandbox','fwd','046a7ac5-3777-4d2d-8e58-1fc1cb0e03f5','vip',true);

INSERT INTO financial_policies VALUES ('sandbox','fwd',1,100,10,500000000,200000000,15000000000);
INSERT INTO active_financial_policies VALUES ('sandbox','fwd',1);

INSERT INTO ledger_accounts (environment,brand_id,owner_id,purpose,currency)
SELECT 'sandbox','fwd',user_id,'wallet',currency FROM wallets
CROSS JOIN (VALUES ('USD'),('EUR')) AS c(currency) WHERE (environment,brand_id)=('sandbox','fwd');

INSERT INTO ledger_accounts (environment,brand_id,purpose,currency)
SELECT 'sandbox','fwd',purpose,currency FROM (VALUES ('funding'),('fee')) p(purpose)
CROSS JOIN (VALUES ('USD'),('EUR')) AS c(currency);

DO $$
DECLARE fixture record;
DECLARE journal uuid;
BEGIN
    FOR fixture IN
        SELECT wallet.id AS wallet_id, funding.id AS funding_id, wallet.currency,
            CASE WHEN wallet.owner_id='046a7ac5-3777-4d2d-8e58-1fc1cb0e03f4'
                THEN CASE wallet.currency WHEN 'USD' THEN 250000000 ELSE 120000000 END
                ELSE CASE wallet.currency WHEN 'USD' THEN 200000000 ELSE 80000000 END
            END AS amount,
            row_number() OVER (ORDER BY wallet.owner_id,wallet.currency) AS ordinal
        FROM ledger_accounts wallet JOIN ledger_accounts funding USING (environment,brand_id,currency)
        WHERE (wallet.environment,wallet.brand_id)=('sandbox','fwd')
            AND wallet.purpose='wallet' AND funding.purpose='funding'
    LOOP
        INSERT INTO journals (environment,brand_id,kind,reference)
        VALUES ('sandbox','fwd','opening','TR-00000000-000-00-0000' || fixture.ordinal)
        RETURNING id INTO journal;
        INSERT INTO ledger_entries VALUES
            ('sandbox','fwd',journal,1,fixture.funding_id,fixture.currency,'debit',fixture.amount),
            ('sandbox','fwd',journal,2,fixture.wallet_id,fixture.currency,'credit',fixture.amount);
        UPDATE journals SET posted=true WHERE (environment,brand_id,id)=('sandbox','fwd',journal);
    END LOOP;
END;
$$;
