package server

import (
	"errors"
	"net/http"

	"github.com/arashdm2020/FWD/backend/internal/finance"
)

func (api API) voucherRoutes(mux *http.ServeMux) {
	mux.HandleFunc("GET /v1/vouchers", api.financial(func(w http.ResponseWriter, r *http.Request, actor string) {
		result, err := api.vouchers.List(r.Context(), actor)
		if result == nil {
			result = []finance.Voucher{}
		}
		voucherResponse(w, result, err)
	}))
	mux.HandleFunc("GET /v1/vouchers/inbox", api.financial(func(w http.ResponseWriter, r *http.Request, actor string) {
		result, err := api.vouchers.Inbox(r.Context(), actor)
		if result == nil {
			result = []finance.VoucherInboxItem{}
		}
		voucherResponse(w, result, err)
	}))
	mux.HandleFunc("GET /v1/vouchers/notices", api.financial(func(w http.ResponseWriter, r *http.Request, actor string) {
		result, err := api.vouchers.Notices(r.Context(), actor)
		if result == nil {
			result = []finance.VoucherNotice{}
		}
		voucherResponse(w, result, err)
	}))
	mux.HandleFunc("GET /v1/vouchers/history", api.financial(func(w http.ResponseWriter, r *http.Request, actor string) {
		ref := r.URL.Query().Get("reference")
		result, err := api.vouchers.History(r.Context(), actor, ref)
		if result == nil {
			result = []finance.VoucherHistory{}
		}
		if err == nil && ref != "" && len(result) == 0 {
			voucherResponse(w, nil, finance.ErrMissing)
			return
		}
		voucherResponse(w, result, err)
	}))
	mux.HandleFunc("GET /v1/vip", api.financial(func(w http.ResponseWriter, r *http.Request, actor string) {
		result, err := api.vouchers.VIP(r.Context(), actor)
		voucherResponse(w, result, err)
	}))
	mux.HandleFunc("POST /v1/vouchers/preview", api.financial(func(w http.ResponseWriter, r *http.Request, actor string) {
		var input finance.VoucherPreviewInput
		if !decodeFinancial(w, r, &input) {
			return
		}
		if err := api.vouchers.Rate(r.Context(), actor, "preview", 30); err != nil {
			voucherResponse(w, nil, err)
			return
		}
		result, err := api.vouchers.PreviewVoucher(r.Context(), actor, input)
		voucherResponse(w, result, err)
	}))
	mux.HandleFunc("POST /v1/vouchers/command", api.financial(func(w http.ResponseWriter, r *http.Request, actor string) {
		var input finance.VoucherCommand
		if !decodeFinancial(w, r, &input) {
			return
		}
		if input.Action == "claim" {
			if err := api.vouchers.Rate(r.Context(), actor, "claim", 8); err != nil {
				voucherResponse(w, nil, err)
				return
			}
		}
		session, _ := r.Cookie(cookieName)
		result, err := api.vouchers.Command(r.Context(), actor, session.Value, r.Header.Get("Idempotency-Key"), input)
		voucherResponse(w, result, err)
	}))
	mux.HandleFunc("POST /v1/vouchers/step-up", api.financial(func(w http.ResponseWriter, r *http.Request, actor string) {
		var input struct {
			Confirmed bool `json:"confirmed"`
		}
		if !decodeFinancial(w, r, &input) {
			return
		}
		if err := api.vouchers.Rate(r.Context(), actor, "step-up", 8); err != nil {
			voucherResponse(w, nil, err)
			return
		}
		session, _ := r.Cookie(cookieName)
		err := api.vouchers.StepUp(r.Context(), actor, session.Value, input.Confirmed)
		if err != nil {
			voucherResponse(w, nil, err)
			return
		}
		w.WriteHeader(http.StatusNoContent)
	}))
	mux.HandleFunc("POST /v1/vouchers/reveal", api.financial(func(w http.ResponseWriter, r *http.Request, actor string) {
		var input struct {
			VoucherID string `json:"voucherId"`
		}
		if !decodeFinancial(w, r, &input) {
			return
		}
		if err := api.vouchers.Rate(r.Context(), actor, "reveal", 8); err != nil {
			voucherResponse(w, nil, err)
			return
		}
		session, _ := r.Cookie(cookieName)
		code, err := api.vouchers.Reveal(r.Context(), actor, session.Value, input.VoucherID)
		voucherResponse(w, map[string]string{"code": code}, err)
	}))
}

func voucherResponse(w http.ResponseWriter, value any, err error) {
	switch {
	case errors.Is(err, finance.ErrRestricted):
		failure(w, 403, "voucher_restricted")
	case errors.Is(err, finance.ErrStepUp):
		failure(w, 403, "voucher_step_up_required")
	case errors.Is(err, finance.ErrRate):
		w.Header().Set("Retry-After", "60")
		failure(w, 429, "voucher_rate_limited")
	case errors.Is(err, finance.ErrWindow):
		failure(w, 409, "voucher_window_closed")
	case errors.Is(err, finance.ErrConsumed):
		failure(w, 409, "voucher_disposed")
	case errors.Is(err, finance.ErrLimit):
		failure(w, 422, "voucher_limit")
	case errors.Is(err, finance.ErrInvalid):
		failure(w, 422, "invalid_voucher")
	default:
		financialResponse(w, 200, value, err)
	}
}
