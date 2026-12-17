CREATE TABLE merchants (
    environment text NOT NULL, brand_id text NOT NULL, id uuid NOT NULL, name text NOT NULL,
    PRIMARY KEY (environment,brand_id,id),
    FOREIGN KEY (environment,brand_id) REFERENCES brands
);
CREATE TABLE merchant_services (
    environment text NOT NULL, brand_id text NOT NULL, id uuid NOT NULL, merchant_id uuid NOT NULL,
    name text NOT NULL, enabled boolean NOT NULL DEFAULT true, partial_refunds boolean NOT NULL DEFAULT false,
    settlement_route text NOT NULL DEFAULT 'sandbox_hold' CHECK (settlement_route='sandbox_hold'),
    PRIMARY KEY (environment,brand_id,id),
    FOREIGN KEY (environment,brand_id,merchant_id) REFERENCES merchants
);
CREATE TABLE merchant_roles (
    environment text NOT NULL, brand_id text NOT NULL, service_id uuid NOT NULL, user_id uuid NOT NULL,
    role text NOT NULL CHECK (role IN ('manager','operator','observer','reviewer')),
    PRIMARY KEY (environment,brand_id,service_id,user_id),
    FOREIGN KEY (environment,brand_id,service_id) REFERENCES merchant_services,
    FOREIGN KEY (environment,brand_id,user_id) REFERENCES users
);
CREATE TABLE merchant_policy (
    environment text NOT NULL, brand_id text NOT NULL, version int NOT NULL CHECK (version>0),
    checkout_bps int NOT NULL CHECK (checkout_bps BETWEEN 0 AND 10000),
    exit_bps int NOT NULL CHECK (exit_bps BETWEEN 0 AND 10000),
    daily_orders int NOT NULL CHECK (daily_orders>0), daily_small_change int NOT NULL CHECK (daily_small_change>0),
    PRIMARY KEY (environment,brand_id,version),
    FOREIGN KEY (environment,brand_id) REFERENCES brands
);
CREATE TRIGGER merchant_policy_immutable BEFORE UPDATE OR DELETE ON merchant_policy
FOR EACH ROW EXECUTE FUNCTION immutable_financial_record();

-- Fresh installs may still have deferred voucher-control checks from migration 006.
SET CONSTRAINTS voucher_liability_on_control IMMEDIATE;
-- Previous scopes remain unique when service_id is NULL.
DO $$
DECLARE old_name text;
BEGIN
    FOR old_name IN SELECT conname FROM pg_constraint WHERE conrelid='ledger_accounts'::regclass AND
        (contype='u' AND pg_get_constraintdef(oid) LIKE '%owner_id, purpose, currency%' OR
         contype='c' AND pg_get_constraintdef(oid) LIKE '%purpose = ''wallet''::text%OR (reserved = 0)%')
    LOOP
        EXECUTE format('ALTER TABLE ledger_accounts DROP CONSTRAINT %I',old_name);
    END LOOP;
END;
$$;
ALTER TABLE ledger_accounts ADD COLUMN service_id uuid;
ALTER TABLE ledger_accounts DROP CONSTRAINT ledger_accounts_purpose_check;
ALTER TABLE ledger_accounts ADD CHECK (purpose IN ('wallet','funding','fee','voucher','merchant'));
ALTER TABLE ledger_accounts ADD UNIQUE NULLS NOT DISTINCT (environment,brand_id,owner_id,purpose,currency,service_id);
ALTER TABLE ledger_accounts ADD FOREIGN KEY (environment,brand_id,service_id) REFERENCES merchant_services;
ALTER TABLE ledger_accounts ADD CHECK ((purpose='merchant')=(service_id IS NOT NULL));
ALTER TABLE ledger_accounts ADD CHECK (purpose<>'merchant' OR balance>=reserved);
ALTER TABLE ledger_accounts ADD CHECK (purpose IN ('wallet','merchant') OR reserved=0);
SET CONSTRAINTS voucher_liability_on_control DEFERRED;

