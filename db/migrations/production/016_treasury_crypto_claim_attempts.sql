-- Derived from 016_sandbox_crypto_claim_attempts.sql.
-- Production treasury schema candidate.
-- No synthetic data or balances.
-- Runtime activation prohibited.

ALTER TABLE treasury_crypto_reviews DROP CONSTRAINT treasury_crypto_reviews_environment_brand_id_order_id_fkey;
ALTER TABLE treasury_crypto_claims DROP CONSTRAINT treasury_crypto_claims_pkey;
ALTER TABLE treasury_crypto_claims ADD COLUMN attempt integer NOT NULL DEFAULT 1 CHECK (attempt > 0);
ALTER TABLE treasury_crypto_claims ADD COLUMN supersedes_attempt integer
 GENERATED ALWAYS AS (CASE WHEN attempt > 1 THEN attempt - 1 END) STORED;
ALTER TABLE treasury_crypto_claims ADD PRIMARY KEY (environment,brand_id,order_id,attempt);
ALTER TABLE treasury_crypto_claims ADD FOREIGN KEY (environment,brand_id,order_id,supersedes_attempt)
 REFERENCES treasury_crypto_claims (environment,brand_id,order_id,attempt);
ALTER TABLE treasury_crypto_reviews DROP CONSTRAINT treasury_crypto_reviews_pkey;
ALTER TABLE treasury_crypto_reviews ADD COLUMN attempt integer NOT NULL DEFAULT 1;
ALTER TABLE treasury_crypto_reviews ADD PRIMARY KEY (environment,brand_id,order_id,attempt);
ALTER TABLE treasury_crypto_reviews ADD FOREIGN KEY (environment,brand_id,order_id,attempt)
 REFERENCES treasury_crypto_claims (environment,brand_id,order_id,attempt);
CREATE UNIQUE INDEX treasury_crypto_one_credit_per_order ON treasury_crypto_reviews(environment,brand_id,order_id)
 WHERE journal_id IS NOT NULL;

CREATE TABLE treasury_chain_orphans (
 environment text NOT NULL CHECK(environment='production'), brand_id text NOT NULL, network text NOT NULL,
 txid text NOT NULL, event_index integer NOT NULL, observer_id uuid NOT NULL, recorded_at timestamptz NOT NULL,
 hold_id uuid, held_usd bigint NOT NULL CHECK(held_usd>=0),
 PRIMARY KEY(environment,brand_id,network,txid,event_index),
 FOREIGN KEY(environment,brand_id,network,txid,event_index) REFERENCES treasury_chain_events,
 FOREIGN KEY(environment,brand_id,observer_id) REFERENCES users,
 FOREIGN KEY(environment,brand_id,hold_id) REFERENCES financial_holds,
 CHECK ((hold_id IS NULL) = (held_usd=0))
);
CREATE TABLE treasury_chain_reversals (
 environment text NOT NULL CHECK(environment='production'), brand_id text NOT NULL, network text NOT NULL,
 txid text NOT NULL, event_index integer NOT NULL, reviewer_id uuid NOT NULL,
 journal_id uuid NOT NULL, reversed_at timestamptz NOT NULL,
 PRIMARY KEY(environment,brand_id,network,txid,event_index),
 UNIQUE(environment,brand_id,journal_id),
 FOREIGN KEY(environment,brand_id,network,txid,event_index) REFERENCES treasury_chain_orphans,
 FOREIGN KEY(environment,brand_id,reviewer_id) REFERENCES users,
 FOREIGN KEY(environment,brand_id,journal_id) REFERENCES journals
);
CREATE TRIGGER treasury_chain_orphans_immutable BEFORE UPDATE OR DELETE ON treasury_chain_orphans FOR EACH ROW EXECUTE FUNCTION immutable_financial_record();
CREATE TRIGGER treasury_chain_reversals_immutable BEFORE UPDATE OR DELETE ON treasury_chain_reversals FOR EACH ROW EXECUTE FUNCTION immutable_financial_record();
