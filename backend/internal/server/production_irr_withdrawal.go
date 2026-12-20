package server

import (
	"github.com/arashdm2020/FWD/backend/internal/finance"
	"net/http"
)

func (api API) productionIRRWithdrawalRoutes(mux *http.ServeMux, store *finance.ProductionVoucherStore) {
	mux.HandleFunc("GET /v1/wallet/irr-withdrawals", func(w http.ResponseWriter, r *http.Request) {
		session, err := r.Cookie(cookieName)
		if err != nil {
			failure(w, 401, "unauthenticated")
			return
		}
		result, err := store.ReadIRRWithdrawals(r.Context(), session.Value)
		voucherResponse(w, result, err)
	})

	mux.HandleFunc("POST /v1/treasury/irr-withdrawals/preview", func(w http.ResponseWriter, r *http.Request) {
		session, err := r.Cookie(cookieName)
		if err != nil {
			failure(w, 401, "unauthenticated")
			return
		}
		var in struct {
			Amount string `json:"amount"`
			IBAN   string `json:"iban"`
		}
		if !decodeFinancial(w, r, &in) {
			return
		}
		result, err := store.PreviewIRRWithdrawal(r.Context(), session.Value, r.Header.Get("Idempotency-Key"), in.Amount, in.IBAN)
		voucherResponse(w, result, err)
	})
	for _, action := range []struct {
		path    string
		confirm bool
	}{{"confirm", true}, {"cancel", false}} {
		mux.HandleFunc("POST /v1/treasury/irr-withdrawals/{id}/"+action.path, func(w http.ResponseWriter, r *http.Request) {
			session, err := r.Cookie(cookieName)
			if err != nil {
				failure(w, 401, "unauthenticated")
				return
			}
			result, err := store.ProgressIRRWithdrawal(r.Context(), session.Value, r.PathValue("id"), action.confirm)
			voucherResponse(w, result, err)
		})
	}
	for _, action := range []string{"queue", "review", "begin", "decide"} {
		method, path := "POST", "/v1/treasury/irr-withdrawals/{id}/"+action
		if action == "queue" {
			method, path = "GET", "/v1/treasury/irr-withdrawals"
		}
		mux.HandleFunc(method+" "+path, func(w http.ResponseWriter, r *http.Request) {
			session, err := r.Cookie(cookieName)
			if err != nil {
				failure(w, 401, "unauthenticated")
				return
			}
			var in struct {
				Confirmed     *bool  `json:"confirmed"`
				BankReference string `json:"bankReference"`
				Evidence      string `json:"evidence"`
			}
			if (action == "review" || action == "decide") && !decodeFinancial(w, r, &in) {
				return
			}
			result, err := store.TreasuryReview.IRRWithdrawalReview(r.Context(), session.Value, action, r.PathValue("id"), in.Confirmed, in.BankReference, in.Evidence)
			voucherResponse(w, result, err)
		})
	}
}
