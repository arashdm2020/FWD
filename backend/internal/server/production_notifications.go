package server

import (
	"net/http"

	"github.com/arashdm2020/FWD/backend/internal/finance"
)

func (api API) productionNotificationRoutes(mux *http.ServeMux, store *finance.ProductionVoucherStore) {
	for _, method := range []string{"GET", "POST"} {
		mux.HandleFunc(method+" /v1/notifications/telegram", func(w http.ResponseWriter, r *http.Request) {
			session, err := r.Cookie(cookieName)
			if err != nil {
				failure(w, 401, "unauthenticated")
				return
			}
			var enabled *bool
			if method == "POST" {
				var in struct {
					Enabled *bool `json:"enabled"`
				}
				if !decodeFinancial(w, r, &in) {
					return
				}
				if in.Enabled == nil {
					failure(w, 422, "invalid_preference")
					return
				}
				enabled = in.Enabled
			}
			result, err := store.TelegramNotificationPreference(r.Context(), session.Value, enabled)
			voucherResponse(w, result, err)
		})
	}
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
