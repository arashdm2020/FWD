package server

import (
	"net/http"
	"net/http/httptest"
	"testing"

	"github.com/arashdm2020/FWD/backend/internal/finance"
	"github.com/arashdm2020/FWD/backend/internal/identity"
)

func TestGatedProductionVoucherRoutes(t *testing.T) {
	cfg := Config{Environment: "production", Origin: "https://fwd.example",
		ProductionIdentityOnly: true, TelegramBotToken: "test-only-token"}
	store := &finance.ProductionVoucherStore{Store: finance.Store{
		Scope: identity.Scope{Environment: "production", Brand: "fwd"},
	}}
	for _, tc := range []struct {
		method, path string
	}{
		{"GET", "/v1/vouchers"},
		{"POST", "/v1/vouchers/command"},
		{"POST", "/v1/vouchers/preview"},
		{"GET", "/v1/vouchers/history"},
		{"GET", "/v1/vouchers/inbox"},
		{"GET", "/v1/vouchers/notices"},
	} {
		for _, enabled := range []bool{false, true} {
			handler := buildHandlerWithProductionVouchers(cfg, nil, finance.VoucherStore{}, enabled, store)
			req := httptest.NewRequest(tc.method, tc.path, nil)
			req.Header.Set("Origin", cfg.Origin)
			res := httptest.NewRecorder()
			handler.ServeHTTP(res, req)
			if enabled && res.Code != http.StatusUnauthorized {
				t.Fatalf("%s: enabled route without session got %d", tc.path, res.Code)
			}
			if !enabled && res.Code != http.StatusMethodNotAllowed && res.Code != http.StatusNotFound {
				t.Fatalf("%s: disabled route got %d", tc.path, res.Code)
			}
		}
	}
}
