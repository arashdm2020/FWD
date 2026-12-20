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

	"github.com/arashdm2020/FWD/backend/internal/finance"
	"github.com/arashdm2020/FWD/backend/internal/identity"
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
	// Live provider configuration is explicit and fail-closed in this build.
	switch os.Getenv("FWD_PAYOUT_MODE") {
	case "", "sandbox":
	case "owner":
		if os.Getenv("FWD_OWNER_PAYOUT_RPC_URL") == "" || os.Getenv("FWD_OWNER_RATE_API_URL") == "" {
			return errors.New("owner payout mode requires RPC and rate API configuration")
		}
		return errors.New("owner payout adapters are not enabled in the Sandbox build")
	default:
		return errors.New("invalid payout mode")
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
		if err := migrations.ApplyForEnvironment(startup, db, config.Environment); err != nil {
			return errors.New("database migration failed")
		}
		return nil
	}
	if len(os.Args) != 1 {
		return errors.New("unsupported command")
	}
	keyPath := os.Getenv("FWD_VOUCHER_KEY_FILE")
	if keyPath == "" {
		keyPath = ".fwd/sandbox.key"
	}
	if config.Environment == "production" {
		return runProductionIdentity(config, db)
	}

	keys, err := finance.LoadSandboxVoucherKeys(keyPath)
	if err != nil {
		return errors.New("could not initialize Sandbox voucher keys")
	}
	vouchers := finance.VoucherStore{Store: finance.Store{DB: db, Scope: identity.Scope{Environment: config.Environment, Brand: "fwd"}}, Keys: keys}
	vouchers.DispatchDisabled = os.Getenv("FWD_DISABLE_PAYOUT_DISPATCH") == "true"
	if keyFile := os.Getenv("FWD_SANDBOX_TRON_OFFLINE_SIGNING_KEY_FILE"); keyFile != "" {
		if os.Getenv("FWD_SANDBOX_PAYOUT_SIGNING_KEY_FILE") != "" {
			return errors.New("select one Sandbox signing mode")
		}
		wallet := os.Getenv("FWD_SANDBOX_PAYOUT_WALLET")
		switch os.Getenv("FWD_SANDBOX_TRON_PAYOUT_ASSET") {
		case "", "SIM-USDT":
			vouchers.DirectPayout, err = finance.LoadSandboxTronPayout(vouchers.Store, wallet, os.Getenv("FWD_SANDBOX_TRON_TOKEN_CONTRACT"), keyFile)
		case "SIM-TRX":
			if os.Getenv("FWD_SANDBOX_TRON_TOKEN_CONTRACT") != "" {
				return errors.New("native TRX payout does not accept a token contract")
			}
			vouchers.DirectPayout, err = finance.LoadSandboxNativeTronPayout(vouchers.Store, wallet, keyFile)
		default:
			return errors.New("unsupported Sandbox TRON payout asset")
		}

		if err != nil {
			return errors.New("invalid offline TRON signing configuration")
		}
	} else if keyFile := os.Getenv("FWD_SANDBOX_PAYOUT_SIGNING_KEY_FILE"); keyFile != "" {
		vouchers.DirectPayout, err = finance.LoadSandboxDirectPayout(vouchers.Store, os.Getenv("FWD_SANDBOX_PAYOUT_WALLET"), keyFile)
		if err != nil {
			return errors.New("invalid Sandbox payout signing configuration")
		}
	}

	if !config.PrivateReadOnly {
		workerDone := make(chan struct{})
		workerCtx, stopWorker := context.WithCancel(ctx)
		go func() { defer close(workerDone); runVoucherSchedule(workerCtx, vouchers) }()
		defer func() { stopWorker(); <-workerDone }()
	}
	listener, err := net.Listen("tcp", config.Addr)
	if err != nil {
		return errors.New("cannot open API listener")
	}
	api := &http.Server{
		Handler:           server.Handler(config, db, vouchers),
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

func runVoucherSchedule(ctx context.Context, store finance.VoucherStore) {
	ticker := time.NewTicker(15 * time.Second)
	defer ticker.Stop()
	for {
		runCtx, cancel := context.WithTimeout(ctx, 5*time.Second)
		err := store.RunDue(runCtx)
		cancel()
		if err != nil && ctx.Err() == nil {
			slog.Warn("Sandbox voucher schedule did not complete")
		}
		merchant := finance.MerchantStore{VoucherStore: store}
		runCtx, cancel = context.WithTimeout(ctx, 5*time.Second)
		err = merchant.RunMerchantRefunds(runCtx)
		cancel()
		if err != nil && ctx.Err() == nil {
			slog.Warn("Sandbox refund schedule did not complete")
		}
		runCtx, cancel = context.WithTimeout(ctx, 5*time.Second)
		err = merchant.RunMerchantDelivery(runCtx)
		cancel()
		if err != nil && ctx.Err() == nil {
			slog.Warn("Sandbox webhook schedule did not complete")
		}

		runCtx, cancel = context.WithTimeout(ctx, 5*time.Second)
		err = store.RunDuePayouts(runCtx)
		cancel()
		if err != nil && ctx.Err() == nil {
			slog.Warn("Sandbox payout schedule did not complete")
		}

		runCtx, cancel = context.WithTimeout(ctx, 5*time.Second)
		err = store.RunDueReconciliation(runCtx)
		cancel()
		if err != nil && ctx.Err() == nil {
			slog.Warn("Sandbox reconciliation schedule did not complete")
		}

		select {
		case <-ctx.Done():
			return
		case <-ticker.C:
		}
	}
}
