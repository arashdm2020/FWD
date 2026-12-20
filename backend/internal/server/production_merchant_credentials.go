package server

import (
	"net/http"

	"github.com/arashdm2020/FWD/backend/internal/finance"
)

func (api API) productionMerchantCredentialRoutes(mux *http.ServeMux, store *finance.ProductionVoucherStore) {
	mux.HandleFunc("GET /v1/account/merchant-services", func(w http.ResponseWriter, r *http.Request) {
		session, err := r.Cookie(cookieName)
		if err != nil {
			failure(w, 401, "unauthenticated")
			return
		}
		result, err := store.MerchantManager.Services(r.Context(), session.Value)
		voucherResponse(w, result, err)
	})
	mux.HandleFunc("GET /v1/merchant/services/{service}/credentials", func(w http.ResponseWriter, r *http.Request) {
		session, err := r.Cookie(cookieName)
		if err != nil {
			failure(w, 401, "unauthenticated")
			return
		}
		result, err := store.MerchantManager.List(r.Context(), session.Value, r.PathValue("service"))
		voucherResponse(w, result, err)
	})
	mux.HandleFunc("POST /v1/merchant/services/{service}/credentials", func(w http.ResponseWriter, r *http.Request) {
		session, err := r.Cookie(cookieName)
		if err != nil {
			failure(w, 401, "unauthenticated")
			return
		}
		var in struct {
			Request     string   `json:"requestId"`
			Action      string   `json:"action"`
			Old         *string  `json:"oldId"`
			Label       string   `json:"label"`
			Permissions []string `json:"permissions"`
		}
		if !decodeFinancial(w, r, &in) {
			return
		}
		w.Header().Set("Cache-Control", "no-store")
		result, err := store.MerchantManager.Change(r.Context(), session.Value, r.PathValue("service"), in.Request, in.Action, in.Old, in.Label, in.Permissions)
		voucherResponse(w, result, err)
	})
}
