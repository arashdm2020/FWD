package main

import (
	"context"
	"log"
	"os"
	"os/signal"
	"syscall"
	"time"

	"github.com/arashdm2020/FWD/backend/internal/dbrole"
	"github.com/arashdm2020/FWD/backend/internal/finance"
	"github.com/jackc/pgx/v5"
	"github.com/jackc/pgx/v5/pgxpool"
)

func main() {
	if os.Getenv("FWD_WEBHOOK_WORKER_ENABLED") != "true" {
		log.Print("webhook worker disabled")
		return
	}
	worker, err := finance.LoadProductionWebhookWorker(os.Getenv("FWD_WEBHOOK_DESTINATIONS_FILE"))
	if err != nil {
		log.Print("webhook configuration unavailable")
		os.Exit(1)
	}
	ctx, stop := signal.NotifyContext(context.Background(), os.Interrupt, syscall.SIGTERM)
	defer stop()
	cfg, err := pgxpool.ParseConfig(os.Getenv("DATABASE_URL"))
	if err != nil || os.Getenv("DATABASE_URL") == "" {
		log.Print("worker database configuration unavailable")
		os.Exit(1)
	}
	cfg.AfterConnect = func(ctx context.Context, c *pgx.Conn) error {
		if _, err := c.Exec(ctx, "SET ROLE fwd_merchant_delivery_worker"); err != nil {
			return err
		}
		return dbrole.Validate(ctx, c, "fwd_merchant_delivery_worker")
	}
	cfg.MaxConns = 2
	db, err := pgxpool.NewWithConfig(ctx, cfg)
	if err != nil {
		log.Print("worker database unavailable")
		os.Exit(1)
	}
	defer db.Close()
	for ctx.Err() == nil {
		attempt, cancel := context.WithTimeout(ctx, 25*time.Second)
		processed, err := worker.RunOnce(attempt, db)
		cancel()
		if err != nil {
			log.Print("webhook delivery attempt failed")
		}
		if processed && err == nil {
			continue
		}
		select {
		case <-ctx.Done():
		case <-time.After(2 * time.Second):
		}
	}
}
