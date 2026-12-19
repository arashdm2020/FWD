package migrations

import (
	"context"
	"embed"
	"fmt"

	"github.com/jackc/pgx/v5"
	"github.com/jackc/pgx/v5/pgxpool"
)

//go:embed *.sql production/*.sql
var files embed.FS

var versions = []string{"001_foundation.sql", "002_sandbox.sql", "003_financial_core.sql", "004_sandbox_finance.sql", "005_vouchers.sql", "006_vip_sandbox.sql", "007_merchant_checkout.sql", "008_merchant_sandbox.sql", "009_manual_treasury.sql", "010_sandbox_payouts.sql", "011_sandbox_identity_review.sql", "012_sandbox_payout_controls.sql", "013_sandbox_reconciliation.sql", "014_sandbox_payout_expiry.sql", "015_sandbox_crypto_deposits.sql", "016_sandbox_crypto_claim_attempts.sql", "017_sandbox_crypto_reinclusion.sql", "018_sandbox_crypto_reorg_cycles.sql", "019_sandbox_manual_card_receipts.sql", "020_sandbox_direct_payout.sql", "021_sandbox_tron_payout_contract.sql", "022_production_identity.sql"}

func Apply(ctx context.Context, db *pgxpool.Pool) error {
	return apply(ctx, db, versions)
}

func apply(ctx context.Context, db *pgxpool.Pool, selected []string) error {
	tx, err := db.Begin(ctx)
	if err != nil {
		return err
	}
	defer tx.Rollback(ctx)
	if _, err := tx.Exec(ctx, "SELECT pg_advisory_xact_lock(743996528)"); err != nil {
		return err
	}
	if _, err := tx.Exec(ctx, "CREATE TABLE IF NOT EXISTS schema_migrations (version text PRIMARY KEY)"); err != nil {
		return err
	}
	for _, version := range selected {
		var applied bool
		if err := tx.QueryRow(ctx, "SELECT EXISTS (SELECT 1 FROM schema_migrations WHERE version=$1)", version).Scan(&applied); err != nil {
			return err
		}
		if applied {
			continue
		}
		sql, err := files.ReadFile(version)
		if err != nil {
			return err
		}
		if _, err := tx.Exec(ctx, string(sql), pgx.QueryExecModeSimpleProtocol); err != nil {
			return fmt.Errorf("migration %s: %w", version, err)
		}
		if _, err := tx.Exec(ctx, "INSERT INTO schema_migrations VALUES ($1)", version); err != nil {
			return err
		}
	}
	return tx.Commit(ctx)
}

func Ready(ctx context.Context, db *pgxpool.Pool) bool {
	var count int
	err := db.QueryRow(ctx, "SELECT count(*) FROM schema_migrations WHERE version = ANY($1)", versions).Scan(&count)
	return err == nil && count == len(versions)
}
