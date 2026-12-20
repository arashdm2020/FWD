package server

import (
	"net/http"

	"github.com/arashdm2020/FWD/backend/internal/finance"
)

func (api API) productionCryptoRoutes(mux *http.ServeMux, store *finance.ProductionVoucherStore) {
	mux.HandleFunc("POST /v1/treasury/crypto/orders", func(w http.ResponseWriter, r *http.Request) {
		session, err := r.Cookie(cookieName)
		if err != nil {
			failure(w, 401, "unauthenticated")
			return
		}
		var in struct {
			Native string `json:"nativeAmount"`
		}
		if !decodeFinancial(w, r, &in) {
			return
		}
		result, err := store.CreateCryptoOrder(r.Context(), session.Value, r.Header.Get("Idempotency-Key"), in.Native)
		financialResponse(w, 200, result, err)
	})
	mux.HandleFunc("POST /v1/treasury/crypto/orders/{order}/claim", func(w http.ResponseWriter, r *http.Request) {
		session, err := r.Cookie(cookieName)
		if err != nil {
			failure(w, 401, "unauthenticated")
			return
		}
		var in struct {
			TXID string `json:"txid"`
		}
		if !decodeFinancial(w, r, &in) {
			return
		}
		result, err := store.ClaimCryptoOrder(r.Context(), session.Value, r.PathValue("order"), in.TXID)
		financialResponse(w, 200, result, err)
	})
}
