package server

import (
	"net/http"
	"net/http/httptest"
	"strings"
	"testing"

	"github.com/arashdm2020/FWD/backend/internal/finance"
)

func TestProductionRouteIsolation(t *testing.T) {

	config := Config{
		Environment:            "production",
		FixtureAuth:            false,
		ProductionIdentityOnly: true,
		Origin:                 "https://fwd.foxwd.tech",
		TelegramBotToken:       "123456:synthetic-test-token",
	}

	handler := Handler(
		config,
		nil,
		finance.VoucherStore{},
	)

	tests := []struct {
		method string
		path   string
	}{
		{"GET", "/v1/wallet"},
		{"GET", "/v1/activity"},
		{"GET", "/v1/vouchers"},
		{"GET", "/v1/vip"},
		{"POST", "/v1/transfers/preview"},
		{"POST", "/v1/transfers/confirm"},
		{"POST", "/v1/vouchers/command"},
		{"POST", "/v1/vouchers/step-up"},
		{"POST", "/v1/vouchers/reveal"},
		{"GET", "/v1/treasury/payouts"},
		{"GET", "/v1/treasury/payouts/queue"},
		{"POST", "/v1/treasury/payouts/progress"},
		{"POST", "/v1/sandbox/sign-in/web"},
		{"POST", "/v1/sandbox/sign-in/telegram"},
		{"POST", "/v1/sandbox/sign-in/merchant"},
		{"POST", "/v1/sandbox/sign-in/observer"},
		{"POST", "/v1/sandbox/sign-in/recipient"},
	}

	for _, tc := range tests {
		t.Run(tc.method+" "+tc.path, func(t *testing.T) {

			request := httptest.NewRequest(
				tc.method,
				tc.path,
				strings.NewReader("{}"),
			)

			request.Header.Set("Origin", config.Origin)
			request.Header.Set(
				"Content-Type",
				"application/json",
			)

			response := httptest.NewRecorder()

			handler.ServeHTTP(response, request)

			if response.Code != http.StatusNotFound &&
				response.Code != http.StatusMethodNotAllowed {

				t.Fatalf(
					"unexpected route status: %d",
					response.Code,
				)
			}
		})
	}

	t.Run("reject invalid Telegram identity", func(t *testing.T) {

		request := httptest.NewRequest(
			"POST",
			"/v1/auth/telegram",
			strings.NewReader(
				`{"initData":"invalid","username":""}`,
			),
		)

		request.Header.Set("Origin", config.Origin)
		request.Header.Set(
			"Content-Type",
			"application/json",
		)

		response := httptest.NewRecorder()

		handler.ServeHTTP(response, request)

		if response.Code != http.StatusUnauthorized {
			t.Fatalf(
				"unexpected authentication status: %d",
				response.Code,
			)
		}
	})

	t.Run("reject foreign origin", func(t *testing.T) {

		request := httptest.NewRequest(
			"POST",
			"/v1/auth/telegram",
			strings.NewReader("{}"),
		)

		request.Header.Set(
			"Origin",
			"https://invalid.example",
		)

		request.Header.Set(
			"Content-Type",
			"application/json",
		)

		response := httptest.NewRecorder()

		handler.ServeHTTP(response, request)

		if response.Code != http.StatusForbidden {
			t.Fatalf(
				"unexpected origin status: %d",
				response.Code,
			)
		}
	})
}
