package main

import (
	"context"
	"errors"
	"log"
	"net/http"
	"os"
	"os/signal"
	"strings"
	"syscall"
	"time"

	"github.com/jackc/pgx/v5"
	"github.com/jackc/pgx/v5/pgxpool"

	"github.com/arashdm2020/FWD/backend/internal/identity"
	"github.com/arashdm2020/FWD/backend/internal/passkey"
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

	var passkeys *passkey.Service
	if path := os.Getenv("FWD_PASSKEY_DATABASE_URL_FILE"); path != "" {
		info, err := os.Lstat(path)
		if err != nil || !info.Mode().IsRegular() || info.Mode().Perm()&0077 != 0 {
			return errors.New("unsafe passkey database secret")
		}
		data, err := os.ReadFile(path)
		if err != nil || len(data) > 4096 {
			return errors.New("passkey database secret unavailable")
		}
		cfg, err := pgxpool.ParseConfig(strings.TrimSpace(string(data)))
		clear(data)
		if err != nil {
			return errors.New("invalid passkey database configuration")
		}
		cfg.AfterConnect = func(ctx context.Context, conn *pgx.Conn) error {
			_, err := conn.Exec(ctx, "SET ROLE fwd_passkey_service")
			return err
		}
		cfg.MaxConns = 4
		pool, err := pgxpool.NewWithConfig(ctx, cfg)
		if err != nil {
			return errors.New("passkey database unavailable")
		}
		defer pool.Close()
		check, stopCheck := context.WithTimeout(ctx, 5*time.Second)
		passkeys, err = passkey.New(check, pool, config.Origin)
		stopCheck()
		if err != nil {
			return errors.New("passkey service unavailable")
		}
	}
	api := &http.Server{
		Addr: config.Addr,

		Handler: server.HandlerWithPasskeys(config, db, passkeys),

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
