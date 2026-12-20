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
	"github.com/arashdm2020/FWD/backend/internal/productionworker"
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
	ctx, end, err := productionworker.Authorize(ctx)
	if err != nil {
		log.Print("worker release authorization rejected")
		os.Exit(1)
	}
	defer end()
	db, err := dbrole.OpenFile(ctx, os.Getenv("FWD_WEBHOOK_DATABASE_URL_FILE"), "fwd_merchant_delivery_worker")
	if err != nil {
		log.Print("worker database configuration unavailable")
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
