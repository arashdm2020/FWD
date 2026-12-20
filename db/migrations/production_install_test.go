package migrations

import (
	"context"
	"crypto/sha256"
	"io/fs"
	"os"
	"testing"

	"github.com/jackc/pgx/v5/pgxpool"
)

func TestProductionCandidateInstall(t *testing.T) {
	dsn := os.Getenv("FWD_PRODUCTION_INSTALL_TEST_DATABASE_URL")
	if dsn == "" {
		t.Skip("isolated candidate installation database required")
	}
	ctx := context.Background()
	db, err := pgxpool.New(ctx, dsn)
	if err != nil {
		t.Fatal(err)
	}
	defer db.Close()
	var name string
	if err = db.QueryRow(ctx, "SELECT current_database()").Scan(&name); err != nil || name != "fwd_production_install_test" {
		t.Fatal("unexpected installation database")
	}
	for i := 0; i < 2; i++ {
		if err = InstallProductionCandidate(ctx, db); err != nil {
			t.Fatal(err)
		}
	}
	if err = VerifyProductionCandidate(ctx, db); err != nil {
		t.Fatal(err)
	}
	var count int
	if err = db.QueryRow(ctx, "SELECT count(*) FROM public.production_installations").Scan(&count); err != nil || count != len(productionInstallItems()) {
		t.Fatal("manifest count mismatch", err)
	}
	tx, err := db.Begin(ctx)
	if err != nil {
		t.Fatal(err)
	}
	defer tx.Rollback(ctx)
	if _, err = tx.Exec(ctx, "UPDATE public.production_installations SET sha256=decode('00','hex') WHERE position=1"); err != nil {
		t.Fatal(err)
	}
	if err = tx.Commit(ctx); err != nil {
		t.Fatal(err)
	}
	defer func() {
		sum := sha256.Sum256(mustReadInstallItem(t, productionInstallItems()[0]))
		if _, e := db.Exec(ctx, "UPDATE public.production_installations SET sha256=$1 WHERE position=1", sum[:]); e != nil {
			t.Error("restore manifest checksum", e)
		}
	}()
	if err = InstallProductionCandidate(ctx, db); err == nil {
		t.Fatal("modified manifest accepted")
	}
	if err = VerifyProductionCandidate(ctx, db); err == nil {
		t.Fatal("modified manifest verified")
	}
}

func mustReadInstallItem(t *testing.T, item installItem) []byte {
	t.Helper()
	b, err := fs.ReadFile(item.source, item.path)
	if err != nil {
		t.Fatal(err)
	}
	return b
}
