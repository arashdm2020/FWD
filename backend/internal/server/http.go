package server

import (
	"context"
	"crypto/rand"
	"encoding/hex"
	"encoding/json"
	"errors"
	"log/slog"
	"net/http"
	"strings"
	"time"

	"github.com/arashdm2020/FWD/backend/internal/finance"
	"github.com/arashdm2020/FWD/backend/internal/identity"
	"github.com/arashdm2020/FWD/backend/internal/passkey"
	"github.com/arashdm2020/FWD/db/migrations"
	"github.com/jackc/pgx/v5"
	"github.com/jackc/pgx/v5/pgxpool"
)

const cookieName = "fwd_session"

type API struct {
	config   Config
	store    identity.Store
	finance  finance.Store
	vouchers finance.VoucherStore
	merchant finance.MerchantStore
}

func Handler(config Config, db *pgxpool.Pool, vouchers finance.VoucherStore) http.Handler {
	return buildHandler(config, db, vouchers, false)
}

// Production financial routes remain disabled in the public runtime
// until database authorization and deployment acceptance are complete.
func buildHandler(config Config, db *pgxpool.Pool, vouchers finance.VoucherStore, productionFinance bool) http.Handler {
	return buildHandlerWithProductionVouchers(config, db, vouchers, productionFinance, nil)
}

func HandlerWithPasskeys(config Config, db *pgxpool.Pool, service *passkey.Service) http.Handler {
	return buildHandlerWithProductionVouchers(config, db, finance.VoucherStore{}, false, nil, service)
}

func buildHandlerWithProductionVouchers(config Config, db *pgxpool.Pool, vouchers finance.VoucherStore, productionFinance bool, productionVouchers *finance.ProductionVoucherStore, passkeys ...*passkey.Service) http.Handler {
	return buildHandlerWithServices(config, db, vouchers, productionFinance, productionVouchers, nil, false, passkeys...)
}

// HandlerWithProductionServices connects independently restricted service pools.
// The caller must enforce the production release gate before serving traffic.
func HandlerWithProductionServices(config Config, identityStore identity.Store, vouchers *finance.ProductionVoucherStore, service *passkey.Service) http.Handler {
	if config.Environment != "production" || !config.ProductionRoutesEnabled() || config.FixtureAuth ||
		!identityStore.Restricted || identityStore.Scope.Environment != "production" || identityStore.Scope.Brand != "fwd" ||
		identityStore.DB == nil || vouchers == nil || vouchers.DB == nil || vouchers.Environment != "production" || vouchers.Brand != "fwd" ||
		vouchers.MerchantManager == nil || vouchers.TreasuryReview == nil || vouchers.VoucherReview == nil || service == nil {
		return http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) { failure(w, 503, "production_unavailable") })
	}
	return buildHandlerWithServices(config, vouchers.DB, finance.VoucherStore{}, true, vouchers, &identityStore, true, service)
}

