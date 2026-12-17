package finance

import (
	"context"
	"errors"
	"strings"
	"time"

	"github.com/jackc/pgx/v5"
)

type order struct {
	id, service, key, currency, name string
	amount                           int64
	expires                          time.Time
	partial                          bool
}

type CheckoutTerms struct {
	OrderID       string    `json:"orderId"`
	Service       string    `json:"service"`
	ServiceID     string    `json:"serviceId"`
	Currency      string    `json:"currency"`
	Price         string    `json:"price"`
	Expires       time.Time `json:"expiresAt"`
	State         string    `json:"state"`
	QuoteID       string    `json:"quoteId,omitempty"`
	Change        string    `json:"change,omitempty"`
	ChangeRoute   string    `json:"changeRoute,omitempty"`
	ReplacementID string    `json:"replacementId,omitempty"`
	Reference     string    `json:"reference,omitempty"`
}

type checkoutAuth struct {
	id, buyer, voucher, changeRoute string
	voucherVersion, fee, change     int64
	policy                          int
	expires                         time.Time
	confirmed, used                 *time.Time
}

func (s MerchantStore) order(ctx context.Context, tx pgx.Tx, id string) (order, error) {
	var o order
	if !uuidPattern.MatchString(id) {
		return o, ErrMissing
	}
	err := tx.QueryRow(ctx, `SELECT o.id::text,o.service_id::text,o.order_key,o.currency,m.name,o.amount,o.expires_at,m.partial_refunds
        FROM merchant_orders o JOIN merchant_services m ON (o.environment,o.brand_id,o.service_id)=(m.environment,m.brand_id,m.id)
        WHERE (o.environment,o.brand_id,o.id)=($1,$2,$3) AND m.enabled FOR SHARE OF o,m`,
		s.Environment, s.Brand, id).Scan(&o.id, &o.service, &o.key, &o.currency, &o.name, &o.amount, &o.expires, &o.partial)
	if errors.Is(err, pgx.ErrNoRows) {
		return o, ErrMissing
	}
	return o, err
}

func (o order) public() CheckoutTerms {
	return CheckoutTerms{OrderID: o.id, Service: o.name, ServiceID: o.service, Currency: o.currency, Price: decimal(o.amount), Expires: o.expires.UTC(), State: "open"}
}

func (s MerchantStore) Checkout(ctx context.Context, actor, id string) (CheckoutTerms, error) {
	tx, err := s.begin(ctx)
	if err != nil {
		return CheckoutTerms{}, err
	}
	defer tx.Rollback(ctx)
	o, err := s.order(ctx, tx, id)
	if err != nil {
		return CheckoutTerms{}, err
	}
	result := o.public()
	var buyer, ref, route string
	var replacement *string
	var change int64
	err = tx.QueryRow(ctx, `SELECT p.buyer_id::text,p.reference,p.replacement_id::text,q.change_amount,q.change_route
        FROM merchant_purchases p JOIN merchant_quotes q ON (p.environment,p.brand_id,p.service_id,p.authorization_id)=(q.environment,q.brand_id,q.service_id,q.id)
        WHERE (p.environment,p.brand_id,p.service_id,p.order_id)=($1,$2,$3,$4)`, s.Environment, s.Brand, o.service, o.id).
		Scan(&buyer, &ref, &replacement, &change, &route)
	if err == nil {
		result.State = "settled"
		if buyer == actor {
			result.Reference, result.Change, result.ChangeRoute = ref, decimal(change), route
			if replacement != nil {
				result.ReplacementID = *replacement
			}
		}
	} else if errors.Is(err, pgx.ErrNoRows) {
		if !s.now().Before(o.expires) {
			result.State = "expired"
		}
	} else {
		return result, err
	}
	return result, tx.Commit(ctx)
}

