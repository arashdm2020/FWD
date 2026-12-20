package server

import (
	"net/http"

	"github.com/arashdm2020/FWD/backend/internal/finance"
)

func (api API) productionFinancialPolicyRoutes(mux *http.ServeMux, store *finance.ProductionVoucherStore) {
	mux.HandleFunc("GET /v1/admin/financial-policy", func(w http.ResponseWriter, r *http.Request) {
		session, err := r.Cookie(cookieName)
		if err != nil {
			failure(w, 401, "unauthenticated")
			return
		}
		result, err := store.FinancialPolicy(r.Context(), session.Value)
		voucherResponse(w, result, err)
	})
	mux.HandleFunc("POST /v1/admin/financial-policy", func(w http.ResponseWriter, r *http.Request) {
		session, err := r.Cookie(cookieName)
		if err != nil {
			failure(w, 401, "unauthenticated")
			return
		}
		var in finance.FinancialPolicyProposal
		if !decodeFinancial(w, r, &in) {
			return
		}
		id, err := store.ProposeFinancialPolicy(r.Context(), session.Value, in)
		voucherResponse(w, map[string]string{"id": id}, err)
	})
	mux.HandleFunc("POST /v1/admin/financial-policy/{id}/decision", func(w http.ResponseWriter, r *http.Request) {
		session, err := r.Cookie(cookieName)
		if err != nil {
			failure(w, 401, "unauthenticated")
			return
		}
		var in struct {
			Approved *bool `json:"approved"`
		}
		if !decodeFinancial(w, r, &in) {
			return
		}
		if in.Approved == nil {
			failure(w, 422, "invalid")
			return
		}
		result, err := store.DecideFinancialPolicy(r.Context(), session.Value, r.PathValue("id"), *in.Approved)
		voucherResponse(w, result, err)
	})
}
