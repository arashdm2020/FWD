package server

import (
	"net/http"

	"github.com/arashdm2020/FWD/backend/internal/finance"
)

func (api API) productionKYCRoutes(mux *http.ServeMux, store *finance.ProductionVoucherStore) {
	for _, route := range []struct {
		path  string
		staff bool
	}{{"GET /v1/identity/verification", false}, {"GET /v1/admin/identity/verification", true}} {
		mux.HandleFunc(route.path, func(w http.ResponseWriter, r *http.Request) {
			session, err := r.Cookie(cookieName)
			if err != nil {
				failure(w, 401, "unauthenticated")
				return
			}
			result, err := store.KYCRead(r.Context(), session.Value, route.staff)
			voucherResponse(w, result, err)
		})
	}
	mux.HandleFunc("POST /v1/identity/verification", func(w http.ResponseWriter, r *http.Request) {
		session, err := r.Cookie(cookieName)
		if err != nil {
			failure(w, 401, "unauthenticated")
			return
		}
		var in struct {
			ID       string `json:"id"`
			Country  string `json:"country"`
			Document string `json:"document"`
			Evidence string `json:"evidence"`
		}
		if !decodeFinancial(w, r, &in) {
			return
		}
		id, err := store.KYCSubmit(r.Context(), session.Value, in.ID, in.Country, in.Document, in.Evidence)
		voucherResponse(w, map[string]string{"id": id}, err)
	})
	mux.HandleFunc("POST /v1/admin/identity/verification/{id}/decision", func(w http.ResponseWriter, r *http.Request) {
		session, err := r.Cookie(cookieName)
		if err != nil {
			failure(w, 401, "unauthenticated")
			return
		}
		var in struct {
			Approved *bool  `json:"approved"`
			Reason   string `json:"reason"`
			Identity string `json:"identityDigest"`
		}
		if !decodeFinancial(w, r, &in) {
			return
		}
		if in.Approved == nil {
			failure(w, 422, "invalid_kyc")
			return
		}
		approved, err := store.KYCDecide(r.Context(), session.Value, r.PathValue("id"), *in.Approved, in.Reason, in.Identity)
		voucherResponse(w, map[string]bool{"approved": approved}, err)
	})
	mux.HandleFunc("POST /v1/admin/identity/verification/revoke", func(w http.ResponseWriter, r *http.Request) {
		session, err := r.Cookie(cookieName)
		if err != nil {
			failure(w, 401, "unauthenticated")
			return
		}
		var in struct {
			ID     string `json:"id"`
			User   string `json:"user"`
			Reason string `json:"reason"`
		}
		if !decodeFinancial(w, r, &in) {
			return
		}
		err = store.KYCRevoke(r.Context(), session.Value, in.ID, in.User, in.Reason)
		voucherResponse(w, map[string]string{"status": "revoked"}, err)
	})
}