func (s MerchantStore) newOrder(ctx context.Context, tx pgx.Tx, p MerchantPrincipal, input MerchantCommand, now time.Time) (merchantEffect, error) {
	amount, err := parseAmount(input.Amount)
	if err != nil || !supportedCurrency(input.Currency) || !keyPattern.MatchString(input.OrderKey) {
		return merchantEffect{}, ErrInvalid
	}
	var id string
	err = tx.QueryRow(ctx, `INSERT INTO merchant_orders (environment,brand_id,service_id,order_key,currency,amount,created_at,expires_at)
        VALUES ($1,$2,$3,$4,$5,$6,$7,$8) ON CONFLICT DO NOTHING RETURNING id::text`,
		s.Environment, s.Brand, p.Service, input.OrderKey, input.Currency, amount, now, now.Add(time.Hour)).Scan(&id)
	if errors.Is(err, pgx.ErrNoRows) {
		return merchantEffect{}, ErrConflict
	}
	return merchantEffect{aggregate: "order/" + id, result: MerchantResult{OrderID: id, State: "open", Currency: input.Currency, Gross: decimal(amount), NextAction: "customer_checkout"}}, err
}

func (s MerchantStore) checkoutGuards(ctx context.Context, tx pgx.Tx, o order, v Voucher, p merchantPolicy, actor string, now time.Time) (string, int64, error) {
	if v.Owner != actor || v.spendable(false) != nil || v.Currency != o.currency || v.value < o.amount {
		return "", 0, ErrCheckoutVoucher
	}
	if !now.Before(o.expires) {
		return "", 0, ErrStale
	}
	if _, _, err := s.tier(ctx, tx, actor, now); err != nil {
		return "", 0, err
	}
	var settled, related bool
	err := tx.QueryRow(ctx, `SELECT
        EXISTS (SELECT 1 FROM merchant_purchases WHERE (environment,brand_id,service_id,order_id)=($1,$2,$3,$4)),
        EXISTS (SELECT 1 FROM merchant_roles r JOIN merchant_services m ON (r.environment,r.brand_id,r.service_id)=(m.environment,m.brand_id,m.id)
            WHERE (r.environment,r.brand_id,r.user_id)=($1,$2,$5) AND m.merchant_id=(SELECT merchant_id FROM merchant_services WHERE (environment,brand_id,id)=($1,$2,$3)))
        OR EXISTS (SELECT 1 FROM merchant_issued_vouchers i JOIN merchant_services m ON (i.environment,i.brand_id,i.service_id)=(m.environment,m.brand_id,m.id)
            WHERE (i.environment,i.brand_id,i.voucher_id)=($1,$2,$6) AND m.merchant_id=(SELECT merchant_id FROM merchant_services WHERE (environment,brand_id,id)=($1,$2,$3)))`,
		s.Environment, s.Brand, o.service, o.id, actor, v.Root).Scan(&settled, &related)
	if err != nil {
		return "", 0, err
	}
	if settled {
		return "", 0, ErrOrderSettled
	}
	if related {
		return "", 0, ErrMerchantScope
	}
	change := v.value - o.amount
	route := "none"
	switch {
	case change >= 5*units:
		route = "voucher"
	case change > 0:
		route = "wallet"
	}
	local := now.In(financialZone)
	day := time.Date(local.Year(), local.Month(), local.Day(), 0, 0, 0, 0, financialZone)
	var total, small int
	err = tx.QueryRow(ctx, `SELECT count(*),count(*) FILTER (WHERE q.change_route='wallet' OR o.amount<5000000)
        FROM merchant_purchases p
        JOIN merchant_quotes q ON (p.environment,p.brand_id,p.service_id,p.authorization_id)=(q.environment,q.brand_id,q.service_id,q.id)
        JOIN merchant_orders o ON (p.environment,p.brand_id,p.service_id,p.order_id)=(o.environment,o.brand_id,o.service_id,o.id)
        WHERE (p.environment,p.brand_id,p.buyer_id)=($1,$2,$3) AND p.settled_at>=$4 AND p.settled_at<$5`,
		s.Environment, s.Brand, actor, day, day.AddDate(0, 0, 1)).Scan(&total, &small)
	if err != nil {
		return "", 0, err
	}
	if total >= p.orders || (route == "wallet" || o.amount < 5*units) && small >= p.small {
		return "", 0, ErrLimit
	}
	return route, change, nil
}

