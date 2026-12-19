-- Derived from 015_sandbox_crypto_deposits.sql.
-- Production treasury schema candidate.
-- No synthetic data or balances.
-- Runtime activation prohibited.

CREATE TABLE treasury_crypto_orders (
 environment text NOT NULL CHECK(environment='production'), brand_id text NOT NULL,
 id uuid NOT NULL DEFAULT gen_random_uuid(), buyer_id uuid NOT NULL, request_key text NOT NULL,
 native_amount numeric(78,0) NOT NULL CHECK(native_amount>0), usd bigint NOT NULL CHECK(usd>0),
 network text NOT NULL CHECK(network='TRON'), asset_contract text NOT NULL CHECK(asset_contract ~ '^41[0-9a-f]{40}$'),
 destination text NOT NULL CHECK(destination ~ '^41[0-9a-f]{40}$'),
 native_precision integer NOT NULL CHECK(native_precision=6),
 quote_source text NOT NULL, quote_version integer NOT NULL, quoted_at timestamptz NOT NULL, expires_at timestamptz NOT NULL,
 PRIMARY KEY(environment,brand_id,id), UNIQUE(environment,brand_id,buyer_id,request_key),
 FOREIGN KEY(environment,brand_id,buyer_id) REFERENCES wallets
);
CREATE TABLE treasury_chain_events (
 environment text NOT NULL CHECK(environment='production'), brand_id text NOT NULL,
 network text NOT NULL CHECK(network='TRON'), txid text NOT NULL CHECK(txid ~ '^[0-9a-f]{64}$'),
 event_index integer NOT NULL CHECK(event_index>=0), asset_contract text NOT NULL, beneficiary text NOT NULL,
 native_amount numeric(78,0) NOT NULL CHECK(native_amount>0), executed boolean NOT NULL, finalized boolean NOT NULL,
 observer_id uuid NOT NULL, observed_at timestamptz NOT NULL,
 PRIMARY KEY(environment,brand_id,network,txid,event_index),
 FOREIGN KEY(environment,brand_id,observer_id) REFERENCES users
);
CREATE TABLE treasury_crypto_claims (
 environment text NOT NULL CHECK(environment='production'), brand_id text NOT NULL, order_id uuid NOT NULL,
 txid text NOT NULL CHECK(txid ~ '^[0-9a-f]{64}$'), claimed_at timestamptz NOT NULL,
 PRIMARY KEY(environment,brand_id,order_id),
 FOREIGN KEY(environment,brand_id,order_id) REFERENCES treasury_crypto_orders
);
CREATE TABLE treasury_crypto_reviews (
 environment text NOT NULL CHECK(environment='production'), brand_id text NOT NULL, order_id uuid NOT NULL,
 reviewer_id uuid NOT NULL, reviewed_at timestamptz NOT NULL, reason text,
 network text, txid text, event_index integer, journal_id uuid,
 PRIMARY KEY(environment,brand_id,order_id),
 UNIQUE(environment,brand_id,network,txid,event_index),
 UNIQUE(environment,brand_id,journal_id),
 CHECK ((reason IS NULL AND network IS NOT NULL AND txid IS NOT NULL AND event_index IS NOT NULL AND journal_id IS NOT NULL)
     OR (reason IS NOT NULL AND network IS NULL AND txid IS NULL AND event_index IS NULL AND journal_id IS NULL)),
 FOREIGN KEY(environment,brand_id,order_id) REFERENCES treasury_crypto_claims,
 FOREIGN KEY(environment,brand_id,reviewer_id) REFERENCES users,
 FOREIGN KEY(environment,brand_id,network,txid,event_index) REFERENCES treasury_chain_events,
 FOREIGN KEY(environment,brand_id,journal_id) REFERENCES journals
);
CREATE TRIGGER treasury_crypto_orders_immutable BEFORE UPDATE OR DELETE ON treasury_crypto_orders FOR EACH ROW EXECUTE FUNCTION immutable_financial_record();
CREATE TRIGGER treasury_chain_events_immutable BEFORE UPDATE OR DELETE ON treasury_chain_events FOR EACH ROW EXECUTE FUNCTION immutable_financial_record();
CREATE TRIGGER treasury_crypto_claims_immutable BEFORE UPDATE OR DELETE ON treasury_crypto_claims FOR EACH ROW EXECUTE FUNCTION immutable_financial_record();
CREATE TRIGGER treasury_crypto_reviews_immutable BEFORE UPDATE OR DELETE ON treasury_crypto_reviews FOR EACH ROW EXECUTE FUNCTION immutable_financial_record();
CREATE TABLE treasury_chain_finality (
 environment text NOT NULL CHECK(environment='production'), brand_id text NOT NULL, network text NOT NULL,
 txid text NOT NULL, event_index integer NOT NULL, recorded_at timestamptz NOT NULL,
 PRIMARY KEY(environment,brand_id,network,txid,event_index),
 FOREIGN KEY(environment,brand_id,network,txid,event_index) REFERENCES treasury_chain_events
);
CREATE TRIGGER treasury_chain_finality_immutable BEFORE UPDATE OR DELETE ON treasury_chain_finality FOR EACH ROW EXECUTE FUNCTION immutable_financial_record();
