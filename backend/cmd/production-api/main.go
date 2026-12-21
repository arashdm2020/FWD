// Explicitly authorized production entrypoint. The default API remains unchanged.
package main

import (
	"context"
	"fmt"
	"log"
	"net/http"
	"os"
	"os/signal"
	"syscall"
	"time"

	"github.com/arashdm2020/FWD/backend/internal/productionruntime"
	"github.com/arashdm2020/FWD/backend/internal/server"
	"github.com/arashdm2020/FWD/db/migrations"
)

func main() {
	if len(os.Args) == 2 && os.Args[1] == "--manifest-digest" {
		digest, err := migrations.ProductionManifestDigest()
		if err != nil {
			os.Exit(1)
		}
		fmt.Println(digest)
		return
	}
	if len(os.Args) != 1 {
		log.Print("unsupported command")
		os.Exit(1)
	}
	cfg, err := server.LoadReleaseConfig()
	if err != nil {
		log.Print("production configuration rejected")
		os.Exit(1)
	}
	ctx, stop := signal.NotifyContext(context.Background(), os.Interrupt, syscall.SIGTERM)
	defer stop()
	startup, cancel := context.WithTimeout(ctx, 30*time.Second)
	services, err := productionruntime.Open(startup, cfg)
	cancel()
	if err != nil {
		log.Print("production services unavailable")
		os.Exit(1)
	}
	defer services.Close()
	api := &http.Server{Addr: cfg.Addr, Handler: services.Handler, ReadHeaderTimeout: 5 * time.Second, ReadTimeout: 10 * time.Second, WriteTimeout: 15 * time.Second, IdleTimeout: 60 * time.Second, MaxHeaderBytes: 16 << 10}
	done := make(chan error, 1)
	go func() { done <- api.ListenAndServe() }()
	select {
	case <-ctx.Done():
	case err = <-done:
		if err != http.ErrServerClosed {
			log.Print("production listener failed")
			os.Exit(1)
		}
		return
	}
	shutdown, cancel := context.WithTimeout(context.Background(), 10*time.Second)
	defer cancel()
	if api.Shutdown(shutdown) != nil {
		log.Print("production shutdown incomplete")
		_ = api.Close()
	}
}
