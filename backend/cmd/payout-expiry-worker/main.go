// Releases expired pre-dispatch payout reservations. It cannot dispatch funds.
package main

import (
	"context"
	"io"
	"log"
	"os"
	"os/signal"
	"strings"
	"syscall"
	"time"

	"github.com/arashdm2020/FWD/backend/internal/dbrole"
	"github.com/arashdm2020/FWD/backend/internal/productionworker"
	"github.com/jackc/pgx/v5"
	"github.com/jackc/pgx/v5/pgxpool"
)

func readSecret(path string) (string, bool) {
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
	if err != nil || !os.SameFile(info, opened) || opened.Mode().Perm()&0077 != 0 {
		return "", false
	}
	b, err := io.ReadAll(io.LimitReader(f, 4097))
	defer clear(b)
	if err != nil || len(b) > 4096 {
		return "", false
	}
	s := strings.TrimSpace(string(b))
	return s, s != ""
}
func main() {
	dsn, ok := readSecret(os.Getenv("FWD_PAYOUT_EXPIRY_DATABASE_URL_FILE"))
	if !ok {
		log.Print("expiry database secret unavailable")
		os.Exit(1)
	}
	ctx, stop := signal.NotifyContext(context.Background(), os.Interrupt, syscall.SIGTERM)
	defer stop()
	ctx, end, err := productionworker.Authorize(ctx)
	if err != nil {
		log.Print("worker release authorization rejected")
		os.Exit(1)
	}
	defer end()
	cfg, err := pgxpool.ParseConfig(dsn)
	if err != nil {
		log.Print("expiry database configuration rejected")
		os.Exit(1)
	}
	cfg.MaxConns = 2
	cfg.AfterConnect = func(ctx context.Context, c *pgx.Conn) error {
		if _, err := c.Exec(ctx, "SET ROLE fwd_payout_expiry_runtime"); err != nil {
			return dbrole.ErrUnsafe
		}
		return dbrole.Validate(ctx, c, "fwd_payout_expiry_runtime")
	}
	pool, err := pgxpool.NewWithConfig(ctx, cfg)
	if err != nil {
		log.Print("expiry database unavailable")
		os.Exit(1)
	}
	defer pool.Close()
	ticker := time.NewTicker(30 * time.Second)
	defer ticker.Stop()
	for {
		for i := 0; i < 10; i++ {
			call, cancel := context.WithTimeout(ctx, 10*time.Second)
			var count int
			err = pool.QueryRow(call, "SELECT public.expire_production_wallet_payouts(100)").Scan(&count)
			cancel()
			if err != nil {
				log.Print("payout expiry unavailable")
				break
			}
			if count < 100 {
				break
			}
		}
		select {
		case <-ctx.Done():
			return
		case <-ticker.C:
		}
	}
}