CREATE TABLE merchant_credentials (
    environment text NOT NULL, brand_id text NOT NULL, service_id uuid NOT NULL, id uuid NOT NULL DEFAULT gen_random_uuid(),
    lookup bytea NOT NULL UNIQUE CHECK (octet_length(lookup)=32), label text NOT NULL,
    permissions text[] NOT NULL CHECK (cardinality(permissions)>0), created_by uuid NOT NULL,
    created_at timestamptz NOT NULL DEFAULT clock_timestamp(), revoked_at timestamptz, rotated_from uuid,
    PRIMARY KEY (environment,brand_id,service_id,id),
    FOREIGN KEY (environment,brand_id,service_id) REFERENCES merchant_services,
    FOREIGN KEY (environment,brand_id,created_by) REFERENCES users,
    FOREIGN KEY (environment,brand_id,service_id,rotated_from) REFERENCES merchant_credentials
);
CREATE TABLE merchant_orders (
    environment text NOT NULL, brand_id text NOT NULL, service_id uuid NOT NULL, id uuid NOT NULL DEFAULT gen_random_uuid(),
    order_key text NOT NULL, currency text NOT NULL CHECK (currency IN ('USD','EUR')),
    amount bigint NOT NULL CHECK (amount>0), created_at timestamptz NOT NULL,
    expires_at timestamptz NOT NULL CHECK (expires_at>created_at),
    PRIMARY KEY (environment,brand_id,service_id,id),
    UNIQUE (environment,brand_id,service_id,order_key),
    UNIQUE (environment,brand_id,id),
    FOREIGN KEY (environment,brand_id,service_id) REFERENCES merchant_services
);
CREATE TRIGGER merchant_order_immutable BEFORE UPDATE OR DELETE ON merchant_orders
FOR EACH ROW EXECUTE FUNCTION immutable_financial_record();

CREATE TABLE merchant_quotes (
    environment text NOT NULL, brand_id text NOT NULL, service_id uuid NOT NULL, id uuid NOT NULL DEFAULT gen_random_uuid(),
    order_id uuid NOT NULL, buyer_id uuid NOT NULL, voucher_id uuid NOT NULL, voucher_version bigint NOT NULL,
    policy_version int NOT NULL, fee bigint NOT NULL CHECK (fee>=0), change_amount bigint NOT NULL CHECK (change_amount>=0),
    change_route text NOT NULL CHECK (change_route IN ('none','wallet','voucher')),
    expires_at timestamptz NOT NULL, confirmed_at timestamptz, used_at timestamptz,
    PRIMARY KEY (environment,brand_id,service_id,id),
    FOREIGN KEY (environment,brand_id,service_id,order_id) REFERENCES merchant_orders,
    FOREIGN KEY (environment,brand_id,buyer_id) REFERENCES wallets,
    FOREIGN KEY (environment,brand_id,voucher_id) REFERENCES vouchers,
    FOREIGN KEY (environment,brand_id,policy_version) REFERENCES merchant_policy
);
CREATE INDEX merchant_quotes_order_idx ON merchant_quotes(environment,brand_id,service_id,order_id);

CREATE TABLE merchant_purchases (
    environment text NOT NULL, brand_id text NOT NULL, service_id uuid NOT NULL, order_id uuid NOT NULL,
    authorization_id uuid NOT NULL, buyer_id uuid NOT NULL, voucher_id uuid NOT NULL, replacement_id uuid,
    journal_id uuid NOT NULL, reference text NOT NULL, settled_at timestamptz NOT NULL,
    turnover_usd bigint NOT NULL DEFAULT 0 CHECK (turnover_usd>=0),
    PRIMARY KEY (environment,brand_id,service_id,order_id),
    UNIQUE (environment,brand_id,voucher_id),
    UNIQUE (environment,brand_id,service_id,reference),
    FOREIGN KEY (environment,brand_id,service_id,order_id) REFERENCES merchant_orders,
    FOREIGN KEY (environment,brand_id,service_id,authorization_id) REFERENCES merchant_quotes,
    FOREIGN KEY (environment,brand_id,buyer_id) REFERENCES wallets,
    FOREIGN KEY (environment,brand_id,voucher_id) REFERENCES vouchers,
    FOREIGN KEY (environment,brand_id,replacement_id) REFERENCES vouchers,
    FOREIGN KEY (environment,brand_id,journal_id) REFERENCES journals,
    FOREIGN KEY (environment,brand_id,reference) REFERENCES public_financial_references
);
CREATE INDEX merchant_purchase_controls ON merchant_purchases(environment,brand_id,buyer_id,settled_at);
CREATE TRIGGER merchant_purchase_immutable BEFORE UPDATE OR DELETE ON merchant_purchases
FOR EACH ROW EXECUTE FUNCTION immutable_financial_record();

CREATE TABLE merchant_issued_vouchers (
    environment text NOT NULL, brand_id text NOT NULL, service_id uuid NOT NULL, voucher_id uuid NOT NULL, journal_id uuid NOT NULL,
    PRIMARY KEY (environment,brand_id,voucher_id),
    FOREIGN KEY (environment,brand_id,service_id) REFERENCES merchant_services,
    FOREIGN KEY (environment,brand_id,voucher_id) REFERENCES vouchers,
    FOREIGN KEY (environment,brand_id,journal_id) REFERENCES journals
);

