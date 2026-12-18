ALTER TABLE sandbox_payouts ADD COLUMN payout_contract text CHECK(payout_contract ~ '^SIM-41[0-9a-f]{40}$');
