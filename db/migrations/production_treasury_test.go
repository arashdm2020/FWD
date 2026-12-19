package migrations

import (
	"context"
	"os"
	"strings"
	"testing"
	"time"

	"github.com/jackc/pgx/v5/pgxpool"
)

func TestProductionTreasurySchema(t *testing.T) {
	dsn := os.Getenv("FWD_FOUNDATION_TEST_DATABASE_URL")
	if dsn == "" {
		t.Skip("isolated foundation database required")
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
		t.Fatal("unexpected database")
	}

	if err := applyProductionFoundation(ctx, db); err != nil {
		t.Fatal(err)
	}

	t.Run("Exact migration manifest", func(t *testing.T) {
		var total, selected int

		err := db.QueryRow(ctx, `
SELECT count(*),
       count(*) FILTER (
           WHERE version = ANY($1)
       )
FROM schema_migrations
`, productionFoundationVersions).Scan(
			&total, &selected,
		)

		if err != nil ||
			total != len(productionFoundationVersions) ||
			selected != total {
			t.Fatalf(
				"total=%d selected=%d error=%v",
				total, selected, err,
			)
		}
	})

	tables := []string{
		"treasury_deposit_orders",
		"treasury_bank_statement",
		"treasury_deposit_reviews",
		"treasury_treasury_roles",
		"treasury_payout_inventory",
		"treasury_payouts",
		"treasury_payout_evidence",
		"treasury_payout_audit",
		"treasury_identity_reviews",
		"treasury_payout_policy",
		"treasury_reconciliation_runs",
		"treasury_crypto_orders",
		"treasury_chain_events",
		"treasury_crypto_claims",
		"treasury_crypto_reviews",
		"treasury_chain_finality",
		"treasury_chain_orphans",
		"treasury_chain_reversals",
		"treasury_chain_reinclusions",
		"treasury_chain_reinstatements",
		"treasury_chain_recovery_funds",
		"treasury_manual_card_receipts",
		"treasury_node_payout_receipts",
	}

	for _, table := range tables {
		t.Run(table, func(t *testing.T) {
			var count int

			err := db.QueryRow(ctx,
				"SELECT count(*) FROM "+table,
			).Scan(&count)

			if err != nil || count != 0 {
				t.Fatalf(
					"rows=%d error=%v",
					count, err,
				)
			}

			var scoped bool

			err = db.QueryRow(ctx, `
SELECT EXISTS (
SELECT 1
FROM pg_constraint
WHERE conrelid=$1::regclass
AND contype='c'
AND convalidated
AND pg_get_constraintdef(oid)
LIKE '%environment%production%'
)
`, table).Scan(&scoped)

			if err != nil || !scoped {
				t.Fatalf(
					"production scope missing: %v",
					err,
				)
			}
		})
	}

	t.Run("No legacy sandbox treasury tables", func(t *testing.T) {
		var count int

		err := db.QueryRow(ctx, `
SELECT count(*)
FROM information_schema.tables
WHERE table_schema='public'
AND table_name ~
'^sandbox_(deposit|bank_statement|payout|treasury|crypto|chain|identity_review|manual_card|node_payout|reconciliation)'
`).Scan(&count)

		if err != nil || count != 0 {
			t.Fatalf("legacy tables=%d error=%v", count, err)
		}
	})

	amounts := map[string][]string{
		"treasury_payout_inventory": {
			"available", "held", "delivered",
		},
		"treasury_crypto_orders": {
			"native_amount",
		},
		"treasury_chain_events": {
			"native_amount",
		},
		"treasury_payouts": {
			"network_fee_estimate",
			"network_fee_actual",
		},
		"treasury_node_payout_receipts": {
			"native_fee",
		},
	}

	for table, columns := range amounts {
		for _, column := range columns {
			t.Run(table+"/"+column, func(t *testing.T) {
				var precision, scale int
				var kind string

				err := db.QueryRow(ctx, `
SELECT data_type,
       numeric_precision,
       numeric_scale
FROM information_schema.columns
WHERE table_schema='public'
AND table_name=$1
AND column_name=$2
`, table, column).Scan(
					&kind, &precision, &scale,
				)

				if err != nil ||
					kind != "numeric" ||
					precision != 78 ||
					scale != 0 {
					t.Fatalf(
						"type=%s precision=%d scale=%d error=%v",
						kind, precision, scale, err,
					)
				}
			})
		}
	}

	t.Run("Real deposit destination", func(t *testing.T) {
		var generated, nullable string

		err := db.QueryRow(ctx, `
SELECT is_generated, is_nullable
FROM information_schema.columns
WHERE table_schema='public'
AND table_name='treasury_crypto_orders'
AND column_name='destination'
`).Scan(&generated, &nullable)

		if err != nil ||
			generated != "NEVER" ||
			nullable != "NO" {
			t.Fatal("invalid destination schema")
		}
	})

	t.Run("Reorganization cycle primary keys", func(t *testing.T) {
		tables := []string{
			"treasury_chain_orphans",
			"treasury_chain_reversals",
			"treasury_chain_reinclusions",
			"treasury_chain_reinstatements",
			"treasury_chain_recovery_funds",
		}

		for _, table := range tables {
			var definition string

			err := db.QueryRow(ctx, `
SELECT pg_get_constraintdef(oid)
FROM pg_constraint
WHERE conrelid=$1::regclass
AND contype='p'
`, table).Scan(&definition)

			if err != nil ||
				!strings.Contains(definition, "cycle") {
				t.Fatalf(
					"missing cycle key: %s (%v)",
					table, err,
				)
			}
		}
	})

	t.Run("Production activation blocked", func(t *testing.T) {
		if ReadyForEnvironment(ctx, db, "production") {
			t.Fatal("production must remain blocked")
		}

		if err := ApplyForEnvironment(
			ctx, db, "production",
		); err == nil {
			t.Fatal("production migration gate bypassed")
		}
	})
}
