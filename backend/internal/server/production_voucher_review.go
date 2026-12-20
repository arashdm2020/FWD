package server

import (
	"github.com/arashdm2020/FWD/backend/internal/finance"
	"net/http"
	"time"
)

func (api API) productionVoucherReviewRoutes(mux *http.ServeMux, store *finance.ProductionVoucherStore) {
	mux.HandleFunc("GET /v1/admin/voucher-reviews", func(w http.ResponseWriter, r *http.Request) {
		session, err := r.Cookie(cookieName)
		if err != nil {
			failure(w, 401, "unauthenticated")
			return
		}
		result, err := store.VoucherReview.Queue(r.Context(), session.Value)
		voucherResponse(w, result, err)
	})
	mux.HandleFunc("POST /v1/admin/voucher-reviews", func(w http.ResponseWriter, r *http.Request) {
		session, err := r.Cookie(cookieName)
		if err != nil {
			failure(w, 401, "unauthenticated")
			return
		}
		var in struct {
			ID       string    `json:"id"`
			Voucher  string    `json:"voucherId"`
			Blocked  *bool     `json:"blocked"`
			Class    string    `json:"class"`
			Evidence string    `json:"evidence"`
			Reason   string    `json:"reason"`
			Due      time.Time `json:"due"`
		}
		if !decodeFinancial(w, r, &in) {
			return
		}
		result, err := store.VoucherReview.Review(r.Context(), session.Value, in.ID, in.Voucher, in.Blocked, in.Class, in.Evidence, in.Reason, in.Due)
		voucherResponse(w, result, err)
	})
}
