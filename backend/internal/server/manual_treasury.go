package server

import (
	"net/http"

	"github.com/arashdm2020/FWD/backend/internal/finance"
)

func (api API) manualTreasuryRoutes(mux *http.ServeMux) {
	api.sandboxCryptoRoutes(mux)
	mux.HandleFunc("GET /v1/treasury/payouts/policy", api.financial(func(w http.ResponseWriter, r *http.Request, actor string) {
		result, err := api.vouchers.PayoutPolicy(r.Context(), actor)
		voucherResponse(w, result, err)
	}))
	mux.HandleFunc("POST /v1/treasury/payouts/policy", api.financial(func(w http.ResponseWriter, r *http.Request, actor string) {
		var input struct {
			Version int    `json:"version"`
			Stopped *bool  `json:"stopped"`
			Reason  string `json:"reason"`
		}
		if !decodeFinancial(w, r, &input) {
			return
		}
		if input.Stopped == nil {
			voucherResponse(w, nil, finance.ErrInvalid)
			return
		}
		result, err := api.vouchers.ChangePayoutPolicy(r.Context(), actor, input.Version, *input.Stopped, input.Reason)
		voucherResponse(w, result, err)
	}))

	mux.HandleFunc("POST /v1/treasury/identity", api.financial(func(w http.ResponseWriter, r *http.Request, actor string) {
		var input struct {
			Country  string `json:"country"`
			Document string `json:"document"`
		}
		if !decodeFinancial(w, r, &input) {
			return
		}
		id, err := api.vouchers.RequestIdentityReview(r.Context(), actor, input.Country, input.Document)
		voucherResponse(w, map[string]string{"id": id}, err)
	}))
	mux.HandleFunc("POST /v1/treasury/identity/decision", api.financial(func(w http.ResponseWriter, r *http.Request, actor string) {
		var input struct {
			ID       string `json:"id"`
			Decision string `json:"decision"`
			Reason   string `json:"reason"`
		}
		if !decodeFinancial(w, r, &input) {
			return
		}
		err := api.vouchers.DecideIdentityReview(r.Context(), actor, input.ID, input.Decision, input.Reason)
		voucherResponse(w, map[string]string{"state": input.Decision}, err)
	}))

	mux.HandleFunc("GET /v1/treasury/payouts", api.financial(func(w http.ResponseWriter, r *http.Request, actor string) {
		out, err := api.vouchers.SandboxPayouts(r.Context(), actor)
		if out == nil {
			out = []finance.SandboxPayout{}
		}
		voucherResponse(w, out, err)
	}))

	mux.HandleFunc("GET /v1/treasury/payouts/queue", api.financial(func(w http.ResponseWriter, r *http.Request, actor string) {
		queue, err := api.vouchers.PayoutQueue(r.Context(), actor)
		voucherResponse(w, queue, err)
	}))

	mux.HandleFunc("POST /v1/treasury/payouts/preview", api.financial(func(w http.ResponseWriter, r *http.Request, actor string) {
		var input struct {
			Amount      string `json:"amount"`
			Destination string `json:"destination"`
		}
		if !decodeFinancial(w, r, &input) {
			return
		}
		out, err := api.vouchers.PreviewPayout(r.Context(), actor, r.Header.Get("Idempotency-Key"), input.Amount, input.Destination)
		voucherResponse(w, out, err)
	}))
	mux.HandleFunc("POST /v1/treasury/payouts/progress", api.financial(func(w http.ResponseWriter, r *http.Request, actor string) {
		var input struct {
			ID     string `json:"id"`
			Action string `json:"action"`
		}
		if !decodeFinancial(w, r, &input) {
			return
		}
		out, err := api.vouchers.ProgressPayout(r.Context(), actor, input.ID, input.Action)
		voucherResponse(w, out, err)
	}))

	mux.HandleFunc("GET /v1/treasury/reconciliation", api.financial(func(w http.ResponseWriter, r *http.Request, actor string) {
		out, err := api.vouchers.ManualRialPosition(r.Context(), actor)
		voucherResponse(w, out, err)
	}))
	mux.HandleFunc("POST /v1/treasury/reconciliation", api.financial(func(w http.ResponseWriter, r *http.Request, actor string) {
		out, err := api.vouchers.ReconcileSandbox(r.Context(), actor)
		voucherResponse(w, out, err)
	}))
	for _, route := range []string{"deposits", "operations"} {
		mux.HandleFunc("GET /v1/treasury/"+route, api.financial(func(w http.ResponseWriter, r *http.Request, actor string) {
			out, err := api.vouchers.ManualDeposits(r.Context(), actor, route == "operations")
			if out == nil {
				out = []finance.ManualDeposit{}
			}
			voucherResponse(w, out, err)
		}))
	}
	mux.HandleFunc("POST /v1/treasury/deposits", api.financial(func(w http.ResponseWriter, r *http.Request, actor string) {
		var input struct {
			Rial string `json:"rial"`
		}
		if !decodeFinancial(w, r, &input) {
			return
		}
		out, err := api.vouchers.CreateManualCardDeposit(r.Context(), actor, r.Header.Get("Idempotency-Key"), input.Rial, api.config.ManualDepositCard)
		voucherResponse(w, out, err)
	}))
	api.manualCardReceiptRoutes(mux)
	mux.HandleFunc("POST /v1/treasury/operations", api.financial(func(w http.ResponseWriter, r *http.Request, actor string) {
		var input struct {
			ID     string `json:"id"`
			Action string `json:"action"`
			Reason string `json:"reason"`
		}
		if !decodeFinancial(w, r, &input) {
			return
		}
		if input.Action != "approve" && input.Action != "reject" {
			voucherResponse(w, nil, finance.ErrInvalid)
			return
		}
		out, err := api.vouchers.DecideManualDeposit(r.Context(), actor, input.ID, input.Action, input.Reason)
		voucherResponse(w, out, err)
	}))
}
