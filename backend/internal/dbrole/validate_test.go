package dbrole

import (
	"context"
	"crypto/rand"
	"encoding/hex"
	"os"
	"testing"

	"github.com/jackc/pgx/v5"
	"github.com/jackc/pgx/v5/pgxpool"
)

func TestDedicatedLoginBoundary(t *testing.T) {
	dsn := os.Getenv("FWD_PRODUCTION_INSTALL_TEST_DATABASE_URL")
	if dsn == "" {
		t.Skip("isolated installation database required")
	}
	ctx := context.Background()
	admin, err := pgxpool.New(ctx, dsn)
	if err != nil {
		t.Fatal(err)
	}
	defer admin.Close()
	var db string
	if err = admin.QueryRow(ctx, "SELECT current_database()").Scan(&db); err != nil || db != "fwd_production_install_test" {
		t.Fatal("unexpected database")
	}
	var random [32]byte
	if _, err = rand.Read(random[:]); err != nil {
		t.Fatal(err)
	}
	password := hex.EncodeToString(random[:])
	if _, err = admin.Exec(ctx, "CREATE ROLE fwd_worker_boundary_test LOGIN NOINHERIT PASSWORD '"+password+"'; GRANT fwd_merchant_delivery_worker TO fwd_worker_boundary_test"); err != nil {
		t.Fatal(err)
	}
	defer func() {
		if _, e := admin.Exec(ctx, "DROP ROLE fwd_worker_boundary_test"); e != nil {
			t.Error(e)
		}
	}()
	cfg, err := pgxpool.ParseConfig(dsn)
	if err != nil {
		t.Fatal(err)
	}
	cfg.ConnConfig.User = "fwd_worker_boundary_test"
	cfg.ConnConfig.Password = password
	cfg.AfterConnect = func(ctx context.Context, c *pgx.Conn) error {
		_, e := c.Exec(ctx, "SET ROLE fwd_merchant_delivery_worker")
		return e
	}
	pool, err := pgxpool.NewWithConfig(ctx, cfg)
	if err != nil {
		t.Fatal(err)
	}
	defer pool.Close()
	if err = Validate(ctx, pool, "fwd_merchant_delivery_worker"); err != nil {
		t.Fatal(err)
	}
	if err = Validate(ctx, admin, "fwd_merchant_delivery_worker"); err == nil {
		t.Fatal("superuser accepted")
	}
	if _, err = admin.Exec(ctx, "GRANT SELECT ON public.users TO fwd_worker_boundary_test"); err != nil {
		t.Fatal(err)
	}
	if err = Validate(ctx, pool, "fwd_merchant_delivery_worker"); err == nil {
		t.Fatal("direct table access accepted")
	}
	if _, err = admin.Exec(ctx, "REVOKE SELECT ON public.users FROM fwd_worker_boundary_test"); err != nil {
		t.Fatal(err)
	}
	if _, err = admin.Exec(ctx, "GRANT fwd_runtime TO fwd_worker_boundary_test"); err != nil {
		t.Fatal(err)
	}
	if err = Validate(ctx, pool, "fwd_merchant_delivery_worker"); err == nil {
		t.Fatal("extra membership accepted")
	}
}
