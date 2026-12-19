-- Derived from 020_sandbox_direct_payout.sql.
-- Production treasury schema candidate.
-- No synthetic data or balances.
-- Runtime activation prohibited.

ALTER TABLE treasury_payouts ADD COLUMN source_wallet text,
 ADD COLUMN quote_at timestamptz, ADD COLUMN quote_expires_at timestamptz,
 ADD COLUMN payout_asset text, ADD COLUMN payout_network text, ADD COLUMN fee_asset text,
 ADD COLUMN quote_rate text, ADD COLUMN quote_rate_source text, ADD COLUMN network_fee_estimate numeric(78,0),
 ADD COLUMN network_fee_actual numeric(78,0), ADD COLUMN tx_hash text,
 ADD COLUMN liquidity_reason text,
 ADD CHECK ((source_wallet IS NULL AND quote_at IS NULL AND network_fee_estimate IS NULL)
 OR (source_wallet IS NOT NULL AND quote_at IS NOT NULL AND network_fee_estimate>=0)),
 ADD CHECK (network_fee_actual IS NULL OR network_fee_actual >= 0);
CREATE UNIQUE INDEX treasury_payout_tx_hash_unique ON treasury_payouts(environment,brand_id,tx_hash) WHERE tx_hash IS NOT NULL;
CREATE TABLE treasury_node_payout_receipts (
 environment text NOT NULL CHECK(environment='production'), brand_id text NOT NULL, tx_hash text NOT NULL,
 confirmed boolean NOT NULL, native_fee numeric(78,0) NOT NULL CHECK(native_fee>=0),
 PRIMARY KEY(environment,brand_id,tx_hash)
);
CREATE TRIGGER treasury_node_payout_receipts_immutable BEFORE UPDATE OR DELETE ON treasury_node_payout_receipts
 FOR EACH ROW EXECUTE FUNCTION immutable_financial_record();