CREATE TABLE merchant_refunds (
    environment text NOT NULL, brand_id text NOT NULL, service_id uuid NOT NULL, id uuid NOT NULL DEFAULT gen_random_uuid(),
    order_id uuid NOT NULL, amount bigint NOT NULL CHECK (amount>0), reserved bigint NOT NULL CHECK (reserved BETWEEN 0 AND amount),
    reference text NOT NULL, status text NOT NULL CHECK (status IN ('pending_funds','pending_review','completed')),
    created_at timestamptz NOT NULL, journal_id uuid,
    PRIMARY KEY (environment,brand_id,service_id,id),
    UNIQUE (environment,brand_id,service_id,reference),
    FOREIGN KEY (environment,brand_id,service_id,order_id) REFERENCES merchant_purchases,
    FOREIGN KEY (environment,brand_id,reference) REFERENCES public_financial_references,
    FOREIGN KEY (environment,brand_id,journal_id) REFERENCES journals,
    CHECK ((status='completed')=(journal_id IS NOT NULL)),
    CHECK (status<>'completed' OR reserved=0)
);
CREATE INDEX merchant_refund_queue ON merchant_refunds(environment,brand_id,service_id,created_at) WHERE status<>'completed';

CREATE TABLE merchant_settlements (
    environment text NOT NULL, brand_id text NOT NULL, service_id uuid NOT NULL, id uuid NOT NULL DEFAULT gen_random_uuid(),
    reference text NOT NULL, currency text NOT NULL CHECK (currency IN ('USD','EUR')),
    gross bigint NOT NULL CHECK (gross>0), fee bigint NOT NULL CHECK (fee BETWEEN 0 AND gross),
    status text NOT NULL CHECK (status IN ('held','cancelled')), policy_version int NOT NULL,
    created_at timestamptz NOT NULL,
    PRIMARY KEY (environment,brand_id,service_id,id),
    UNIQUE (environment,brand_id,service_id,reference),
    FOREIGN KEY (environment,brand_id,service_id) REFERENCES merchant_services,
    FOREIGN KEY (environment,brand_id,reference) REFERENCES public_financial_references,
    FOREIGN KEY (environment,brand_id,policy_version) REFERENCES merchant_policy
);

CREATE TABLE merchant_operations (
    environment text NOT NULL, brand_id text NOT NULL, service_id uuid NOT NULL, operation text NOT NULL,
    route text NOT NULL, key text NOT NULL, fingerprint bytea NOT NULL CHECK (octet_length(fingerprint)=32),
    reference text NOT NULL, result jsonb NOT NULL, created_at timestamptz NOT NULL,
    PRIMARY KEY (environment,brand_id,service_id,operation),
    UNIQUE (environment,brand_id,service_id,route,key),
    FOREIGN KEY (environment,brand_id,service_id) REFERENCES merchant_services,
    FOREIGN KEY (environment,brand_id,reference) REFERENCES public_financial_references
);
CREATE TRIGGER merchant_operation_immutable BEFORE UPDATE OR DELETE ON merchant_operations
FOR EACH ROW EXECUTE FUNCTION immutable_financial_record();

CREATE TABLE merchant_audit (
    environment text NOT NULL, brand_id text NOT NULL, service_id uuid NOT NULL, id uuid NOT NULL DEFAULT gen_random_uuid(),
    actor text NOT NULL, action text NOT NULL, subject text NOT NULL, occurred_at timestamptz NOT NULL DEFAULT clock_timestamp(),
    PRIMARY KEY (environment,brand_id,service_id,id),
    FOREIGN KEY (environment,brand_id,service_id) REFERENCES merchant_services
);
CREATE TRIGGER merchant_audit_immutable BEFORE UPDATE OR DELETE ON merchant_audit
FOR EACH ROW EXECUTE FUNCTION immutable_financial_record();

