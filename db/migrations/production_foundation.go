package migrations

import (
	"context"

	"github.com/jackc/pgx/v5/pgxpool"
)

// Incomplete production manifest.
// Financial runtime activation remains forbidden.
var productionFoundationVersions = []string{
	"001_foundation.sql",
	"003_financial_core.sql",
	"005_vouchers.sql",
	"production/006_vip_schema.sql",
	"007_merchant_checkout.sql",
	"production/008_merchant_schema.sql",
	"production/009_treasury_irr_deposits.sql",
	"production/010_treasury_payout_inventory.sql",
	"production/011_treasury_identity_review.sql",
	"production/012_treasury_payout_controls.sql",
	"production/013_treasury_reconciliation.sql",
	"production/014_treasury_payout_expiry.sql",
	"production/015_treasury_crypto_deposits.sql",
	"production/016_treasury_crypto_claim_attempts.sql",
	"production/017_treasury_crypto_reinclusion.sql",
	"production/018_treasury_crypto_reorg_cycles.sql",
	"production/019_treasury_manual_card_receipts.sql",
	"production/020_treasury_direct_payout.sql",
	"production/021_treasury_tron_payout_contract.sql",
	"022_production_identity.sql",
}

func applyProductionFoundation(
	ctx context.Context,
	db *pgxpool.Pool,
) error {
	return apply(ctx, db, productionFoundationVersions)
}
