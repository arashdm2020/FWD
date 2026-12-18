package server

import (
	"net/http"
	"strconv"

	"github.com/arashdm2020/FWD/backend/internal/finance"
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
	mux.HandleFunc("POST "+base+"/{id}/correction", api.financial(func(w http.ResponseWriter, r *http.Request, actor string) {
		var in struct {
			TXID            string `json:"txid"`
			PreviousAttempt int    `json:"previousAttempt"`
		}
		if !decodeFinancial(w, r, &in) {
			return
		}
		out, err := api.vouchers.CorrectCryptoClaim(r.Context(), actor, r.PathValue("id"), in.TXID, in.PreviousAttempt)
		voucherResponse(w, out, err)
	}))
	mux.HandleFunc("POST "+base+"/{id}/review", api.financial(func(w http.ResponseWriter, r *http.Request, actor string) {
		attempt := 1
		if value := r.URL.Query().Get("attempt"); value != "" {
			var err error
			attempt, err = strconv.Atoi(value)
			if err != nil {
				voucherResponse(w, nil, finance.ErrInvalid)
				return
			}
		}
		out, err := api.vouchers.ReviewCryptoAttempt(r.Context(), actor, r.PathValue("id"), attempt)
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
	mux.HandleFunc("POST "+base+"/evidence/orphan", api.financial(func(w http.ResponseWriter, r *http.Request, actor string) {
		var key finance.SandboxCryptoEventKey
		if !decodeFinancial(w, r, &key) {
			return
		}
		if err := api.vouchers.OrphanCryptoEvent(r.Context(), actor, key); err != nil {
			voucherResponse(w, nil, err)
			return
		}
		w.WriteHeader(http.StatusNoContent)
	}))
	mux.HandleFunc("POST "+base+"/evidence/reversal", api.financial(func(w http.ResponseWriter, r *http.Request, actor string) {
		var key finance.SandboxCryptoEventKey
		if !decodeFinancial(w, r, &key) {
			return
		}
		reference, err := api.vouchers.ReverseOrphanedCryptoCredit(r.Context(), actor, key)
		voucherResponse(w, map[string]string{"reference": reference}, err)
	}))

	mux.HandleFunc("POST "+base+"/evidence/reinclusion", api.financial(func(w http.ResponseWriter, r *http.Request, actor string) {
		var in struct {
			finance.SandboxCryptoEventKey
			BlockReference string `json:"blockReference"`
		}
		if !decodeFinancial(w, r, &in) {
			return
		}
		if err := api.vouchers.ObserveCryptoReinclusion(r.Context(), actor, in.SandboxCryptoEventKey, in.BlockReference); err != nil {
			voucherResponse(w, nil, err)
			return
		}
		w.WriteHeader(http.StatusNoContent)
	}))
	mux.HandleFunc("POST "+base+"/evidence/reinstatement", api.financial(func(w http.ResponseWriter, r *http.Request, actor string) {
		var key finance.SandboxCryptoEventKey
		if !decodeFinancial(w, r, &key) {
			return
		}
		reference, err := api.vouchers.ReviewCryptoReinclusion(r.Context(), actor, key)
		voucherResponse(w, map[string]*string{"reference": reference}, err)
	}))
	mux.HandleFunc("POST "+base+"/recovery-funds", api.financial(func(w http.ResponseWriter, r *http.Request, actor string) {
		var in struct {
			finance.SandboxCryptoEventKey
			Amount string `json:"amount"`
		}
		if !decodeFinancial(w, r, &in) {
			return
		}
		if err := api.vouchers.FundCryptoRecovery(r.Context(), actor, in.SandboxCryptoEventKey, in.Amount); err != nil {
			voucherResponse(w, nil, err)
			return
		}
		w.WriteHeader(http.StatusNoContent)
	}))

}
