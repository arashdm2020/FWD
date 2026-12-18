package server

import (
	"bytes"
	"image"
	_ "image/jpeg"
	_ "image/png"
	"io"
	"net/http"
)

func (api API) manualCardReceiptRoutes(mux *http.ServeMux) {
	mux.HandleFunc("PUT /v1/treasury/deposits/{id}/receipt", api.financial(func(w http.ResponseWriter, r *http.Request, actor string) {
		// PUT must enforce the same origin boundary as the existing financial POST routes.
		if r.Header.Get("Origin") != api.config.Origin {
			failure(w, 403, "invalid_origin")
			return
		}
		body, err := io.ReadAll(http.MaxBytesReader(w, r.Body, 524288))
		if err != nil {
			failure(w, 400, "invalid_receipt")
			return
		}
		cfg, format, err := image.DecodeConfig(bytes.NewReader(body))
		if err != nil || (format != "jpeg" && format != "png") || cfg.Width < 1 || cfg.Height < 1 || cfg.Width > 4096 || cfg.Height > 4096 || cfg.Width*cfg.Height > 8000000 {
			failure(w, 400, "invalid_receipt")
			return
		}
		if _, _, err = image.Decode(bytes.NewReader(body)); err != nil {
			failure(w, 400, "invalid_receipt")
			return
		}
		if err = api.vouchers.SubmitManualCardReceipt(r.Context(), actor, r.PathValue("id"), r.Header.Get("Bank-Reference"), "image/"+format, body); err != nil {
			voucherResponse(w, nil, err)
			return
		}
		w.WriteHeader(http.StatusNoContent)
	}))
	mux.HandleFunc("GET /v1/treasury/deposits/{id}/receipt", api.financial(func(w http.ResponseWriter, r *http.Request, actor string) {
		media, body, err := api.vouchers.ManualCardReceipt(r.Context(), actor, r.PathValue("id"))
		if err != nil {
			voucherResponse(w, nil, err)
			return
		}
		w.Header().Set("Content-Type", media)
		w.Header().Set("Cache-Control", "private, no-store")
		w.Header().Set("Content-Disposition", "inline")
		w.Header().Set("X-Content-Type-Options", "nosniff")
		_, _ = w.Write(body)
	}))
	mux.HandleFunc("POST /v1/treasury/operations/bank-match", api.financial(func(w http.ResponseWriter, r *http.Request, actor string) {
		var in struct {
			ID              string `json:"id"`
			BankReference   string `json:"bankReference"`
			Rial            string `json:"rial"`
			DestinationCard string `json:"destinationCard"`
			Reason          string `json:"reason"`
		}
		if !decodeFinancial(w, r, &in) {
			return
		}
		if err := api.vouchers.MatchManualCardReceipt(r.Context(), actor, in.ID, in.BankReference, in.Rial, in.DestinationCard, in.Reason); err != nil {
			voucherResponse(w, nil, err)
			return
		}
		w.WriteHeader(http.StatusNoContent)
	}))
	mux.HandleFunc("GET /v1/treasury/operations/deposit-providers", api.financial(func(w http.ResponseWriter, r *http.Request, actor string) {
		if err := api.vouchers.ManualDepositOperator(r.Context(), actor); err != nil {
			voucherResponse(w, nil, err)
			return
		}
		voucherResponse(w, map[string]string{"reservedProvider": "pending_approval_disabled"}, nil)
	}))
}
