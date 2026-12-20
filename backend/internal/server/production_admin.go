package server

import (
	"net/http"

	"github.com/arashdm2020/FWD/backend/internal/finance"
)

func (api API) productionAdminRoutes(mux *http.ServeMux, store *finance.ProductionVoucherStore) {
	mux.HandleFunc("GET /v1/admin/restrictions", func(w http.ResponseWriter, r *http.Request) {
		session, err := r.Cookie(cookieName)
		if err != nil {
			failure(w, 401, "unauthenticated")
			return
		}
		result, err := store.AdminActions(r.Context(), session.Value)
		voucherResponse(w, result, err)
	})

	mux.HandleFunc("GET /v1/admin/health", func(w http.ResponseWriter, r *http.Request) {
		session, err := r.Cookie(cookieName)
		if err != nil {
			failure(w, 401, "unauthenticated")
			return
		}
		result, err := store.AdminHealth(r.Context(), session.Value)
		voucherResponse(w, result, err)
	})
	mux.HandleFunc("POST /v1/admin/restrictions", func(w http.ResponseWriter, r *http.Request) {
		session, err := r.Cookie(cookieName)
		if err != nil {
			failure(w, 401, "unauthenticated")
			return
		}
		var input struct {
			ID       string `json:"id"`
			Target   string `json:"target"`
			Blocked  bool   `json:"blocked"`
			Reason   string `json:"reason"`
			Evidence string `json:"evidence"`
		}
		if !decodeFinancial(w, r, &input) {
			return
		}
		result, err := store.AdminRestriction(r.Context(), session.Value, input.ID, input.Target, input.Blocked, input.Reason, input.Evidence)
		voucherResponse(w, map[string]string{"id": result}, err)
	})
	mux.HandleFunc("POST /v1/admin/restrictions/{id}/decision", func(w http.ResponseWriter, r *http.Request) {
		session, err := r.Cookie(cookieName)
		if err != nil {
			failure(w, 401, "unauthenticated")
			return
		}
		var input struct {
			Approved bool `json:"approved"`
		}
		if !decodeFinancial(w, r, &input) {
			return
		}
		result, err := store.AdminDecision(r.Context(), session.Value, r.PathValue("id"), input.Approved)
		voucherResponse(w, map[string]bool{"approved": result}, err)
	})
}