func (s MerchantStore) CheckoutPreview(ctx context.Context, actor, id, code string) (CheckoutTerms, error) {
	code = strings.ToUpper(strings.TrimSpace(code))
	if !codePattern.MatchString(code) {
		return CheckoutTerms{}, ErrCheckoutVoucher
	}
	tx, err := s.begin(ctx)
	if err != nil {
		return CheckoutTerms{}, err
	}
	defer tx.Rollback(ctx)
	now := s.now()
	o, err := s.order(ctx, tx, id)
	if err != nil {
		return CheckoutTerms{}, err
	}
	var voucherID string
	err = tx.QueryRow(ctx, `SELECT id::text FROM vouchers WHERE (environment,brand_id,key_version,digest)=($1,$2,1,$3)`,
		s.Environment, s.Brand, s.Keys.digest(s.Environment+"/"+s.Brand, code)).Scan(&voucherID)
	if errors.Is(err, pgx.ErrNoRows) {
		return CheckoutTerms{}, ErrCheckoutVoucher
	}
	if err != nil {
		return CheckoutTerms{}, err
	}
	v, err := s.load(ctx, tx, voucherID, now)
	if err != nil {
		return CheckoutTerms{}, err
	}
	p, err := s.policy(ctx, tx)
	if err != nil {
		return CheckoutTerms{}, err
	}
	route, change, err := s.checkoutGuards(ctx, tx, o, v, p, actor, now)
	if err != nil {
		return CheckoutTerms{}, err
	}
	fee, err := merchantFee(o.amount, p.checkout)
	if err != nil {
		return CheckoutTerms{}, err
	}
	result := o.public()
	result.State, result.Change, result.ChangeRoute = "preview", decimal(change), route
	result.Expires = minTime(now.Add(5*time.Minute), minTime(v.Expires, o.expires))
	err = tx.QueryRow(ctx, `INSERT INTO merchant_quotes
        (environment,brand_id,service_id,order_id,buyer_id,voucher_id,voucher_version,policy_version,fee,change_amount,change_route,expires_at)
        VALUES ($1,$2,$3,$4,$5,$6,$7,$8,$9,$10,$11,$12) RETURNING id::text`, s.Environment, s.Brand, o.service, o.id, actor, v.ID, v.Version, p.version, fee, change, route, result.Expires).
		Scan(&result.QuoteID)
	if err != nil {
		return CheckoutTerms{}, err
	}
	return result, tx.Commit(ctx)
}

func (s MerchantStore) authQuote(ctx context.Context, tx pgx.Tx, o order, id string) (checkoutAuth, error) {
	var q checkoutAuth
	if !uuidPattern.MatchString(id) {
		return q, ErrMissing
	}
	q.id = strings.ToLower(id)
	err := tx.QueryRow(ctx, `SELECT buyer_id::text,voucher_id::text,change_route,voucher_version,fee,change_amount,
        policy_version,expires_at,confirmed_at,used_at FROM merchant_quotes WHERE (environment,brand_id,service_id,order_id,id)=($1,$2,$3,$4,$5) FOR UPDATE`,
		s.Environment, s.Brand, o.service, o.id, q.id).Scan(&q.buyer, &q.voucher, &q.changeRoute, &q.voucherVersion, &q.fee, &q.change, &q.policy, &q.expires, &q.confirmed, &q.used)
	if errors.Is(err, pgx.ErrNoRows) {
		return q, ErrMissing
	}
	return q, err
}

