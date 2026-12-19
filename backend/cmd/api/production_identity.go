package main

import (
	"context"
	"errors"
	"log"
	"net/http"
	"os"
	"os/signal"
	"syscall"
	"time"

	"github.com/jackc/pgx/v5/pgxpool"

	"github.com/arashdm2020/FWD/backend/internal/finance"
	"github.com/arashdm2020/FWD/backend/internal/identity"
	"github.com/arashdm2020/FWD/backend/internal/server"
)

func runProductionIdentity(
	config server.Config,
	db *pgxpool.Pool,
) error {

	if config.Environment != "production" ||
		!config.ProductionIdentityOnly ||
		config.FixtureAuth ||
		config.TelegramBotToken == "" {

		return errors.New(
			"invalid production identity configuration",
		)
	}

	ctx, stop := signal.NotifyContext(
		context.Background(),
		os.Interrupt,
		syscall.SIGTERM,
	)
	defer stop()

	store := identity.Store{
		DB: db,
		Scope: identity.Scope{
			Environment: "production",
			Brand:       "fwd",
		},
	}

	workerDone := make(chan struct{})

	go func() {
		defer close(workerDone)

		ticker := time.NewTicker(time.Minute)
		defer ticker.Stop()

		for {
			select {
			case <-ctx.Done():
				return

			case <-ticker.C:
				cleanupCtx, cancel :=
					context.WithTimeout(ctx, 5*time.Second)

				if _, err := store.PurgeTelegramReplays(
					cleanupCtx,
				); err != nil {
					log.Print("identity replay cleanup failed")
				}

				_, err := db.Exec(cleanupCtx, `
                    DELETE FROM sessions
                    WHERE environment = 'production'
                      AND brand_id = 'fwd'
                      AND expires_at <= clock_timestamp()
                `)

				if err != nil {
					log.Print("session cleanup failed")
				}

				cancel()
			}
		}
	}()

	defer func() {
		stop()
		<-workerDone
	}()

	api := &http.Server{
		Addr: config.Addr,

		Handler: server.Handler(
			config,
			db,
			finance.VoucherStore{},
		),

		ReadHeaderTimeout: 5 * time.Second,
		ReadTimeout:       10 * time.Second,
		WriteTimeout:      15 * time.Second,
		IdleTimeout:       60 * time.Second,
		MaxHeaderBytes:    16 << 10,
	}

	done := make(chan error, 1)

	go func() {
		done <- api.ListenAndServe()
	}()

	log.Print("production identity-only service starting")

	select {
	case err := <-done:
		if errors.Is(err, http.ErrServerClosed) {
			return nil
		}

		return err

	case <-ctx.Done():
		shutdownCtx, cancel :=
			context.WithTimeout(
				context.Background(),
				15*time.Second,
			)

		defer cancel()

		return api.Shutdown(shutdownCtx)
	}
}