func buildHandlerWithServices(config Config, db *pgxpool.Pool, vouchers finance.VoucherStore, productionFinance bool, productionVouchers *finance.ProductionVoucherStore, identityStore *identity.Store, candidateReady bool, passkeys ...*passkey.Service) http.Handler {
	scope := identity.Scope{Environment: config.Environment, Brand: "fwd"}
	api := API{config, identity.Store{DB: db, Scope: scope}, finance.Store{DB: db, Scope: scope}, vouchers, finance.MerchantStore{VoucherStore: vouchers}}
	if identityStore != nil {
		api.store = *identityStore
	}
	mux := http.NewServeMux()
	mux.HandleFunc("GET /healthz", func(w http.ResponseWriter, r *http.Request) {
		write(w, 200, map[string]string{"status": "ok"})
	})
	mux.HandleFunc("GET /readyz", func(w http.ResponseWriter, r *http.Request) {
		var ready bool
		if candidateReady && config.Environment == "production" {
			ctx, cancel := context.WithTimeout(r.Context(), 3*time.Second)
			ready = migrations.VerifyProductionCandidate(ctx, db) == nil
			cancel()
		} else {
			ready = migrations.ReadyForEnvironment(r.Context(), db, config.Environment)
		}
		if !ready {
			failure(w, 503, "not_ready")
			return
		}
		write(w, 200, map[string]string{"status": "ready"})
	})
	mux.HandleFunc("GET /v1/meta", func(w http.ResponseWriter, r *http.Request) {
		write(w, 200, map[string]any{"environment": config.Environment, "brand": api.store.Scope.Brand, "fixtureAuth": config.FixtureAuth})
	})
	mux.HandleFunc("GET /v1/me", api.profile)
	if config.Environment == "production" && config.ProductionRoutesEnabled() && !config.FixtureAuth && len(passkeys) == 1 && passkeys[0] != nil {
		passkeyRoutes(mux, passkeys[0])
		payoutPasskeyRoutes(mux, passkeys[0])
	}
	if config.Environment == "sandbox" && config.FixtureAuth {
		mux.HandleFunc("POST /v1/sandbox/sign-in/web", api.signIn("sandbox-web"))
		mux.HandleFunc("POST /v1/sandbox/sign-in/telegram", api.signIn("sandbox-telegram"))
		mux.HandleFunc("POST /v1/sandbox/sign-in/recipient", api.signIn("sandbox-recipient"))
		mux.HandleFunc("POST /v1/sandbox/sign-in/merchant", api.signIn("sandbox-merchant"))
		mux.HandleFunc("POST /v1/sandbox/sign-in/observer", api.signIn("sandbox-observer"))
	}
	mux.HandleFunc("POST /v1/session/logout", api.logout)

	if config.Environment == "sandbox" ||
		(config.Environment == "production" &&
			productionFinance &&
			config.ProductionRoutesEnabled() &&
			!config.FixtureAuth &&
			config.TelegramBotToken != "") {
		api.financialRoutes(mux)
		if config.Environment == "production" && productionVouchers != nil &&
			productionVouchers.Environment == "production" && productionVouchers.Brand == "fwd" &&
			productionVouchers.DB == db {
			api.productionVoucherRoutes(mux, productionVouchers)
			api.productionVoucherReviewRoutes(mux, productionVouchers)
			api.productionMerchantRoutes(mux, productionVouchers)
			api.productionIRRRoutes(mux, productionVouchers)
			api.productionCryptoRoutes(mux, productionVouchers)
			api.productionWalletPayoutRoutes(mux, productionVouchers)
			api.productionIRRWithdrawalRoutes(mux, productionVouchers)
			api.productionWalletPayoutReviewRoutes(mux, productionVouchers)
			api.productionMerchantSettlementRoutes(mux, productionVouchers)
			api.productionCryptoReviewRoutes(mux, productionVouchers)
			api.productionKYCRoutes(mux, productionVouchers)
			api.productionAdminRoutes(mux, productionVouchers)
			api.productionFinancialPolicyRoutes(mux, productionVouchers)
			api.productionMerchantAdminRoutes(mux, productionVouchers)
			api.productionMerchantPolicyRoutes(mux, productionVouchers)
			api.productionMerchantCredentialRoutes(mux, productionVouchers)
			api.productionSupportRoutes(mux, productionVouchers)
			api.productionNotificationRoutes(mux, productionVouchers)
		}
	}

	if config.Environment == "sandbox" {
		api.voucherRoutes(mux)
		api.merchantRoutes(mux)
		api.manualTreasuryRoutes(mux)
	}

	if config.Environment == "production" && config.ProductionRoutesEnabled() && config.TelegramWebhookSecret != "" {
		mux.HandleFunc("POST /telegram/webhook", telegramWebhook(config.TelegramWebhookSecret, config.Origin))
	}
	if config.Environment == "production" &&
		config.ProductionRoutesEnabled() {
		mux.HandleFunc(
			"POST /v1/auth/telegram",
			api.telegramAuth(config.TelegramBotToken),
		)
	}

	return http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		var id [16]byte
		rand.Read(id[:])
		requestID := hex.EncodeToString(id[:])
		w.Header().Set("X-Request-ID", requestID)
		w.Header().Set("Cache-Control", "no-store")
		w.Header().Set("X-Content-Type-Options", "nosniff")
		if config.PrivateReadOnly && !privateReadOnlyAllows(r.Method, r.URL.Path) {
			failure(w, 403, "private_read_only")
			return
		}
		origin := r.Header.Get("Origin")
		// Only bearer-authenticated merchant commands bypass browser Origin checks.
		serverToServer := r.URL.Path == "/v1/merchant/orders" ||
			r.URL.Path == "/v1/merchant/redemptions" ||
			r.URL.Path == "/v1/merchant/refunds" ||
			r.URL.Path == "/v1/merchant/withdrawals" ||
			r.URL.Path == "/v1/merchant/withdrawal-cancel" || r.URL.Path == "/telegram/webhook"
		if (origin != "" && origin != config.Origin) || (r.Method == http.MethodPost && !serverToServer && origin != config.Origin) {
			failure(w, 403, "invalid_origin")
			return
		}
		_, pattern := mux.Handler(r)
		if pattern == "" {
			if allow, exists := allowedMethod(r.URL.Path, config.FixtureAuth); exists {
				w.Header().Set("Allow", allow)
				failure(w, 405, "method_not_allowed")
			} else {
				failure(w, 404, "not_found")
			}
			return
		}
		response := &statusWriter{ResponseWriter: w, status: 200}
		ctx, cancel := context.WithTimeout(r.Context(), 5*time.Second)
		defer cancel()
		mux.ServeHTTP(response, r.WithContext(ctx))
		slog.Info("request", "id", requestID, "route", pattern, "status", response.status)
	})
}

