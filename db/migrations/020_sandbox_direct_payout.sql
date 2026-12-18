ALTER TABLE sandbox_payouts ADD COLUMN source_wallet text,
 ADD COLUMN quote_at timestamptz, ADD COLUMN quote_expires_at timestamptz,
 ADD COLUMN payout_asset text, ADD COLUMN payout_network text, ADD COLUMN fee_asset text,
 ADD COLUMN quote_rate text, ADD COLUMN quote_rate_source text, ADD COLUMN network_fee_estimate bigint,
 ADD COLUMN network_fee_actual bigint, ADD COLUMN tx_hash text,
 ADD COLUMN liquidity_reason text,
 ADD CHECK ((source_wallet IS NULL AND quote_at IS NULL AND network_fee_estimate IS NULL)
 OR (source_wallet IS NOT NULL AND quote_at IS NOT NULL AND network_fee_estimate>=0)),
 ADD CHECK (network_fee_actual IS NULL OR network_fee_actual BETWEEN 0 AND network_fee_estimate);
CREATE UNIQUE INDEX sandbox_payout_tx_hash_unique ON sandbox_payouts(environment,brand_id,tx_hash) WHERE tx_hash IS NOT NULL;
CREATE TABLE sandbox_node_payout_receipts (
 environment text NOT NULL CHECK(environment='sandbox'), brand_id text NOT NULL, tx_hash text NOT NULL,
 confirmed boolean NOT NULL, native_fee bigint NOT NULL CHECK(native_fee>=0),
 PRIMARY KEY(environment,brand_id,tx_hash)
);
CREATE TRIGGER sandbox_node_payout_receipts_immutable BEFORE UPDATE OR DELETE ON sandbox_node_payout_receipts
 FOR EACH ROW EXECUTE FUNCTION immutable_financial_record();
