package server

import (
	"encoding/json"
	"errors"
	"io"
	"mime"
	"net/http"

	"github.com/arashdm2020/FWD/backend/internal/finance"
	"github.com/jackc/pgx/v5"
)

func (api API) financialRoutes(mux *http.ServeMux) {
	mux.HandleFunc("GET /v1/wallet", api.financial(func(w http.ResponseWriter, r *http.Request, actor string) {
		if api.finance.Environment == "production" {
			cookie, err := r.Cookie(cookieName)
			if err != nil {
				failure(w, 401, "unauthenticated")
				return
			}
			var result []finance.Balance
			err = api.finance.ProductionRead(r.Context(), cookie.Value, "wallet", "", &result)
			financialResponse(w, 200, result, err)
			return
		}
		result, err := api.finance.Wallet(r.Context(), actor)
		financialResponse(w, 200, result, err)
	}))
	mux.HandleFunc("GET /v1/recipients/resolve", api.financial(func(w http.ResponseWriter, r *http.Request, actor string) {
		if api.finance.Environment == "production" {
			cookie, err := r.Cookie(cookieName)
			if err != nil {
				failure(w, 401, "unauthenticated")
				return
			}
			var result finance.Party
			err = api.finance.ProductionRead(r.Context(), cookie.Value, "resolve", r.URL.Query().Get("recipient"), &result)
			financialResponse(w, 200, result, err)
			return
		}
		result, err := api.finance.Resolve(r.Context(), actor, r.URL.Query().Get("recipient"))
		financialResponse(w, 200, result, err)
	}))
	mux.HandleFunc("POST /v1/transfers/preview", api.financial(func(w http.ResponseWriter, r *http.Request, actor string) {
		var input struct {
			RecipientID string `json:"recipientId"`
			Currency    string `json:"currency"`
			Amount      string `json:"amount"`
		}
		if !decodeFinancial(w, r, &input) {
			return
		}
		if api.finance.Environment == "production" {
			cookie, err := r.Cookie(cookieName)
			if err != nil {
				failure(w, 401, "unauthenticated")
				return
			}

			result, err := api.finance.ProductionPreview(
				r.Context(), cookie.Value,
				input.RecipientID,
				input.Currency,
				input.Amount,
			)

			financialResponse(w, 201, result, err)
			return
		}

		result, err := api.finance.Preview(r.Context(), actor, input.RecipientID, input.Currency, input.Amount)
		financialResponse(w, 201, result, err)
	}))
	mux.HandleFunc("POST /v1/transfers/confirm", api.financial(func(w http.ResponseWriter, r *http.Request, actor string) {
		var input struct {
			PreviewID string `json:"previewId"`
		}
		if !decodeFinancial(w, r, &input) {
			return
		}
		if api.finance.Environment == "production" {
			cookie, err := r.Cookie(cookieName)
			if err != nil {
				failure(w, 401, "unauthenticated")
				return
			}

			result, err := api.finance.ProductionConfirm(
				r.Context(), cookie.Value,
				input.PreviewID,
				r.Header.Get("Idempotency-Key"),
			)

			financialResponse(w, 200, result, err)
			return
		}

		result, err := api.finance.Confirm(r.Context(), actor, input.PreviewID, r.Header.Get("Idempotency-Key"))
		financialResponse(w, 200, result, err)
	}))
	mux.HandleFunc("GET /v1/activity", api.financial(func(w http.ResponseWriter, r *http.Request, actor string) {
		if api.finance.Environment == "production" {
			cookie, err := r.Cookie(cookieName)
			if err != nil {
				failure(w, 401, "unauthenticated")
				return
			}
			result := []finance.Receipt{}
			err = api.finance.ProductionRead(r.Context(), cookie.Value, "activity", r.URL.Query().Get("reference"), &result)
			financialResponse(w, 200, result, err)
			return
		}
		result, err := api.finance.Activity(r.Context(), actor, r.URL.Query().Get("reference"))
		if result == nil {
			result = []finance.Receipt{}
		}
		financialResponse(w, 200, result, err)
	}))
	mux.HandleFunc("GET /v1/receipt", api.financial(func(w http.ResponseWriter, r *http.Request, actor string) {
		if api.finance.Environment == "production" {
			cookie, err := r.Cookie(cookieName)
			if err != nil {
				failure(w, 401, "unauthenticated")
				return
			}
			var result finance.Receipt
			err = api.finance.ProductionRead(r.Context(), cookie.Value, "receipt", r.URL.Query().Get("reference"), &result)
			financialResponse(w, 200, result, err)
			return
		}
		result, err := api.finance.Receipt(r.Context(), actor, r.URL.Query().Get("reference"))
		financialResponse(w, 200, result, err)
	}))
}

func (api API) financial(handler func(http.ResponseWriter, *http.Request, string)) http.HandlerFunc {
	return func(w http.ResponseWriter, r *http.Request) {
		cookie, err := r.Cookie(cookieName)
		if err != nil {
			failure(w, 401, "unauthenticated")
			return
		}
		profile, err := api.store.Profile(r.Context(), cookie.Value)
		if errors.Is(err, pgx.ErrNoRows) {
			failure(w, 401, "unauthenticated")
			return
		}
		if err != nil {
			failure(w, 503, "unavailable")
			return
		}
		handler(w, r, profile.ID)
	}
}

func decodeFinancial(w http.ResponseWriter, r *http.Request, target any) bool {
	return decodeJSONLimit(w, r, target, 4096)
}

func decodeJSONLimit(w http.ResponseWriter, r *http.Request, target any, limit int64) bool {
	mediaType, _, err := mime.ParseMediaType(r.Header.Get("Content-Type"))
	if err != nil || mediaType != "application/json" {
		failure(w, 415, "invalid_content_type")
		return false
	}
	decoder := json.NewDecoder(http.MaxBytesReader(w, r.Body, limit))
	decoder.DisallowUnknownFields()
	if decoder.Decode(target) != nil || decoder.Decode(new(any)) != io.EOF {
		failure(w, 400, "invalid_transfer")
		return false
	}
	return true
}

func financialResponse(w http.ResponseWriter, status int, value any, err error) {
	switch {
	case err == nil:
		write(w, status, value)
	case errors.Is(err, finance.ErrUnauthenticated):
		failure(w, 401, "unauthenticated")
	case errors.Is(err, finance.ErrInvalid):
		failure(w, 422, "invalid_transfer")
	case errors.Is(err, finance.ErrMissing):
		failure(w, 404, "not_found")
	case errors.Is(err, finance.ErrFunds):
		failure(w, 422, "insufficient_funds")
	case errors.Is(err, finance.ErrStale):
		failure(w, 409, "stale_preview")
	case errors.Is(err, finance.ErrConsumed):
		failure(w, 409, "preview_consumed")
	case errors.Is(err, finance.ErrConflict):
		failure(w, 409, "idempotency_conflict")
	case errors.Is(err, finance.ErrPolicy):
		failure(w, 503, "policy_unavailable")
	default:
		failure(w, 503, "unavailable")
	}
}
