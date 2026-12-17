package server

import (
	"net/http"
	"strings"

	"github.com/arashdm2020/FWD/backend/internal/finance"
)

type merchantHandler func(http.ResponseWriter, *http.Request, finance.MerchantPrincipal)

func (api API) viaMerchant(handler merchantHandler) http.HandlerFunc {
	return func(w http.ResponseWriter, r *http.Request) {
		token, ok := strings.CutPrefix(r.Header.Get("Authorization"), "Bearer ")
		if !ok {
			merchantReply(w, nil, finance.ErrMerchantAuth)
			return
		}
		principal, err := api.merchant.Authenticate(r.Context(), token)
		if err != nil {
			merchantReply(w, nil, err)
			return
		}
		handler(w, r, principal)
	}
}

func (api API) viaConsole(handler merchantHandler) http.HandlerFunc {
	return api.financial(func(w http.ResponseWriter, r *http.Request, actor string) {
		principal, err := api.merchant.BrowserPrincipal(r.Context(), actor, r.URL.Query().Get("serviceId"))
		if err != nil {
			merchantReply(w, nil, err)
			return
		}
		handler(w, r, principal)
	})
}

func (api API) merchantRoutes(mux *http.ServeMux) {
	for _, route := range []string{"orders", "redemptions", "vouchers", "withdrawals", "refunds", "cancel-withdrawal"} {
		handler := api.merchantCommand(route)
		mux.HandleFunc("POST /v1/merchant/"+route, api.viaMerchant(handler))
		mux.HandleFunc("POST /v1/merchant-console/"+route, api.viaConsole(handler))
	}
	for _, route := range []string{"funding", "review-purchase"} {
		mux.HandleFunc("POST /v1/merchant-console/"+route, api.viaConsole(api.merchantCommand(route)))
	}
	treasury := func(w http.ResponseWriter, r *http.Request, p finance.MerchantPrincipal) {
		result, err := api.merchant.Treasury(r.Context(), p)
		if result == nil {
			result = []finance.TreasuryStatement{}
		}
		merchantReply(w, result, err)
	}
	authorize := func(w http.ResponseWriter, r *http.Request, p finance.MerchantPrincipal) {
		result, err := api.merchant.Authorization(r.Context(), p, r.URL.Query().Get("orderId"))
		merchantReply(w, map[string]string{"authorizationId": result}, err)
	}
	preview := func(w http.ResponseWriter, r *http.Request, p finance.MerchantPrincipal) {
		var input struct {
			Route     string `json:"route"`
			Currency  string `json:"currency"`
			Amount    string `json:"amount"`
			Recipient string `json:"recipient,omitempty"`
		}
		if !decodeFinancial(w, r, &input) {
			return
		}
		result, err := api.merchant.PreviewExit(r.Context(), p, input.Route, input.Currency, input.Amount, input.Recipient)
		merchantReply(w, result, err)
	}
	mux.HandleFunc("GET /v1/merchant/treasury", api.viaMerchant(treasury))
	mux.HandleFunc("GET /v1/merchant-console/treasury", api.viaConsole(treasury))
	mux.HandleFunc("GET /v1/merchant/authorization", api.viaMerchant(authorize))
	mux.HandleFunc("GET /v1/merchant-console/authorization", api.viaConsole(authorize))
	mux.HandleFunc("POST /v1/merchant/treasury/preview", api.viaMerchant(preview))
	mux.HandleFunc("POST /v1/merchant-console/preview", api.viaConsole(preview))
	mux.HandleFunc("GET /v1/merchant/transactions/{reference}", api.viaMerchant(func(w http.ResponseWriter, r *http.Request, p finance.MerchantPrincipal) {
		result, err := api.merchant.Transaction(r.Context(), p, r.PathValue("reference"))
		merchantReply(w, result, err)
	}))
	mux.HandleFunc("GET /v1/merchant/operations/{operation}", api.viaMerchant(func(w http.ResponseWriter, r *http.Request, p finance.MerchantPrincipal) {
		result, err := api.merchant.OperationMerchant(r.Context(), p, r.PathValue("operation"))
		merchantReply(w, result, err)
	}))
	mux.HandleFunc("POST /v1/merchant/batches", api.viaMerchant(func(w http.ResponseWriter, r *http.Request, p finance.MerchantPrincipal) {
		var input finance.BatchInput
		if !decodeJSONLimit(w, r, &input, 16384) {
			return
		}
		result, err := api.merchant.Batch(r.Context(), p, r.Header.Get("Idempotency-Key"), input, r.URL.Query().Get("retryFailed") == "true")
		merchantReply(w, result, err)
	}))
	mux.HandleFunc("GET /v1/merchant-console/services", api.financial(func(w http.ResponseWriter, r *http.Request, actor string) {
		result, err := api.merchant.Services(r.Context(), actor)
		if result == nil {
			result = []finance.MerchantService{}
		}
		merchantReply(w, result, err)
	}))
	mux.HandleFunc("GET /v1/merchant-console/activity", api.viaConsole(func(w http.ResponseWriter, r *http.Request, p finance.MerchantPrincipal) {
		result, err := api.merchant.ActivityMerchant(r.Context(), p)
		merchantReply(w, result, err)
	}))
	mux.HandleFunc("GET /v1/merchant-console/credentials", api.viaConsole(func(w http.ResponseWriter, r *http.Request, p finance.MerchantPrincipal) {
		result, err := api.merchant.Credentials(r.Context(), p)
		if result == nil {
			result = []finance.MerchantCredential{}
		}
		merchantReply(w, result, err)
	}))
	mux.HandleFunc("POST /v1/merchant-console/credentials", api.viaConsole(func(w http.ResponseWriter, r *http.Request, p finance.MerchantPrincipal) {
		var input struct {
			Action      string   `json:"action"`
			ID          string   `json:"id,omitempty"`
			Label       string   `json:"label,omitempty"`
			Permissions []string `json:"permissions,omitempty"`
		}
		if !decodeFinancial(w, r, &input) {
			return
		}
		result, err := api.merchant.ChangeCredential(r.Context(), p, input.Action, input.ID, input.Label, input.Permissions)
		merchantReply(w, result, err)
	}))
	mux.HandleFunc("GET /v1/merchant-console/deliveries", api.viaConsole(func(w http.ResponseWriter, r *http.Request, p finance.MerchantPrincipal) {
		result, err := api.merchant.Deliveries(r.Context(), p)
		if result == nil {
			result = []finance.DeliveryView{}
		}
		merchantReply(w, result, err)
	}))
	mux.HandleFunc("POST /v1/merchant-console/deliveries/replay", api.viaConsole(func(w http.ResponseWriter, r *http.Request, p finance.MerchantPrincipal) {
		var input struct {
			EventID     string `json:"eventId"`
			Destination string `json:"destinationId"`
		}
		if !decodeFinancial(w, r, &input) {
			return
		}
		err := api.merchant.ReplayDelivery(r.Context(), p, input.EventID, input.Destination)
		merchantReply(w, map[string]string{"state": "queued"}, err)
	}))
	mux.HandleFunc("GET /v1/checkout/{order}", api.financial(func(w http.ResponseWriter, r *http.Request, actor string) {
		result, err := api.merchant.Checkout(r.Context(), actor, r.PathValue("order"))
		merchantReply(w, result, err)
	}))
	mux.HandleFunc("POST /v1/checkout/{order}/preview", api.financial(func(w http.ResponseWriter, r *http.Request, actor string) {
		var input struct {
			Code string `json:"code"`
		}
		if !decodeFinancial(w, r, &input) {
			return
		}
		if err := api.vouchers.Rate(r.Context(), actor, "checkout", 12); err != nil {
			merchantReply(w, nil, err)
			return
		}
		result, err := api.merchant.CheckoutPreview(r.Context(), actor, r.PathValue("order"), input.Code)
		merchantReply(w, result, err)
	}))
	mux.HandleFunc("POST /v1/checkout/{order}/confirm", api.financial(func(w http.ResponseWriter, r *http.Request, actor string) {
		var input struct {
			QuoteID string `json:"quoteId"`
		}
		if !decodeFinancial(w, r, &input) {
			return
		}
		result, err := api.merchant.ConfirmCheckout(r.Context(), actor, r.PathValue("order"), input.QuoteID)
		merchantReply(w, result, err)
	}))
}

