package server

import (
	"net/http"

	"github.com/arashdm2020/FWD/backend/internal/finance"
)

func (api API) productionSupportRoutes(mux *http.ServeMux, store *finance.ProductionVoucherStore) {
	for _, staff := range []bool{false, true} {
		path := "/v1/support"
		if staff {
			path = "/v1/admin/support"
		}
		mux.HandleFunc("GET "+path, func(w http.ResponseWriter, r *http.Request) {
			session, err := r.Cookie(cookieName)
			if err != nil {
				failure(w, 401, "unauthenticated")
				return
			}
			result, err := store.SupportRead(r.Context(), session.Value, staff, r.URL.Query().Get("ticket"))
			voucherResponse(w, result, err)
		})
		mux.HandleFunc("POST "+path, func(w http.ResponseWriter, r *http.Request) {
			session, err := r.Cookie(cookieName)
			if err != nil {
				failure(w, 401, "unauthenticated")
				return
			}
			var input struct {
				ID     string `json:"id"`
				Ticket string `json:"ticket"`
				Action string `json:"action"`
				Body   string `json:"body"`
			}
			if !decodeFinancial(w, r, &input) {
				return
			}
			if (!staff && input.Action != "create" && input.Action != "reply") || (staff && input.Action != "staff_reply" && input.Action != "close") {
				failure(w, 403, "support_restricted")
				return
			}
			result, err := store.SupportWrite(r.Context(), session.Value, input.ID, input.Ticket, input.Action, input.Body)
			voucherResponse(w, result, err)
		})
	}
}
