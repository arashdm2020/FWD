package migrations

import (
	"context"
	"os"
	"testing"
	"time"

	"github.com/jackc/pgx/v5/pgxpool"
)

func TestUpgradeFromPhaseOne(t *testing.T) {
	url := os.Getenv("FWD_TEST_DATABASE_URL")
	if url == "" {
		t.Skip("FWD_TEST_DATABASE_URL is required")
	}
	ctx, cancel := context.WithTimeout(context.Background(), 15*time.Second)
	defer cancel()
	admin, err := pgxpool.New(ctx, url)
	if err != nil {
		t.Fatal(err)
	}
	defer admin.Close()
	if _, err = admin.Exec(ctx, "CREATE SCHEMA upgrade_test"); err != nil {
		t.Fatal(err)
	}
	defer admin.Exec(context.Background(), "DROP SCHEMA upgrade_test CASCADE")
	cfg, err := pgxpool.ParseConfig(url)
	if err != nil {
		t.Fatal(err)
	}
	cfg.ConnConfig.RuntimeParams["search_path"] = "upgrade_test"
	db, err := pgxpool.NewWithConfig(ctx, cfg)
	if err != nil {
		t.Fatal(err)
	}
	defer db.Close()
	if err = apply(ctx, db, versions[:2]); err != nil {
		t.Fatal(err)
	}
	if Ready(ctx, db) {
		t.Fatal("Phase 1 database reported Phase 2 readiness")
	}
	if _, err = db.Exec(ctx, `UPDATE locale_preferences SET locale='fa'`); err != nil {
		t.Fatal(err)
	}
	if err = Apply(ctx, db); err != nil {
		t.Fatal(err)
	}
	var locale string
	if err = db.QueryRow(ctx, `SELECT locale FROM locale_preferences`).Scan(&locale); err != nil || locale != "fa" || !Ready(ctx, db) {
		t.Fatalf("upgrade lost existing preference or readiness: %q %v", locale, err)
	}
}

func TestUpgradeFromPhaseTwo(t *testing.T) {
	url := os.Getenv("FWD_TEST_DATABASE_URL")
	if url == "" {
		t.Skip("FWD_TEST_DATABASE_URL is required")
	}
	ctx, cancel := context.WithTimeout(context.Background(), 15*time.Second)
	defer cancel()
	admin, err := pgxpool.New(ctx, url)
	if err != nil {
		t.Fatal(err)
	}
	defer admin.Close()
	if _, err = admin.Exec(ctx, "CREATE SCHEMA phase_three_upgrade"); err != nil {
		t.Fatal(err)
	}
	defer admin.Exec(context.Background(), "DROP SCHEMA phase_three_upgrade CASCADE")
	cfg, err := pgxpool.ParseConfig(url)
	if err != nil {
		t.Fatal(err)
	}
	cfg.ConnConfig.RuntimeParams["search_path"] = "phase_three_upgrade"
	db, err := pgxpool.NewWithConfig(ctx, cfg)
	if err != nil {
		t.Fatal(err)
	}
	defer db.Close()
	if err = apply(ctx, db, versions[:4]); err != nil {
		t.Fatal(err)
	}
	if Ready(ctx, db) {
		t.Fatal("Phase 2 database reported Phase 3 readiness")
	}
	if err = Apply(ctx, db); err != nil {
		t.Fatal(err)
	}
	var openings, accounts int
	var tier string
	if err = db.QueryRow(ctx, `SELECT (SELECT count(*) FROM journals WHERE kind='opening'),
        (SELECT count(*) FROM ledger_accounts WHERE purpose='voucher' AND balance=0),
        fwd_tier('sandbox','fwd','046a7ac5-3777-4d2d-8e58-1fc1cb0e03f5',now())`).Scan(&openings, &accounts, &tier); err != nil {
		t.Fatal(err)
	}
	if openings != 4 || accounts != 2 || tier != "vip" || !Ready(ctx, db) {
		t.Fatalf("unexpected upgraded data: %d %d %s", openings, accounts, tier)
	}
}

func TestUpgradeFromPhaseThree(t *testing.T) {
	url := os.Getenv("FWD_TEST_DATABASE_URL")
	if url == "" {
		t.Skip("FWD_TEST_DATABASE_URL is required")
	}
	ctx, cancel := context.WithTimeout(context.Background(), 15*time.Second)
	defer cancel()
	admin, err := pgxpool.New(ctx, url)
	if err != nil {
		t.Fatal(err)
	}
	defer admin.Close()
	if _, err = admin.Exec(ctx, "CREATE SCHEMA phase_four_upgrade"); err != nil {
		t.Fatal(err)
	}
	defer admin.Exec(context.Background(), "DROP SCHEMA phase_four_upgrade CASCADE")
	cfg, err := pgxpool.ParseConfig(url)
	if err != nil {
		t.Fatal(err)
	}
	cfg.ConnConfig.RuntimeParams["search_path"] = "phase_four_upgrade"
	db, err := pgxpool.NewWithConfig(ctx, cfg)
	if err != nil {
		t.Fatal(err)
	}
	defer db.Close()
	if err = apply(ctx, db, versions[:6]); err != nil {
		t.Fatal(err)
	}
	if Ready(ctx, db) {
		t.Fatal("Phase 3 database reported Phase 4 readiness")
	}
	if err = Apply(ctx, db); err != nil {
		t.Fatal(err)
	}
	var openings, accounts int
	if err = db.QueryRow(ctx, `SELECT (SELECT count(*) FROM journals WHERE kind='opening'),
        (SELECT count(*) FROM ledger_accounts WHERE purpose='merchant' AND balance=0)`).Scan(&openings, &accounts); err != nil {
		t.Fatal(err)
	}
	if openings != 4 || accounts != 4 || !Ready(ctx, db) {
		t.Fatalf("unexpected upgraded data: %d %d", openings, accounts)
	}
}