func (s MerchantStore) checkoutRevalidate(ctx context.Context, tx pgx.Tx, o order, q checkoutAuth, p merchantPolicy, now time.Time) (Voucher, error) {
	if q.used != nil || !now.Before(q.expires) || q.policy != p.version {
		return Voucher{}, ErrStale
	}
	v, err := s.load(ctx, tx, q.voucher, now)
	if err != nil {
		return v, err
	}
	if v.Version != q.voucherVersion {
		return v, ErrStale
	}
	route, change, err := s.checkoutGuards(ctx, tx, o, v, p, q.buyer, now)
	if err != nil {
		return v, err
	}
	fee, err := merchantFee(o.amount, p.checkout)
	if err != nil || route != q.changeRoute || change != q.change || fee != q.fee {
		return v, ErrStale
	}
	return v, nil
}

func (s MerchantStore) ConfirmCheckout(ctx context.Context, actor, orderID, quoteID string) (CheckoutTerms, error) {
	tx, err := s.begin(ctx)
	if err != nil {
		return CheckoutTerms{}, err
	}
	defer tx.Rollback(ctx)
	o, err := s.order(ctx, tx, orderID)
	if err != nil {
		return CheckoutTerms{}, err
	}
	q, err := s.authQuote(ctx, tx, o, quoteID)
	if err != nil {
		return CheckoutTerms{}, err
	}
	if q.buyer != actor {
		return CheckoutTerms{}, ErrMissing
	}
	p, err := s.policy(ctx, tx)
	if err != nil {
		return CheckoutTerms{}, err
	}
	now := s.now()
	if _, err = s.checkoutRevalidate(ctx, tx, o, q, p, now); err != nil {
		return CheckoutTerms{}, err
	}
	if _, err = tx.Exec(ctx, `UPDATE merchant_quotes SET confirmed_at=coalesce(confirmed_at,$5)
        WHERE (environment,brand_id,service_id,id)=($1,$2,$3,$4)`, s.Environment, s.Brand, o.service, q.id, now); err != nil {
		return CheckoutTerms{}, err
	}
	result := o.public()
	result.Expires, result.State = result.Expires.UTC(), "authorized"
	result.QuoteID, result.Change, result.ChangeRoute = q.id, decimal(q.change), q.changeRoute
	return result, tx.Commit(ctx)
}

func (s MerchantStore) Authorization(ctx context.Context, p MerchantPrincipal, id string) (string, error) {
	tx, err := s.begin(ctx)
	if err != nil {
		return "", err
	}
	defer tx.Rollback(ctx)
	if err = s.authorize(ctx, tx, p, "redeem"); err != nil {
		return "", err
	}
	o, err := s.order(ctx, tx, id)
	if err != nil {
		return "", err
	}
	if o.service != p.Service {
		return "", ErrMissing
	}
	var auth string
	err = tx.QueryRow(ctx, `SELECT id::text FROM merchant_quotes WHERE (environment,brand_id,service_id,order_id)=($1,$2,$3,$4)
        AND confirmed_at IS NOT NULL AND used_at IS NULL AND expires_at>$5 ORDER BY confirmed_at DESC,id LIMIT 1`,
		s.Environment, s.Brand, p.Service, id, s.now()).Scan(&auth)
	if errors.Is(err, pgx.ErrNoRows) {
		return "", ErrMissing
	}
	return auth, err
}

