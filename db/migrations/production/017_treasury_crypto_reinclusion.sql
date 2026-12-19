-- Derived from 017_sandbox_crypto_reinclusion.sql.
-- Production treasury schema candidate.
-- No synthetic data or balances.
-- Runtime activation prohibited.

CREATE TABLE treasury_chain_reinclusions (
 environment text NOT NULL CHECK(environment='production'), brand_id text NOT NULL, network text NOT NULL,
 txid text NOT NULL, event_index integer NOT NULL,
 observer_id uuid NOT NULL, block_reference text NOT NULL, observed_at timestamptz NOT NULL,
 PRIMARY KEY(environment,brand_id,network,txid,event_index),
 FOREIGN KEY(environment,brand_id,network,txid,event_index) REFERENCES treasury_chain_orphans,
 FOREIGN KEY(environment,brand_id,observer_id) REFERENCES users
);
CREATE TABLE treasury_chain_reinstatements (
 environment text NOT NULL CHECK(environment='production'), brand_id text NOT NULL, network text NOT NULL,
 txid text NOT NULL, event_index integer NOT NULL,
 reviewer_id uuid NOT NULL, journal_id uuid, decided_at timestamptz NOT NULL,
 PRIMARY KEY(environment,brand_id,network,txid,event_index),
 UNIQUE(environment,brand_id,journal_id),
 FOREIGN KEY(environment,brand_id,network,txid,event_index) REFERENCES treasury_chain_reinclusions,
 FOREIGN KEY(environment,brand_id,reviewer_id) REFERENCES users,
 FOREIGN KEY(environment,brand_id,journal_id) REFERENCES journals
);
CREATE TRIGGER treasury_chain_reinclusions_immutable BEFORE UPDATE OR DELETE ON treasury_chain_reinclusions FOR EACH ROW EXECUTE FUNCTION immutable_financial_record();
CREATE TRIGGER treasury_chain_reinstatements_immutable BEFORE UPDATE OR DELETE ON treasury_chain_reinstatements FOR EACH ROW EXECUTE FUNCTION immutable_financial_record();
CREATE TABLE treasury_chain_recovery_funds (
 environment text NOT NULL CHECK(environment='production'), brand_id text NOT NULL, network text NOT NULL,
 txid text NOT NULL, event_index integer NOT NULL, buyer_id uuid NOT NULL,
 hold_id uuid NOT NULL, amount bigint NOT NULL CHECK(amount>0), consented_at timestamptz NOT NULL,
 PRIMARY KEY(environment,brand_id,network,txid,event_index),
 FOREIGN KEY(environment,brand_id,network,txid,event_index) REFERENCES treasury_chain_orphans,
 FOREIGN KEY(environment,brand_id,buyer_id) REFERENCES wallets,
 FOREIGN KEY(environment,brand_id,hold_id) REFERENCES financial_holds
);
CREATE TRIGGER treasury_chain_recovery_funds_immutable BEFORE UPDATE OR DELETE ON treasury_chain_recovery_funds FOR EACH ROW EXECUTE FUNCTION immutable_financial_record();