func allowedMethod(path string, fixture bool) (string, bool) {
	switch path {
	case "/healthz", "/readyz", "/v1/meta", "/v1/me", "/v1/wallet", "/v1/activity", "/v1/receipt", "/v1/recipients/resolve", "/v1/vouchers", "/v1/vouchers/inbox", "/v1/vouchers/notices", "/v1/vouchers/history", "/v1/vip":
		return "GET, HEAD", true
	case "/v1/auth/telegram":
		return "POST", true
	case "/v1/session/logout", "/v1/transfers/preview", "/v1/transfers/confirm", "/v1/vouchers/preview", "/v1/vouchers/command", "/v1/vouchers/step-up", "/v1/vouchers/reveal":
		return "POST", true
	case "/v1/sandbox/sign-in/web", "/v1/sandbox/sign-in/telegram", "/v1/sandbox/sign-in/recipient", "/v1/sandbox/sign-in/merchant", "/v1/sandbox/sign-in/observer":
		return "POST", fixture
	default:
		return "", false
	}
}

type statusWriter struct {
	http.ResponseWriter
	status int
}

func (w *statusWriter) WriteHeader(status int) {
	w.status = status
	w.ResponseWriter.WriteHeader(status)
}

func (api API) signIn(provider string) http.HandlerFunc {
	return func(w http.ResponseWriter, r *http.Request) {
		if old, err := r.Cookie(cookieName); err == nil {
			if err := api.store.SignOut(r.Context(), old.Value); err != nil {
				failure(w, 503, "unavailable")
				return
			}
		}
		token, err := api.store.SignInFixture(r.Context(), provider)
		if err != nil {
			failure(w, 503, "unavailable")
			return
		}
		api.cookie(w, token, int(identity.SessionTTL.Seconds()))
		w.WriteHeader(http.StatusNoContent)
	}
}

func (api API) profile(w http.ResponseWriter, r *http.Request) {
	cookie, err := r.Cookie(cookieName)
	if err != nil {
		failure(w, 401, "unauthenticated")
		return
	}
	profile, err := api.store.Profile(r.Context(), cookie.Value)
	switch {
	case errors.Is(err, pgx.ErrNoRows):
		failure(w, 401, "unauthenticated")
	case err != nil:
		failure(w, 503, "unavailable")
	default:
		write(w, 200, profile)
	}
}

func (api API) logout(w http.ResponseWriter, r *http.Request) {
	if cookie, err := r.Cookie(cookieName); err == nil {
		if err := api.store.SignOut(r.Context(), cookie.Value); err != nil {
			failure(w, 503, "unavailable")
			return
		}
	}
	api.cookie(w, "", -1)
	w.WriteHeader(http.StatusNoContent)
}

func (api API) cookie(w http.ResponseWriter, value string, maxAge int) {
	http.SetCookie(w, &http.Cookie{
		Name: cookieName, Value: value, Path: "/v1/", HttpOnly: true, MaxAge: maxAge,
		SameSite: http.SameSiteStrictMode, Secure: strings.HasPrefix(api.config.Origin, "https://"),
	})
}

func failure(w http.ResponseWriter, status int, code string) {
	write(w, status, map[string]any{"error": map[string]string{"code": code, "requestId": w.Header().Get("X-Request-ID")}})
}

func write(w http.ResponseWriter, status int, value any) {
	w.Header().Set("Content-Type", "application/json")
	w.WriteHeader(status)
	json.NewEncoder(w).Encode(value)
}

// Private deployments expose only operational probes and metadata.
func privateReadOnlyAllows(method, path string) bool {
	return (method == http.MethodGet || method == http.MethodHead) &&
		(path == "/healthz" || path == "/readyz" || path == "/v1/meta")
}