func (api API) merchantCommand(route string) merchantHandler {
	return func(w http.ResponseWriter, r *http.Request, p finance.MerchantPrincipal) {
		var input finance.MerchantCommand
		if !decodeFinancial(w, r, &input) {
			return
		}
		result, err := api.merchant.CommandMerchant(r.Context(), p, route, r.Header.Get("Idempotency-Key"), input)
		merchantReply(w, result, err)
	}
}

func merchantReply(w http.ResponseWriter, result any, err error) {
	if err == nil {
		status := http.StatusOK
		if item, ok := result.(finance.MerchantResult); ok && (item.State == "held" || item.State == "pending_funds" || item.State == "pending_review") {
			status = http.StatusAccepted
		}
		write(w, status, result)
		return
	}
	code := finance.MerchantError(err)
	status := http.StatusUnprocessableEntity
	switch code {
	case "auth_required":
		status = http.StatusUnauthorized
		w.Header().Set("WWW-Authenticate", "Bearer")
	case "scope_denied":
		status = http.StatusForbidden
	case "not_found":
		status = http.StatusNotFound
	case "idempotency_conflict", "order_settled", "stale_preview", "outflow_blocked":
		status = http.StatusConflict
	case "limited":
		status = http.StatusTooManyRequests
		w.Header().Set("Retry-After", "60")
	case "unavailable":
		status = http.StatusServiceUnavailable
	}
	failure(w, status, code)
}
