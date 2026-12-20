package server

import (
	"github.com/arashdm2020/FWD/backend/internal/finance"
	"net/http"
)

func (api API) productionWalletPayoutReviewRoutes(mux *http.ServeMux, store *finance.ProductionVoucherStore) {
	for _, action := range []string{"queue", "begin", "decide"} {
		method, path := "POST", "/v1/treasury/wallet-payouts/{id}/"+action
		if action == "queue" {
			method, path = "GET", "/v1/treasury/wallet-payouts"
		}
		mux.HandleFunc(method+" "+path, func(w http.ResponseWriter, r *http.Request) {
			session, err := r.Cookie(cookieName)
			if err != nil {
				failure(w, 401, "unauthenticated")
				return
			}
			var in struct {
				Confirmed *bool  `json:"confirmed"`
				Hash      string `json:"txHash"`
				Fee       string `json:"nativeFee"`
				Evidence  string `json:"evidence"`
			}
			if action == "decide" && !decodeFinancial(w, r, &in) {
				return
			}
			result, err := store.TreasuryReview.WalletPayoutReview(r.Context(), session.Value, action, r.PathValue("id"), in.Confirmed, in.Hash, in.Fee, in.Evidence)
			voucherResponse(w, result, err)
		})
	}
}
