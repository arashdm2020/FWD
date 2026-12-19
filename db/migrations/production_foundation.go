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
	"022_production_identity.sql",
}

func applyProductionFoundation(
	ctx context.Context,
	db *pgxpool.Pool,
) error {
	return apply(ctx, db, productionFoundationVersions)
}
