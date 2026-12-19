package migrations

import (
	"context"
	"os"
	"testing"
	"time"

	"github.com/jackc/pgx/v5/pgxpool"
)

func TestProductionFoundation(t *testing.T) {
	dsn := os.Getenv("FWD_FOUNDATION_TEST_DATABASE_URL")
	if dsn == "" {
		t.Fatal("isolated test database is required")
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

	checks := []struct {
		name string
		sql  string
		want int
	}{
		{
			"Production brand",
			`SELECT count(*) FROM brands
 WHERE environment='production' AND id='fwd'`,
			1,
		},
		{
			"Sandbox brands",
			`SELECT count(*) FROM brands
 WHERE environment='sandbox'`,
			0,
		},
		{
			"Fixture users",
			`SELECT count(*) FROM users`,
			0,
		},
		{
			"Fixture identities",
			`SELECT count(*) FROM identity_links`,
			0,
		},
		{
			"Fixture wallets",
			`SELECT count(*) FROM wallets`,
			0,
		},
		{
			"Ledger accounts",
			`SELECT count(*) FROM ledger_accounts`,
			0,
		},
		{
			"Opening journals",
			`SELECT count(*) FROM journals`,
			0,
		},
		{
			"Ledger entries",
			`SELECT count(*) FROM ledger_entries`,
			0,
		},
		{
			"Active financial policies",
			`SELECT count(*) FROM active_financial_policies`,
			0,
		},
		{
			"Financial policies",
			`SELECT count(*) FROM financial_policies`,
			0,
		},
		{
			"Telegram replay records",
			`SELECT count(*) FROM telegram_auth_replays`,
			0,
		},
		{
			"Applied migrations",
			`SELECT count(*) FROM schema_migrations`,
			len(productionFoundationVersions),
		},
	}

	for _, check := range checks {
		t.Run(check.name, func(t *testing.T) {
			var actual int

			err := db.QueryRow(ctx, check.sql).Scan(&actual)
			if err != nil {
				t.Fatal(err)
			}

			if actual != check.want {
				t.Fatalf("got %d, want %d",
					actual, check.want)
			}
		})
	}

	t.Run("Reject synthetic funding", func(t *testing.T) {
		_, err := db.Exec(ctx, `
INSERT INTO ledger_accounts
(environment,brand_id,purpose,currency)
VALUES ('production','fwd','funding','USD')
`)
		if err == nil {
			t.Fatal("synthetic funding account accepted")
		}
	})

	t.Run("Reject opening journal", func(t *testing.T) {
		_, err := db.Exec(ctx, `
INSERT INTO journals
(environment,brand_id,kind,reference)
VALUES (
'production','fwd','opening',
'TR-00000000-000-00-00001'
)
`)
		if err == nil {
			t.Fatal("synthetic opening journal accepted")
		}
	})

	t.Run("Idempotent migration", func(t *testing.T) {
		if err := applyProductionFoundation(ctx, db); err != nil {
			t.Fatal(err)
		}

		var count int
		err := db.QueryRow(ctx,
			"SELECT count(*) FROM schema_migrations",
		).Scan(&count)

		if err != nil || count != len(productionFoundationVersions) {
			t.Fatalf("migration count=%d, error=%v", count, err)
		}
	})

	t.Run("Production remains blocked", func(t *testing.T) {
		if ReadyForEnvironment(ctx, db, "production") {
			t.Fatal("incomplete schema reported ready")
		}
	})
}