CREATE TABLE merchant_exit_quotes (
    environment text NOT NULL, brand_id text NOT NULL, service_id uuid NOT NULL, id uuid NOT NULL DEFAULT gen_random_uuid(),
    route text NOT NULL CHECK (route IN ('vouchers','withdrawals')), recipient_id uuid,
    currency text NOT NULL CHECK (currency IN ('USD','EUR')), gross bigint NOT NULL CHECK (gross>0), fee bigint NOT NULL CHECK (fee BETWEEN 0 AND gross),
    policy_version int NOT NULL, expires_at timestamptz NOT NULL, used boolean NOT NULL DEFAULT false,
    PRIMARY KEY (environment,brand_id,service_id,id),
    FOREIGN KEY (environment,brand_id,service_id) REFERENCES merchant_services,
    FOREIGN KEY (environment,brand_id,recipient_id) REFERENCES wallets,
    FOREIGN KEY (environment,brand_id,policy_version) REFERENCES merchant_policy,
    CHECK ((route='vouchers')=(recipient_id IS NOT NULL))
);
CREATE TABLE merchant_funding_evidence (
    environment text NOT NULL CHECK (environment='sandbox'), brand_id text NOT NULL, service_id uuid NOT NULL,
    evidence text NOT NULL, journal_id uuid NOT NULL,
    PRIMARY KEY (environment,brand_id,evidence),
    FOREIGN KEY (environment,brand_id,service_id) REFERENCES merchant_services,
    FOREIGN KEY (environment,brand_id,journal_id) REFERENCES journals
);
CREATE TRIGGER merchant_funding_immutable BEFORE UPDATE OR DELETE ON merchant_funding_evidence
FOR EACH ROW EXECUTE FUNCTION immutable_financial_record();

CREATE TABLE merchant_turnover_reviews (
    environment text NOT NULL CHECK (environment='sandbox'), brand_id text NOT NULL, service_id uuid NOT NULL,
    order_id uuid NOT NULL, reviewer_id uuid NOT NULL, approved_usd bigint NOT NULL CHECK (approved_usd>0),
    evidence text NOT NULL, reviewed_at timestamptz NOT NULL,
    PRIMARY KEY (environment,brand_id,service_id,order_id),
    UNIQUE (environment,brand_id,evidence),
    FOREIGN KEY (environment,brand_id,service_id,order_id) REFERENCES merchant_purchases,
    FOREIGN KEY (environment,brand_id,reviewer_id) REFERENCES users
);
CREATE TRIGGER merchant_turnover_review_immutable BEFORE UPDATE OR DELETE ON merchant_turnover_reviews
FOR EACH ROW EXECUTE FUNCTION immutable_financial_record();

CREATE FUNCTION reconcile_merchant_reserve() RETURNS trigger LANGUAGE plpgsql AS $$
DECLARE currency_code text;
DECLARE projected bigint;
DECLARE total numeric;
BEGIN
    IF TG_TABLE_NAME='merchant_refunds' THEN
        SELECT currency INTO STRICT currency_code FROM merchant_orders
        WHERE (environment,brand_id,service_id,id)=(NEW.environment,NEW.brand_id,NEW.service_id,NEW.order_id);
    ELSE
        currency_code:=NEW.currency;
    END IF;
    SELECT reserved INTO STRICT projected FROM ledger_accounts WHERE (environment,brand_id,service_id,currency,purpose)=
        (NEW.environment,NEW.brand_id,NEW.service_id,currency_code,'merchant');
    SELECT
        coalesce((SELECT sum(gross) FROM merchant_settlements WHERE (environment,brand_id,service_id,currency,status)=
            (NEW.environment,NEW.brand_id,NEW.service_id,currency_code,'held')),0)
        +coalesce((SELECT sum(r.reserved) FROM merchant_refunds r JOIN merchant_orders o
            ON (r.environment,r.brand_id,r.service_id,r.order_id)=(o.environment,o.brand_id,o.service_id,o.id)
            WHERE (r.environment,r.brand_id,r.service_id,o.currency)=(NEW.environment,NEW.brand_id,NEW.service_id,currency_code)
              AND r.status<>'completed'),0)
    INTO total;
    IF projected<>total THEN
        RAISE EXCEPTION 'merchant reserve mismatch' USING ERRCODE='23514';
    END IF;
    RETURN NULL;
END;
$$;
CREATE CONSTRAINT TRIGGER merchant_account_reserve AFTER INSERT OR UPDATE ON ledger_accounts
DEFERRABLE INITIALLY DEFERRED FOR EACH ROW WHEN (NEW.purpose='merchant') EXECUTE FUNCTION reconcile_merchant_reserve();
CREATE CONSTRAINT TRIGGER merchant_settlement_reserve AFTER INSERT OR UPDATE ON merchant_settlements
DEFERRABLE INITIALLY DEFERRED FOR EACH ROW EXECUTE FUNCTION reconcile_merchant_reserve();
CREATE CONSTRAINT TRIGGER merchant_refund_reserve AFTER INSERT OR UPDATE ON merchant_refunds
DEFERRABLE INITIALLY DEFERRED FOR EACH ROW EXECUTE FUNCTION reconcile_merchant_reserve();
