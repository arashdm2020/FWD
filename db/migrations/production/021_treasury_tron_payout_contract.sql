-- Derived from 021_sandbox_tron_payout_contract.sql.
-- Production treasury schema candidate.
-- No synthetic data or balances.
-- Runtime activation prohibited.

ALTER TABLE treasury_payouts ADD COLUMN payout_contract text CHECK(payout_contract ~ '^41[0-9a-f]{40}$');
