package server

import (
	"net/http"

	"github.com/arashdm2020/FWD/backend/internal/finance"
)

func (api API) productionVIPAdminRoutes(mux *http.ServeMux, store *finance.ProductionVoucherStore) {
	mux.HandleFunc("GET /v1/admin/vip", func(w http.ResponseWriter, r *http.Request) {
		session, err := r.Cookie(cookieName)
		if err != nil {
			failure(w, 401, "unauthenticated")
			return
		}
		result, err := store.VIPActions(r.Context(), session.Value)
		voucherResponse(w, result, err)
	})
	mux.HandleFunc("POST /v1/admin/vip", func(w http.ResponseWriter, r *http.Request) {
		session, err := r.Cookie(cookieName)
		if err != nil {
			failure(w, 401, "unauthenticated")
			return
		}
		var in struct {
			ID     string  `json:"id"`
			Target string  `json:"target"`
			Action string  `json:"action"`
			Months *int    `json:"months"`
			Grant  *string `json:"grant"`
			Reason string  `json:"reason"`
		}
		if !decodeFinancial(w, r, &in) {
			return
		}
		result, err := store.ProposeVIP(r.Context(), session.Value, in.ID, in.Target, in.Action, in.Months, in.Grant, in.Reason)
		voucherResponse(w, map[string]string{"id": result}, err)
	})
	mux.HandleFunc("POST /v1/admin/vip/{id}/decision", func(w http.ResponseWriter, r *http.Request) {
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
			failure(w, 422, "invalid_decision")
			return
		}
		result, err := store.DecideVIP(r.Context(), session.Value, r.PathValue("id"), *in.Approved)
		voucherResponse(w, map[string]bool{"approved": result}, err)
	})
}
