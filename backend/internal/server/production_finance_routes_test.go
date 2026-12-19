package server

import (
	"net/http"
	"net/http/httptest"
	"strings"
	"testing"

	"github.com/arashdm2020/FWD/backend/internal/finance"
)

func TestProductionFinancialRouteIsolation(t *testing.T) {
	config := Config{
		Environment:            "production",
		Origin:                 "https://fwd.example",
		ProductionIdentityOnly: true,
		TelegramBotToken:       "test-only-token",
	}

	enabled := buildHandler(
		config, nil, finance.VoucherStore{}, true,
	)

	disabled := Handler(
		config, nil, finance.VoucherStore{},
	)

	request := func(
		handler http.Handler,
		method, path, origin string,
	) int {
		req := httptest.NewRequest(
			method, path, strings.NewReader("{}"),
		)

		req.Header.Set("Origin", origin)
		req.Header.Set(
			"Content-Type", "application/json",
		)

		recorder := httptest.NewRecorder()
		handler.ServeHTTP(recorder, req)

		return recorder.Code
	}

	assertDisabled := func(status int, path string) {
		t.Helper()

		if status != http.StatusNotFound &&
			status != http.StatusMethodNotAllowed {
			t.Fatalf(
				"unexpected route exposure: %s (%d)",
				path, status,
			)
		}
	}

	routes := []struct {
		method string
		path   string
	}{
		{"GET", "/v1/wallet"},
		{"GET", "/v1/recipients/resolve"},
		{"POST", "/v1/transfers/preview"},
		{"POST", "/v1/transfers/confirm"},
		{"GET", "/v1/activity"},
		{"GET", "/v1/receipt"},
	}

	for _, route := range routes {
		t.Run(route.path, func(t *testing.T) {
			got := request(
				enabled,
				route.method,
				route.path,
				config.Origin,
			)

			if got != http.StatusUnauthorized {
				t.Fatalf(
					"expected 401, got %d", got,
				)
			}

			assertDisabled(
				request(
					disabled,
					route.method,
					route.path,
					config.Origin,
				),
				route.path,
			)
		})
	}

	for _, route := range []struct {
		method string
		path   string
	}{
		{"GET", "/v1/vouchers"},
		{"GET", "/v1/vip"},
		{"POST", "/v1/vouchers/command"},
		{"POST", "/v1/vouchers/step-up"},
		{"POST", "/v1/sandbox/sign-in/web"},
		{"POST", "/v1/sandbox/sign-in/telegram"},
	} {
		assertDisabled(
			request(
				enabled,
				route.method,
				route.path,
				config.Origin,
			),
			route.path,
		)
	}

	got := request(
		enabled,
		"POST",
		"/v1/transfers/confirm",
		"https://untrusted.example",
	)

	if got != http.StatusForbidden {
		t.Fatalf("cross-origin request accepted: %d", got)
	}

	invalidConfigs := []Config{
		config,
		config,
		config,
	}

	invalidConfigs[0].FixtureAuth = true
	invalidConfigs[1].TelegramBotToken = ""
	invalidConfigs[2].ProductionIdentityOnly = false

	for _, invalid := range invalidConfigs {
		handler := buildHandler(
			invalid, nil, finance.VoucherStore{}, true,
		)

		assertDisabled(
			request(
				handler,
				"GET",
				"/v1/wallet",
				config.Origin,
			),
			"/v1/wallet",
		)
	}
}
