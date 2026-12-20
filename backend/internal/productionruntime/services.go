// Package productionruntime assembles the isolated production services.
// It does not authorize or start a public listener.
package productionruntime

import (
	"context"
	"errors"
	"net/http"
	"os"
	"strconv"
	"strings"

	"github.com/arashdm2020/FWD/backend/internal/dbrole"
	"github.com/arashdm2020/FWD/backend/internal/finance"
	"github.com/arashdm2020/FWD/backend/internal/identity"
	"github.com/arashdm2020/FWD/backend/internal/passkey"
	"github.com/arashdm2020/FWD/backend/internal/server"
	"github.com/arashdm2020/FWD/db/migrations"
	"github.com/jackc/pgx/v5/pgxpool"
)

var ErrConfiguration = errors.New("production service configuration rejected")

type Services struct {
	Handler  http.Handler
	pools    []*pgxpool.Pool
	merchant *finance.ProductionMerchantManager
	treasury *finance.ProductionTreasuryReview
	voucher  *finance.ProductionVoucherReview
}

func (s *Services) Close() {
	if s == nil {
		return
	}
	if s.voucher != nil {
		s.voucher.Close()
	}
	if s.treasury != nil {
		s.treasury.Close()
	}
	if s.merchant != nil {
		s.merchant.Close()
	}
	for _, p := range s.pools {
		p.Close()
	}
}
func Open(ctx context.Context, c server.Config) (out *Services, err error) {
	if c.Environment != "production" || !c.ProductionRoutesEnabled() || c.FixtureAuth || c.Origin != "https://fwd.foxwd.tech" ||
		c.TelegramBotToken == "" || c.TelegramWebhookSecret == "" {
		return nil, ErrConfiguration
	}
	s := new(Services)
	defer func() {
		if err != nil {
			s.Close()
		}
	}()
	open := func(env, role string) (*pgxpool.Pool, error) {
		p, e := dbrole.OpenFile(ctx, os.Getenv(env), role)
		if e != nil {
			return nil, ErrConfiguration
		}
		s.pools = append(s.pools, p)
		return p, nil
	}
	consumer, e := open("FWD_CONSUMER_DATABASE_URL_FILE", "fwd_runtime")
	if e != nil {
		return nil, e
	}
	identityDB, e := open("FWD_IDENTITY_DATABASE_URL_FILE", "fwd_identity_runtime")
	if e != nil {
		return nil, e
	}
	passkeyDB, e := open("FWD_PASSKEY_DATABASE_URL_FILE", "fwd_passkey_service")
	if e != nil {
		return nil, e
	}
	if !dbrole.SameDatabase(ctx, consumer, identityDB) || !dbrole.SameDatabase(ctx, consumer, passkeyDB) {
		return nil, ErrConfiguration
	}
	if migrations.VerifyProductionCandidate(ctx, consumer) != nil {
		return nil, ErrConfiguration
	}
	versions := []int{}
	for _, v := range strings.Split(os.Getenv("FWD_VOUCHER_KEY_VERSIONS"), ",") {
		n, e := strconv.Atoi(v)
		if e != nil {
			return nil, ErrConfiguration
		}
		versions = append(versions, n)
	}
	active, e := strconv.Atoi(os.Getenv("FWD_VOUCHER_KEY_ACTIVE"))
	if e != nil {
		return nil, ErrConfiguration
	}
	keys, e := finance.LoadProductionVoucherKeyring(os.Getenv("FWD_VOUCHER_KEY_DIRECTORY"), active, versions)
	if e != nil {
		return nil, ErrConfiguration
	}
	scope := identity.Scope{Environment: "production", Brand: "fwd"}
	vouchers, e := finance.NewProductionVoucherStore(finance.Store{DB: consumer, Scope: scope}, keys)
	if e != nil {
		return nil, ErrConfiguration
	}
	s.merchant, e = finance.OpenProductionMerchantManagerFile(ctx, os.Getenv("FWD_MERCHANT_MANAGEMENT_DATABASE_URL_FILE"))
	if e != nil {
		return nil, ErrConfiguration
	}
	s.treasury, e = finance.OpenProductionTreasuryReviewFile(ctx, os.Getenv("FWD_TREASURY_REVIEW_DATABASE_URL_FILE"))
	if e != nil {
		return nil, ErrConfiguration
	}
	s.voucher, e = finance.OpenProductionVoucherReviewFile(ctx, os.Getenv("FWD_VOUCHER_REVIEW_DATABASE_URL_FILE"))
	if e != nil {
		return nil, ErrConfiguration
	}
	vouchers.MerchantManager = s.merchant
	vouchers.TreasuryReview = s.treasury
	vouchers.VoucherReview = s.voucher
	if !s.merchant.MatchesDatabase(ctx, consumer) || !s.treasury.MatchesDatabase(ctx, consumer) || !s.voucher.MatchesDatabase(ctx, consumer) {
		return nil, ErrConfiguration
	}
	keysService, e := passkey.New(ctx, passkeyDB, c.Origin)
	if e != nil {
		return nil, ErrConfiguration
	}
	s.Handler = server.HandlerWithProductionServices(c, identity.Store{DB: identityDB, Scope: scope, Restricted: true}, vouchers, keysService)
	return s, nil
}
