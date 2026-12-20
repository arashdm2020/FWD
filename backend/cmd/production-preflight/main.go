// Verifies service configuration and the installed manifest without serving traffic.
package main

import (
	"context"
	"log"
	"net/http"
	"net/http/httptest"
	"os"
	"time"

	"github.com/arashdm2020/FWD/backend/internal/productionruntime"
	"github.com/arashdm2020/FWD/backend/internal/server"
)

func main() {
	c, err := server.LoadPreflightConfig()
	if err != nil {
		log.Print("production configuration rejected")
		os.Exit(1)
	}
	ctx, cancel := context.WithTimeout(context.Background(), 30*time.Second)
	defer cancel()
	services, err := productionruntime.Open(ctx, c)
	if err != nil {
		log.Print("production preflight failed")
		os.Exit(1)
	}
	defer services.Close()
	for _, path := range []string{"/healthz", "/readyz"} {
		req := httptest.NewRequest(http.MethodGet, path, nil)
		rec := httptest.NewRecorder()
		services.Handler.ServeHTTP(rec, req)
		if rec.Code != http.StatusOK {
			log.Print("production readiness failed")
			os.Exit(1)
		}
	}
	log.Print("production configuration and manifest verified; no listener started")
}
