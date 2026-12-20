package server

import (
	"net/http"

	"github.com/arashdm2020/FWD/backend/internal/finance"
)

func (api API) productionIRRRoutes(mux *http.ServeMux, store *finance.ProductionVoucherStore) {
	mux.HandleFunc("GET /v1/treasury/intake-risk", func(w http.ResponseWriter, r *http.Request) {
		session, err := r.Cookie(cookieName)
		if err != nil {
			failure(w, 401, "unauthenticated")
			return
		}
		result, err := store.TreasuryIntakeRisk(r.Context(), session.Value)
		voucherResponse(w, result, err)
	})
	mux.HandleFunc("GET /v1/treasury/overview", func(w http.ResponseWriter, r *http.Request) {
		session, err := r.Cookie(cookieName)
		if err != nil {
			failure(w, 401, "unauthenticated")
			return
		}
		result, err := store.TreasuryOverview(r.Context(), session.Value)
		voucherResponse(w, result, err)
	})
	mux.HandleFunc("POST /v1/treasury/payout-policy", func(w http.ResponseWriter, r *http.Request) {
		session, err := r.Cookie(cookieName)
		if err != nil {
			failure(w, 401, "unauthenticated")
			return
		}
		var input struct {
			Version int    `json:"version"`
			Stopped *bool  `json:"stopped"`
			Reason  string `json:"reason"`
		}
		if !decodeFinancial(w, r, &input) {
			return
		}
		if input.Stopped == nil {
			failure(w, 422, "invalid_policy")
			return
		}
		result, err := store.ChangePayoutPolicy(r.Context(), session.Value, input.Version, *input.Stopped, input.Reason)
		voucherResponse(w, result, err)
	})

	mux.HandleFunc("POST /v1/treasury/reconciliation", func(w http.ResponseWriter, r *http.Request) {
		session, err := r.Cookie(cookieName)
		if err != nil {
			failure(w, 401, "unauthenticated")
			return
		}
		var input struct {
			ID string `json:"id"`
		}
		if !decodeFinancial(w, r, &input) {
			return
		}
		result, err := store.TreasuryReconcile(r.Context(), session.Value, input.ID)
		voucherResponse(w, result, err)
	})

	mux.HandleFunc("POST /v1/treasury/irr/orders", func(w http.ResponseWriter, r *http.Request) {
		session, err := r.Cookie(cookieName)
		if err != nil {
			failure(w, 401, "unauthenticated")
			return
		}
		var input struct {
			Rial string `json:"rial"`
		}
		if !decodeFinancial(w, r, &input) {
			return
		}
		result, err := store.CreateIRROrder(r.Context(), session.Value, r.Header.Get("Idempotency-Key"), input.Rial)
		financialResponse(w, 200, result, err)
	})
	mux.HandleFunc("POST /v1/treasury/irr/orders/{order}/receipt", func(w http.ResponseWriter, r *http.Request) {
		session, err := r.Cookie(cookieName)
		if err != nil {
			failure(w, 401, "unauthenticated")
			return
		}
		var input struct {
			Reference string `json:"reference"`
			Media     string `json:"media"`
			Body      []byte `json:"body"`
		}
		if !decodeJSONLimit(w, r, &input, 710000) {
			return
		}
		err = store.SubmitIRRReceipt(r.Context(), session.Value, r.PathValue("order"), input.Reference, input.Media, input.Body)
		financialResponse(w, 200, map[string]string{"status": "submitted"}, err)
	})
}
