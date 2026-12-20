package server

import (
	"net/http"

	"github.com/arashdm2020/FWD/backend/internal/finance"
)

func (api API) productionNotificationRoutes(mux *http.ServeMux, store *finance.ProductionVoucherStore) {
	mux.HandleFunc("GET /v1/notifications", func(w http.ResponseWriter, r *http.Request) {
		session, err := r.Cookie(cookieName)
		if err != nil {
			failure(w, 401, "unauthenticated")
			return
		}
		result, err := store.Notifications(r.Context(), session.Value)
		voucherResponse(w, result, err)
	})
	mux.HandleFunc("POST /v1/notifications/{id}/read", func(w http.ResponseWriter, r *http.Request) {
		session, err := r.Cookie(cookieName)
		if err != nil {
			failure(w, 401, "unauthenticated")
			return
		}
		err = store.ReadNotification(r.Context(), session.Value, r.PathValue("id"))
		voucherResponse(w, map[string]bool{"read": err == nil}, err)
	})
}
