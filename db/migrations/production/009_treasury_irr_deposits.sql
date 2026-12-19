-- Derived from 009_manual_treasury.sql.
-- Production treasury schema candidate.
-- Fixture seeds excluded.
-- Financial runtime activation prohibited.

CREATE TABLE treasury_deposit_orders (
    environment text NOT NULL CHECK (environment='production'), brand_id text NOT NULL,
    id uuid NOT NULL DEFAULT gen_random_uuid(), buyer_id uuid NOT NULL,
    evidence_id uuid NOT NULL DEFAULT gen_random_uuid(), request_key text NOT NULL,
    rial bigint NOT NULL CHECK (rial>0), usd bigint NOT NULL CHECK (usd>0),
    rate bigint NOT NULL CHECK (rate>0), expires_at timestamptz NOT NULL,
    PRIMARY KEY (environment,brand_id,id),
    UNIQUE (environment,brand_id,evidence_id),
    UNIQUE (environment,brand_id,buyer_id,request_key),
    FOREIGN KEY (environment,brand_id,buyer_id) REFERENCES wallets
);
CREATE TABLE treasury_bank_statement (
    environment text NOT NULL CHECK(environment='production'), brand_id text NOT NULL, evidence_id uuid NOT NULL,
    rial bigint NOT NULL CHECK (rial>0), observed_at timestamptz NOT NULL,
    PRIMARY KEY (environment,brand_id,evidence_id),
    FOREIGN KEY (environment,brand_id,evidence_id) REFERENCES treasury_deposit_orders(environment,brand_id,evidence_id)
);
CREATE TABLE treasury_deposit_reviews (
    environment text NOT NULL CHECK(environment='production'), brand_id text NOT NULL, order_id uuid NOT NULL,
    reviewer_id uuid NOT NULL, reason text NOT NULL CHECK (length(reason)>0),
    journal_id uuid, decided_at timestamptz NOT NULL,
    PRIMARY KEY (environment,brand_id,order_id),
    FOREIGN KEY (environment,brand_id,order_id) REFERENCES treasury_deposit_orders,
    FOREIGN KEY (environment,brand_id,reviewer_id) REFERENCES users,
    FOREIGN KEY (environment,brand_id,journal_id) REFERENCES journals
);
CREATE TRIGGER treasury_orders_immutable BEFORE UPDATE OR DELETE ON treasury_deposit_orders
FOR EACH ROW EXECUTE FUNCTION immutable_financial_record();
CREATE TRIGGER treasury_statement_immutable BEFORE UPDATE OR DELETE ON treasury_bank_statement
FOR EACH ROW EXECUTE FUNCTION immutable_financial_record();
CREATE TRIGGER treasury_deposit_reviews_immutable BEFORE UPDATE OR DELETE ON treasury_deposit_reviews
FOR EACH ROW EXECUTE FUNCTION immutable_financial_record();

CREATE TABLE treasury_treasury_roles (
    environment text NOT NULL CHECK (environment='production'), brand_id text NOT NULL,
    user_id uuid NOT NULL, role text NOT NULL CHECK (role IN ('reviewer','evidence')),
    PRIMARY KEY (environment,brand_id,user_id,role),
    FOREIGN KEY (environment,brand_id,user_id) REFERENCES users
);
