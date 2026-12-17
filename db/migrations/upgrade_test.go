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
