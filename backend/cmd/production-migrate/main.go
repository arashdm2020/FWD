// production-migrate is an offline, fresh-database migration tool.
// It never starts the API or enables financial operations.
package main

import (
	"context"
	"io"
	"log"
	"os"
	"strings"
	"time"

	"github.com/arashdm2020/FWD/db/migrations"
	"github.com/jackc/pgx/v5/pgxpool"
)

func readDSN(path string) (string, bool) {
	info, err := os.Lstat(path)
	if err != nil || !info.Mode().IsRegular() || info.Mode().Perm()&0077 != 0 {
		return "", false
	}
	f, err := os.Open(path)
	if err != nil {
		return "", false
	}
	defer f.Close()
	opened, err := f.Stat()
	if err != nil || !os.SameFile(info, opened) || !opened.Mode().IsRegular() || opened.Mode().Perm()&0077 != 0 {
		return "", false
	}
	data, err := io.ReadAll(io.LimitReader(f, 4097))
	defer clear(data)
	if err != nil || len(data) > 4096 {
		return "", false
	}
	dsn := strings.TrimSpace(string(data))
	return dsn, dsn != ""
}
func main() {
	if len(os.Args) != 2 || (os.Args[1] != "--check" && os.Args[1] != "--install") {
		log.Print("usage: production-migrate --check|--install")
		os.Exit(2)
	}
	dsn, ok := readDSN(os.Getenv("FWD_MIGRATION_DATABASE_URL_FILE"))
	if !ok {
		log.Print("migration secret unavailable or unsafe")
		os.Exit(1)
	}
	ctx, cancel := context.WithTimeout(context.Background(), 2*time.Minute)
	defer cancel()
	db, err := pgxpool.New(ctx, dsn)
	if err != nil {
		log.Print("migration database configuration rejected")
		os.Exit(1)
	}
	defer db.Close()
	// Never print database errors, which may contain connection details.
	if os.Args[1] == "--install" {
		if err = migrations.InstallProductionCandidate(ctx, db); err != nil {
			log.Print("candidate installation failed")
			os.Exit(1)
		}
	}
	if err = migrations.VerifyProductionCandidate(ctx, db); err != nil {
		log.Print("candidate verification failed")
		os.Exit(1)
	}
	log.Print("production candidate manifest verified; runtime activation remains disabled")
}
