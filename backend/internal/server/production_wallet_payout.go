package server

import (
	"net/http"

	"github.com/arashdm2020/FWD/backend/internal/finance"
)

func (api API) productionWalletPayoutRoutes(mux *http.ServeMux, store *finance.ProductionVoucherStore) {
	mux.HandleFunc("POST /v1/treasury/payouts/preview", func(w http.ResponseWriter, r *http.Request) {
		session, err := r.Cookie(cookieName)
		if err != nil {
			failure(w, 401, "unauthenticated")
			return
		}
		var in struct {
			Amount      string `json:"amount"`
			Destination string `json:"destination"`
		}
		if !decodeFinancial(w, r, &in) {
			return
		}
		result, err := store.PreviewWalletPayout(r.Context(), session.Value, r.Header.Get("Idempotency-Key"), in.Amount, in.Destination)
		voucherResponse(w, result, err)
	})
	for _, action := range []struct {
		path    string
		confirm bool
	}{{"confirm", true}, {"cancel", false}} {
		mux.HandleFunc("POST /v1/treasury/payouts/{id}/"+action.path, func(w http.ResponseWriter, r *http.Request) {
			session, err := r.Cookie(cookieName)
			if err != nil {
				failure(w, 401, "unauthenticated")
				return
			}
			result, err := store.ProgressWalletPayout(r.Context(), session.Value, r.PathValue("id"), action.confirm)
			voucherResponse(w, result, err)
		})
	}
}
