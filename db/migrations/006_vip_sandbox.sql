ALTER TABLE wallets ADD COLUMN vip_issue_allowed boolean NOT NULL DEFAULT false;

CREATE TABLE vip_grants (
    environment text NOT NULL, brand_id text NOT NULL, subject_id uuid NOT NULL,
    source text NOT NULL CHECK (source IN ('fixture','admin','turnover','purchase')),
    source_key text NOT NULL,
    starts_at timestamptz NOT NULL, ends_at timestamptz NOT NULL CHECK (ends_at>starts_at),
    approved_by uuid, reason text NOT NULL CHECK (length(reason)>0),
    revoked_at timestamptz,
    PRIMARY KEY (environment,brand_id,subject_id,source,source_key),
    FOREIGN KEY (environment,brand_id,subject_id) REFERENCES wallets,
    FOREIGN KEY (environment,brand_id,approved_by) REFERENCES users,
    CHECK (source<>'admin' OR approved_by IS NOT NULL),
    CHECK (source<>'fixture' OR environment='sandbox')
);

CREATE FUNCTION fwd_tier(env text, brand text, actor uuid, instant timestamptz)
RETURNS text LANGUAGE sql STABLE AS $$
    SELECT CASE WHEN EXISTS (SELECT 1 FROM vip_grants
        WHERE (environment,brand_id,subject_id)=(env,brand,actor)
        AND instant>=starts_at AND instant<ends_at AND (revoked_at IS NULL OR instant<revoked_at))
        THEN 'vip' ELSE 'standard' END
$$;

CREATE TABLE vip_plans (
    environment text NOT NULL, brand_id text NOT NULL,
    months int NOT NULL CHECK (months IN (3,6,12)), enabled boolean NOT NULL,
    PRIMARY KEY (environment,brand_id,months),
    FOREIGN KEY (environment,brand_id) REFERENCES brands
);

-- Internal intake accepts independently reviewed evidence from the originating
-- operation. Pending, related and artificial volume cannot qualify.
CREATE TABLE vip_turnover (
    environment text NOT NULL, brand_id text NOT NULL, operation text NOT NULL,
    actor_id uuid NOT NULL, month date NOT NULL, eligible_usd bigint NOT NULL CHECK (eligible_usd>0),
    lineage text NOT NULL, settled_at timestamptz NOT NULL,
    PRIMARY KEY (environment,brand_id,operation),
    UNIQUE (environment,brand_id,actor_id,lineage),
    FOREIGN KEY (environment,brand_id,actor_id) REFERENCES wallets
);
CREATE TABLE vip_turnover_reversals (
    environment text NOT NULL, brand_id text NOT NULL, reversal text NOT NULL, operation text NOT NULL,
    usd_amount bigint NOT NULL CHECK (usd_amount>0),
    PRIMARY KEY (environment,brand_id,reversal),
    FOREIGN KEY (environment,brand_id,operation) REFERENCES vip_turnover
);
CREATE TRIGGER turnover_immutable BEFORE UPDATE OR DELETE ON vip_turnover
FOR EACH ROW EXECUTE FUNCTION immutable_financial_record();
CREATE TRIGGER turnover_reversal_immutable BEFORE UPDATE OR DELETE ON vip_turnover_reversals
FOR EACH ROW EXECUTE FUNCTION immutable_financial_record();

INSERT INTO voucher_policies VALUES ('sandbox','fwd',1,100,true,9,10,'2100-01-01 00:00:00+00');
INSERT INTO ledger_accounts (environment,brand_id,purpose,currency) VALUES
    ('sandbox','fwd','voucher','USD'),('sandbox','fwd','voucher','EUR');

INSERT INTO vip_plans VALUES ('sandbox','fwd',3,true),('sandbox','fwd',6,true),('sandbox','fwd',12,true);
INSERT INTO vip_grants (environment,brand_id,subject_id,source,source_key,starts_at,ends_at,reason)
SELECT environment,brand_id,user_id,'fixture','phase-02-vip','2024-01-01 00:00:00+00',
    '2100-01-01 00:00:00+00','Predefined Sandbox VIP persona'
FROM wallets WHERE environment='sandbox' AND tier='vip';
UPDATE wallets SET vip_issue_allowed=true WHERE environment='sandbox' AND tier='vip';

INSERT INTO identity_links VALUES
    ('sandbox','fwd','sandbox-recipient','demo','046a7ac5-3777-4d2d-8e58-1fc1cb0e03f5');

ALTER TABLE vip_plans ADD COLUMN sandbox_price_usd bigint CHECK (sandbox_price_usd > 0);

CREATE TABLE sandbox_finance_reviewers (
    environment text NOT NULL CHECK (environment='sandbox'),
    brand_id text NOT NULL, user_id uuid NOT NULL,
    PRIMARY KEY (environment,brand_id,user_id),
    FOREIGN KEY (environment,brand_id,user_id) REFERENCES users
);

CREATE TABLE voucher_restriction_audit (
    environment text NOT NULL, brand_id text NOT NULL, voucher_id uuid NOT NULL,
    review_id text NOT NULL, reviewer_id uuid NOT NULL, blocked boolean NOT NULL,
    reason text NOT NULL CHECK (length(reason)>0), occurred_at timestamptz NOT NULL,
    PRIMARY KEY (environment,brand_id,review_id),
    FOREIGN KEY (environment,brand_id,voucher_id) REFERENCES vouchers,
    FOREIGN KEY (environment,brand_id,reviewer_id) REFERENCES sandbox_finance_reviewers
);
CREATE TRIGGER voucher_review_immutable BEFORE UPDATE OR DELETE ON voucher_restriction_audit
FOR EACH ROW EXECUTE FUNCTION immutable_financial_record();
