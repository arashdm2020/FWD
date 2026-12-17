package main

import (
	"context"
	"errors"
	"log/slog"
	"net"
	"net/http"
	"os"
	"os/signal"
	"syscall"
	"time"

	"github.com/arashdm2020/FWD/backend/internal/server"
	"github.com/arashdm2020/FWD/db/migrations"
	"github.com/jackc/pgx/v5/pgxpool"
)

func main() {
	slog.SetDefault(slog.New(slog.NewJSONHandler(os.Stdout, nil)))
	if err := run(); err != nil {
		slog.Error("startup or server failure", "reason", err.Error())
		os.Exit(1)
	}
}

func run() error {
	config, err := server.LoadConfig()
	if err != nil {
		return err
	}
	ctx, cancel := signal.NotifyContext(context.Background(), os.Interrupt, syscall.SIGTERM)
	defer cancel()
	startup, stopStartup := context.WithTimeout(ctx, 20*time.Second)
	defer stopStartup()
	db, err := pgxpool.New(startup, config.DatabaseURL)
	if err != nil {
		return errors.New("database configuration rejected")
	}
	defer db.Close()
	if len(os.Args) == 2 && os.Args[1] == "migrate" {
		if err := migrations.Apply(startup, db); err != nil {
			return errors.New("database migration failed")
		}
		return nil
	}
	if len(os.Args) != 1 {
		return errors.New("unsupported command")
	}
	listener, err := net.Listen("tcp", config.Addr)
	if err != nil {
		return errors.New("cannot open API listener")
	}
	api := &http.Server{
		Handler:           server.Handler(config, db),
		ReadHeaderTimeout: 3 * time.Second, ReadTimeout: 8 * time.Second,
		WriteTimeout: 10 * time.Second, IdleTimeout: 30 * time.Second, MaxHeaderBytes: 16 << 10,
	}
	done := make(chan error, 1)
	go func() { done <- api.Serve(listener) }()
	select {
	case err := <-done:
		if !errors.Is(err, http.ErrServerClosed) {
			return errors.New("API listener failed")
		}
		return nil
	case <-ctx.Done():
		shutdown, cancel := context.WithTimeout(context.Background(), 10*time.Second)
		defer cancel()
		return api.Shutdown(shutdown)
	}
}
