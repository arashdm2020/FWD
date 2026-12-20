package server

import (
	"net/http"

	"github.com/arashdm2020/FWD/backend/internal/finance"
)

func (api API) productionMerchantAdminRoutes(mux *http.ServeMux, store *finance.ProductionVoucherStore) {
	mux.HandleFunc("GET /v1/admin/merchant-applications", func(w http.ResponseWriter, r *http.Request) {
		session, err := r.Cookie(cookieName)
		if err != nil {
			failure(w, 401, "unauthenticated")
			return
		}
		result, err := store.MerchantApplications(r.Context(), session.Value)
		voucherResponse(w, result, err)
	})
	mux.HandleFunc("POST /v1/admin/merchant-applications", func(w http.ResponseWriter, r *http.Request) {
		session, err := r.Cookie(cookieName)
		if err != nil {
			failure(w, 401, "unauthenticated")
			return
		}
		var in struct {
			ID      string `json:"id"`
			Manager string `json:"manager"`
			Name    string `json:"name"`
			Reason  string `json:"reason"`
		}
		if !decodeFinancial(w, r, &in) {
			return
		}
		id, err := store.ProposeMerchant(r.Context(), session.Value, in.ID, in.Manager, in.Name, in.Reason)
		voucherResponse(w, map[string]string{"id": id}, err)
	})
	mux.HandleFunc("POST /v1/admin/merchant-applications/{id}/decision", func(w http.ResponseWriter, r *http.Request) {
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
			failure(w, 400, "invalid")
			return
		}
		approved, err := store.DecideMerchant(r.Context(), session.Value, r.PathValue("id"), *in.Approved)
		voucherResponse(w, map[string]bool{"approved": approved}, err)
	})
}
