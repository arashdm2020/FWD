package server

import (
	"net/http"

	"github.com/arashdm2020/FWD/backend/internal/finance"
)

func (api API) productionMerchantPolicyRoutes(mux *http.ServeMux, store *finance.ProductionVoucherStore) {
	mux.HandleFunc("GET /v1/admin/merchant-policy", func(w http.ResponseWriter, r *http.Request) {
		session, err := r.Cookie(cookieName)
		if err != nil {
			failure(w, 401, "unauthenticated")
			return
		}
		result, err := store.MerchantPolicy(r.Context(), session.Value)
		voucherResponse(w, result, err)
	})
	mux.HandleFunc("POST /v1/admin/merchant-policy", func(w http.ResponseWriter, r *http.Request) {
		session, err := r.Cookie(cookieName)
		if err != nil {
			failure(w, 401, "unauthenticated")
			return
		}
		var in struct {
			ID     string `json:"id"`
			Orders int    `json:"dailyOrders"`
			Small  int    `json:"dailySmallChange"`
			Reason string `json:"reason"`
		}
		if !decodeFinancial(w, r, &in) {
			return
		}
		id, err := store.ProposeMerchantPolicy(r.Context(), session.Value, in.ID, in.Orders, in.Small, in.Reason)
		voucherResponse(w, map[string]string{"id": id}, err)
	})
	mux.HandleFunc("POST /v1/admin/merchant-policy/{id}/decision", func(w http.ResponseWriter, r *http.Request) {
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
		version, err := store.DecideMerchantPolicy(r.Context(), session.Value, r.PathValue("id"), *in.Approved)
		voucherResponse(w, map[string]any{"version": version}, err)
	})
}
