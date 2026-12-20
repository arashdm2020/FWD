package server

import (
	"errors"
	"net/http"
	"strings"

	"github.com/arashdm2020/FWD/backend/internal/finance"
)

func (api API) productionMerchantRoutes(mux *http.ServeMux, store *finance.ProductionVoucherStore) {
	reply := func(w http.ResponseWriter, result any, err error) {
		if errors.Is(err, finance.ErrUnauthenticated) {
			failure(w, http.StatusUnauthorized, "unauthenticated")
			return
		}
		if errors.Is(err, finance.ErrRate) {
			w.Header().Set("Retry-After", "60")
			failure(w, http.StatusTooManyRequests, "rate_limited")
			return
		}
		merchantReply(w, result, err)
	}
	for _, route := range []string{"orders", "redemptions", "refunds", "withdrawals", "withdrawal-cancel"} {
		mux.HandleFunc("POST /v1/merchant/"+route, func(w http.ResponseWriter, r *http.Request) {
			token, ok := strings.CutPrefix(r.Header.Get("Authorization"), "Bearer ")
			if !ok {
				reply(w, nil, finance.ErrMerchantAuth)
				return
			}
			var input finance.MerchantCommand
			if !decodeFinancial(w, r, &input) {
				return
			}
			result, err := store.MerchantCommand(r.Context(), token, route, r.Header.Get("Idempotency-Key"), input)
			reply(w, result, err)
		})
	}
	for _, route := range []struct{ pattern, view, field string }{
		{"GET /v1/merchant/authorization", "authorization", "orderId"},
		{"GET /v1/merchant/transactions/{reference}", "transaction", "reference"},
		{"GET /v1/merchant/operations/{operation}", "operation", "operation"},
	} {
		mux.HandleFunc(route.pattern, func(w http.ResponseWriter, r *http.Request) {
			token, ok := strings.CutPrefix(r.Header.Get("Authorization"), "Bearer ")
			if !ok {
				reply(w, nil, finance.ErrMerchantAuth)
				return
			}
			value := r.PathValue(route.field)
			if route.view == "authorization" {
				value = r.URL.Query().Get(route.field)
			}
			result, err := store.MerchantRead(r.Context(), token, route.view, value)
			reply(w, result, err)
		})
	}
	for _, route := range []struct{ pattern, action string }{
		{"GET /v1/checkout/{order}", "read"},
		{"POST /v1/checkout/{order}/preview", "preview"},
		{"POST /v1/checkout/{order}/confirm", "confirm"},
	} {
		mux.HandleFunc(route.pattern, func(w http.ResponseWriter, r *http.Request) {
			session, err := r.Cookie(cookieName)
			if err != nil {
				failure(w, http.StatusUnauthorized, "unauthenticated")
				return
			}
			var related string
			if route.action == "preview" {
				var input struct {
					VoucherID string `json:"voucherId"`
					Code      string `json:"code"`
				}
				if !decodeFinancial(w, r, &input) {
					return
				}
				if input.Code != "" && input.VoucherID != "" {
					reply(w, nil, finance.ErrInvalid)
					return
				}
				related = input.VoucherID
				if input.Code != "" {
					related, err = store.CheckoutCode(r.Context(), session.Value, input.Code)
					if err != nil {
						reply(w, nil, err)
						return
					}
				}
			} else if route.action == "confirm" {
				var input struct {
					QuoteID string `json:"quoteId"`
				}
				if !decodeFinancial(w, r, &input) {
					return
				}
				related = input.QuoteID
			}
			result, err := store.Checkout(r.Context(), session.Value, r.PathValue("order"), route.action, related)
			reply(w, result, err)
		})
	}
}