func (s MerchantStore) settleCheckout(ctx context.Context, tx pgx.Tx, p MerchantPrincipal, input MerchantCommand, policy merchantPolicy, now time.Time) (merchantEffect, error) {
	o, err := s.order(ctx, tx, input.OrderID)
	if err != nil {
		return merchantEffect{}, err
	}
	if o.service != p.Service {
		return merchantEffect{}, ErrMissing
	}
	q, err := s.authQuote(ctx, tx, o, input.AuthorizationID)
	if err != nil {
		return merchantEffect{}, err
	}
	if q.confirmed == nil {
		return merchantEffect{}, ErrStale
	}
	v, err := s.checkoutRevalidate(ctx, tx, o, q, policy, now)
	if err != nil {
		return merchantEffect{}, err
	}
	a, err := s.merchantAccounts(ctx, tx, p.Service, q.buyer, o.currency)
	if err != nil {
		return merchantEffect{}, err
	}
	if !s.now().Before(q.expires) || !s.now().Before(v.Expires) {
		return merchantEffect{}, ErrStale
	}
	if err = s.setState(ctx, tx, v, "redeemed"); err != nil {
		return merchantEffect{}, err
	}
	entries := []posting{{a.voucher, o.currency, "debit", v.value}, {a.treasury, o.currency, "credit", o.amount - q.fee}}
	if q.fee > 0 {
		entries = append(entries, posting{a.fee, o.currency, "credit", q.fee})
	}
	var replacement *string
	switch q.changeRoute {
	case "voucher":
		child, err := s.create(ctx, tx, Voucher{Owner: q.buyer, Issuer: v.Issuer, Beneficiary: v.Beneficiary, Root: v.Root, Parent: &v.ID,
			Currency: v.Currency, Kind: v.Kind, Expires: v.Expires, Depth: v.Depth, Transfers: v.Transfers, value: q.change})
		if err != nil {
			return merchantEffect{}, err
		}
		replacement = &child.ID
		entries = append(entries, posting{a.voucher, o.currency, "credit", q.change})
	case "wallet":
		if a.wallet == "" {
			return merchantEffect{}, ErrCheckoutVoucher
		}
		entries = append(entries, posting{a.wallet, o.currency, "credit", q.change})
	}
	prices, err := s.voucherPolicy(ctx, tx, o.currency, now)
	if err != nil {
		return merchantEffect{}, err
	}
	dollars, err := usdBasis(o.amount, o.currency, prices)
	if err != nil {
		return merchantEffect{}, err
	}
	j, err := s.post(ctx, tx, "voucher", nil, entries)
	if err != nil {
		return merchantEffect{}, err
	}
	if _, err = tx.Exec(ctx, `INSERT INTO merchant_purchases (environment,brand_id,service_id,order_id,authorization_id,buyer_id,voucher_id,replacement_id,journal_id,reference,settled_at,turnover_usd)
        VALUES ($1,$2,$3,$4,$5,$6,$7,$8,$9,$10,$11,$12)`, s.Environment, s.Brand, p.Service, o.id, q.id, q.buyer, v.ID, replacement, j.id, j.reference, now, dollars); err != nil {
		return merchantEffect{}, err
	}
	if _, err = tx.Exec(ctx, `UPDATE merchant_quotes SET used_at=$5 WHERE (environment,brand_id,service_id,id)=($1,$2,$3,$4)`,
		s.Environment, s.Brand, p.Service, q.id, now); err != nil {
		return merchantEffect{}, err
	}
	if _, err = tx.Exec(ctx, `UPDATE voucher_claims SET status='closed' WHERE (environment,brand_id,voucher_id)=($1,$2,$3) AND status='pending'`,
		s.Environment, s.Brand, v.ID); err != nil {
		return merchantEffect{}, err
	}
	customerResult := VoucherResult{Status: "redeemed", Net: decimal(q.change)}
	if replacement != nil {
		customerResult.RelatedID = *replacement
	}
	if _, err = s.event(ctx, tx, q.buyer, "checkout", voucherEffect{voucher: v, result: customerResult}, now); err != nil {
		return merchantEffect{}, err
	}
	if err = s.resumeRefunds(ctx, tx, p, o.currency, now); err != nil {
		return merchantEffect{}, err
	}
	return merchantEffect{journal: j, aggregate: "order/" + o.id, event: "purchase.settled", result: MerchantResult{
		OrderID: o.id, State: "settled", Version: 2, Currency: o.currency, Gross: decimal(o.amount), Fee: decimal(q.fee), Net: decimal(o.amount - q.fee)}}, nil
}
