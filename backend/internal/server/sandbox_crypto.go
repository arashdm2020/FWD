package server

import (
	"github.com/arashdm2020/FWD/backend/internal/finance"
	"net/http"
)

func (api API) sandboxCryptoRoutes(mux *http.ServeMux) {
	const base = "/v1/treasury/crypto"
	for _, review := range []bool{false, true} {
		path := base
		if review {
			path += "/reviews"
		}
		mux.HandleFunc("GET "+path, api.financial(func(w http.ResponseWriter, r *http.Request, actor string) {
			orders, err := api.vouchers.CryptoOrders(r.Context(), actor, review)
			if orders == nil {
				orders = []finance.SandboxCryptoOrder{}
			}
			voucherResponse(w, orders, err)
		}))
	}
	mux.HandleFunc("POST "+base, api.financial(func(w http.ResponseWriter, r *http.Request, actor string) {
		var in struct {
			Amount string `json:"amount"`
		}
		if !decodeFinancial(w, r, &in) {
			return
		}
		out, err := api.vouchers.CreateCryptoOrder(r.Context(), actor, r.Header.Get("Idempotency-Key"), in.Amount)
		voucherResponse(w, out, err)
	}))
	mux.HandleFunc("POST "+base+"/{id}/claim", api.financial(func(w http.ResponseWriter, r *http.Request, actor string) {
		var in struct {
			TXID string `json:"txid"`
		}
		if !decodeFinancial(w, r, &in) {
			return
		}
		out, err := api.vouchers.ClaimCryptoOrder(r.Context(), actor, r.PathValue("id"), in.TXID)
		voucherResponse(w, out, err)
	}))
	mux.HandleFunc("POST "+base+"/{id}/review", api.financial(func(w http.ResponseWriter, r *http.Request, actor string) {
		out, err := api.vouchers.ReviewCryptoOrder(r.Context(), actor, r.PathValue("id"))
		voucherResponse(w, out, err)
	}))
	mux.HandleFunc("POST "+base+"/evidence", api.financial(func(w http.ResponseWriter, r *http.Request, actor string) {
		var event finance.SandboxChainEvent
		if !decodeFinancial(w, r, &event) {
			return
		}
		if err := api.vouchers.ObserveCryptoEvent(r.Context(), actor, event); err != nil {
			voucherResponse(w, nil, err)
			return
		}
		w.WriteHeader(http.StatusNoContent)
	}))
}
