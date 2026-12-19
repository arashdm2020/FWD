package migrations

import (
	"context"
	"os"
	"testing"
	"time"

	"github.com/jackc/pgx/v5/pgxpool"
)

func TestProductionVoucherMerchantSchema(t *testing.T) {
	dsn := os.Getenv("FWD_FOUNDATION_TEST_DATABASE_URL")
	if dsn == "" {
		t.Skip("isolated database required")
	}

	ctx, cancel := context.WithTimeout(
		context.Background(), 60*time.Second,
	)
	defer cancel()

	db, err := pgxpool.New(ctx, dsn)
	if err != nil {
		t.Fatal(err)
	}
	defer db.Close()

	var database string
	err = db.QueryRow(ctx,
		"SELECT current_database()",
	).Scan(&database)

	if err != nil || database != "fwd_foundation_test" {
		t.Fatal("unexpected test database")
	}

	if err := applyProductionFoundation(ctx, db); err != nil {
		t.Fatal(err)
	}

	tables := []string{
		"vouchers",
		"voucher_policies",
		"voucher_events",
		"voucher_results",
		"voucher_stepups",
		"voucher_restriction_audit",
		"vip_grants",
		"vip_plans",
		"vip_turnover",
		"vip_turnover_reversals",
		"merchants",
		"merchant_services",
		"merchant_credentials",
		"merchant_orders",
		"merchant_purchases",
		"merchant_refunds",
		"merchant_settlements",
		"merchant_events",
		"merchant_deliveries",
		"merchant_destinations",
		"merchant_batches",
		"merchant_batch_items",
		"sandbox_finance_reviewers",
	}

	for _, table := range tables {
		t.Run(table, func(t *testing.T) {
			var count int

			err := db.QueryRow(ctx,
				"SELECT count(*) FROM "+table,
			).Scan(&count)

			if err != nil || count != 0 {
				t.Fatalf("rows=%d error=%v", count, err)
			}
		})
	}

	t.Run("Ledger null-safe uniqueness", func(t *testing.T) {
		var exists bool

		err := db.QueryRow(ctx, `
SELECT EXISTS (
SELECT 1
FROM pg_index i
WHERE i.indrelid='ledger_accounts'::regclass
AND i.indisunique
AND i.indnullsnotdistinct
AND i.indisvalid
AND pg_get_indexdef(i.indexrelid)
LIKE '%service_id%'
)
`).Scan(&exists)

		if err != nil || !exists {
			t.Fatalf("ledger constraint missing: %v", err)
		}
	})

	triggers := []string{
		"voucher_liability_on_voucher",
		"voucher_liability_on_control",
		"voucher_guard",
		"merchant_account_reserve",
		"merchant_settlement_reserve",
		"merchant_refund_reserve",
		"merchant_event_immutable",
		"voucher_review_immutable",
	}

	for _, trigger := range triggers {
		t.Run(trigger, func(t *testing.T) {
			var exists bool

			err := db.QueryRow(ctx, `
SELECT EXISTS (
SELECT 1 FROM pg_trigger
WHERE tgname=$1
AND NOT tgisinternal
AND tgenabled IN ('O','A')
)
`, trigger).Scan(&exists)

			if err != nil || !exists {
				t.Fatalf("missing trigger: %s (%v)",
					trigger, err)
			}
		})
	}

	if ReadyForEnvironment(ctx, db, "production") {
		t.Fatal("incomplete production schema reported ready")
	}
}
