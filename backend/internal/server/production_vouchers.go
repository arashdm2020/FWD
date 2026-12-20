package server

import (
	"net/http"

	"github.com/arashdm2020/FWD/backend/internal/finance"
)

// Only the gated production router calls this registration function. All
// mutations and inventory reads independently authenticate at the SQL boundary.
func (api API) productionVoucherRoutes(mux *http.ServeMux, store *finance.ProductionVoucherStore) {
	mux.HandleFunc("GET /v1/vouchers", func(w http.ResponseWriter, r *http.Request) {
		session, err := r.Cookie(cookieName)
		if err != nil {
			failure(w, 401, "unauthenticated")
			return
		}
		result, err := store.List(r.Context(), session.Value)
		if result == nil {
			result = []finance.Voucher{}
		}
		voucherResponse(w, result, err)
	})
	mux.HandleFunc("GET /v1/vouchers/inbox", func(w http.ResponseWriter, r *http.Request) {
		session, err := r.Cookie(cookieName)
		if err != nil {
			failure(w, 401, "unauthenticated")
			return
		}
		result, err := store.Inbox(r.Context(), session.Value)
		voucherResponse(w, result, err)
	})
	mux.HandleFunc("GET /v1/vouchers/notices", func(w http.ResponseWriter, r *http.Request) {
		session, err := r.Cookie(cookieName)
		if err != nil {
			failure(w, 401, "unauthenticated")
			return
		}
		result, err := store.Notices(r.Context(), session.Value)
		voucherResponse(w, result, err)
	})
	mux.HandleFunc("GET /v1/vouchers/history", func(w http.ResponseWriter, r *http.Request) {
		session, err := r.Cookie(cookieName)
		if err != nil {
			failure(w, 401, "unauthenticated")
			return
		}
		result, err := store.History(r.Context(), session.Value, r.URL.Query().Get("reference"))
		voucherResponse(w, result, err)
	})
	mux.HandleFunc("POST /v1/vouchers/reveal", func(w http.ResponseWriter, r *http.Request) {
		session, err := r.Cookie(cookieName)
		if err != nil {
			failure(w, 401, "unauthenticated")
			return
		}
		var input struct {
			VoucherID string `json:"voucherId"`
		}
		if !decodeFinancial(w, r, &input) {
			return
		}
		code, err := store.Reveal(r.Context(), session.Value, input.VoucherID)
		w.Header().Set("Cache-Control", "no-store")
		voucherResponse(w, map[string]string{"code": code}, err)
	})
	mux.HandleFunc("POST /v1/vouchers/preview", func(w http.ResponseWriter, r *http.Request) {
		session, err := r.Cookie(cookieName)
		if err != nil {
			failure(w, 401, "unauthenticated")
			return
		}
		var input finance.VoucherPreviewInput
		if !decodeFinancial(w, r, &input) {
			return
		}
		result, err := store.PreviewVoucher(r.Context(), session.Value, input)
		voucherResponse(w, result, err)
	})
	mux.HandleFunc("POST /v1/vouchers/command", func(w http.ResponseWriter, r *http.Request) {
		session, err := r.Cookie(cookieName)
		if err != nil {
			failure(w, 401, "unauthenticated")
			return
		}
		var input finance.VoucherCommand
		if !decodeFinancial(w, r, &input) {
			return
		}
		result, err := store.Command(r.Context(), session.Value, r.Header.Get("Idempotency-Key"), input)
		voucherResponse(w, result, err)
	})
}
