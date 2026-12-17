package finance

import (
	"context"
	"errors"
	"math/big"
	"time"

	"github.com/jackc/pgx/v5"
)

type serviceAccounts struct {
	treasury, wallet, voucher, fee, funding string
	balance, reserved                       int64
}

func (a serviceAccounts) available() int64 { return a.balance - a.reserved }

func merchantFee(amount int64, bps int) (int64, error) {
	// Fee is a deduction. Avoid add-on overflow for a valid gross amount.
	rate := big.NewRat(int64(bps), 10000)
	return roundUnits(rate.Mul(rate, big.NewRat(amount, 1))), nil
}

func (s MerchantStore) merchantAccounts(ctx context.Context, tx pgx.Tx, service, buyer, currency string) (serviceAccounts, error) {
	var out serviceAccounts
	var actor *string
	if buyer != "" {
		actor = &buyer
	}
	rows, err := tx.Query(ctx, `SELECT id::text,purpose,balance,reserved FROM ledger_accounts
        WHERE (environment,brand_id,currency)=($1,$2,$3)
        AND (service_id=$4 OR owner_id=$5 OR purpose IN ('voucher','fee','funding'))
        ORDER BY id FOR UPDATE`, s.Environment, s.Brand, currency, service, actor)
	if err != nil {
		return out, err
	}
	defer rows.Close()
	for rows.Next() {
		var id, purpose string
		var balance, reserved int64
		if err = rows.Scan(&id, &purpose, &balance, &reserved); err != nil {
			return out, err
		}
		switch purpose {
		case "merchant":
			out.treasury, out.balance, out.reserved = id, balance, reserved
		case "wallet":
			out.wallet = id
		case "voucher":
			out.voucher = id
		case "fee":
			out.fee = id
		case "funding":
			out.funding = id
		}
	}
	if err = rows.Err(); err != nil {
		return out, err
	}
	if out.treasury == "" || out.voucher == "" || out.fee == "" || out.funding == "" {
		return out, ErrPolicy
	}
	return out, nil
}

func (s MerchantStore) updateServiceReserve(ctx context.Context, tx pgx.Tx, id string, delta int64) error {
	_, err := tx.Exec(ctx, `UPDATE ledger_accounts SET reserved=reserved+$4
        WHERE (environment,brand_id,id)=($1,$2,$3) AND purpose='merchant'`, s.Environment, s.Brand, id, delta)
	return err
}

func (s MerchantStore) merchantAction(ctx context.Context, tx pgx.Tx, p MerchantPrincipal, route string, input MerchantCommand, policy merchantPolicy, now time.Time) (merchantEffect, error) {
	switch route {
	case "orders":
		return s.newOrder(ctx, tx, p, input, now)
	case "redemptions":
		return s.settleCheckout(ctx, tx, p, input, policy, now)
	case "vouchers", "withdrawals":
		return s.serviceOutflow(ctx, tx, p, route, input, policy, now)
	case "cancel-withdrawal":
		return s.cancelSettlement(ctx, tx, p, input, now)
	case "refunds":
		return s.requestMerchantRefund(ctx, tx, p, input, now)
	case "funding":
		return s.fundService(ctx, tx, p, input, now)
	case "review-purchase":
		return s.reviewPurchase(ctx, tx, p, input, now)
	default:
		return merchantEffect{}, ErrInvalid
	}
}

type ExitQuote struct {
	ID        string    `json:"id"`
	Currency  string    `json:"currency"`
	Gross     string    `json:"gross"`
	Fee       string    `json:"fee"`
	Net       string    `json:"net"`
	Reserved  string    `json:"reserved"`
	Expires   time.Time `json:"expiresAt"`
	Policy    int       `json:"policyVersion"`
	Recipient *Party    `json:"recipient,omitempty"`
}

func (s MerchantStore) outflowsAllowed(ctx context.Context, tx pgx.Tx, service, currency string) error {
	var pending bool
	err := tx.QueryRow(ctx, `SELECT EXISTS (SELECT 1 FROM merchant_refunds r
        JOIN merchant_orders o ON (r.environment,r.brand_id,r.service_id,r.order_id)=(o.environment,o.brand_id,o.service_id,o.id)
        WHERE (r.environment,r.brand_id,r.service_id,o.currency)=($1,$2,$3,$4) AND r.status<>'completed')`,
		s.Environment, s.Brand, service, currency).Scan(&pending)
	if err == nil && pending {
		return ErrOutflowBlocked
	}
	return err
}

func (s MerchantStore) PreviewExit(ctx context.Context, p MerchantPrincipal, route, currency, amount, recipient string) (ExitQuote, error) {
	var out ExitQuote
	if route != "vouchers" && route != "withdrawals" || !supportedCurrency(currency) {
		return out, ErrInvalid
	}
	gross, err := parseAmount(amount)
	if err != nil {
		return out, err
	}
	tx, err := s.begin(ctx)
	if err != nil {
		return out, err
	}
	defer tx.Rollback(ctx)
	if err = s.authorize(ctx, tx, p, merchantPermission(route)); err != nil {
		return out, err
	}
	policy, err := s.policy(ctx, tx)
	if err != nil {
		return out, err
	}
	if err = s.outflowsAllowed(ctx, tx, p.Service, currency); err != nil {
		return out, err
	}
	accounts, err := s.merchantAccounts(ctx, tx, p.Service, "", currency)
	if err != nil {
		return out, err
	}
	if accounts.available() < gross {
		return out, ErrFunds
	}
	fee, err := merchantFee(gross, policy.exit)
	if err != nil {
		return out, err
	}
	var recipientID *string
	if route == "vouchers" {
		if gross-fee < 5*units {
			return out, ErrInvalid
		}
		receiver, err := s.resolve(ctx, tx, "", recipient)
		if err != nil {
			return out, err
		}
		out.Recipient, recipientID = &receiver, &receiver.ID
	} else if recipient != "" {
		return out, ErrInvalid
	}
	out.Currency, out.Gross, out.Fee, out.Net, out.Reserved = currency, decimal(gross), decimal(fee), decimal(gross-fee), decimal(gross)
	if route == "vouchers" {
		out.Reserved = decimal(0)
	}
	out.Expires, out.Policy = s.now().Add(5*time.Minute), policy.version
	err = tx.QueryRow(ctx, `INSERT INTO merchant_exit_quotes (environment,brand_id,service_id,route,recipient_id,currency,gross,fee,policy_version,expires_at)
        VALUES ($1,$2,$3,$4,$5,$6,$7,$8,$9,$10) RETURNING id::text`,
		s.Environment, s.Brand, p.Service, route, recipientID, currency, gross, fee, policy.version, out.Expires).Scan(&out.ID)
	if err != nil {
		return out, err
	}
	return out, tx.Commit(ctx)
}

func (s MerchantStore) serviceOutflow(ctx context.Context, tx pgx.Tx, p MerchantPrincipal, route string, input MerchantCommand, policy merchantPolicy, now time.Time) (merchantEffect, error) {
	if !uuidPattern.MatchString(input.QuoteID) {
		return merchantEffect{}, ErrInvalid
	}
	var currency string
	var recipient *string
	var gross, fee int64
	var version int
	var expires time.Time
	var used bool
	err := tx.QueryRow(ctx, `SELECT recipient_id::text,currency,gross,fee,policy_version,expires_at,used
        FROM merchant_exit_quotes WHERE (environment,brand_id,service_id,id,route)=($1,$2,$3,$4,$5) FOR UPDATE`,
		s.Environment, s.Brand, p.Service, input.QuoteID, route).Scan(&recipient, &currency, &gross, &fee, &version, &expires, &used)
	if errors.Is(err, pgx.ErrNoRows) {
		return merchantEffect{}, ErrMissing
	}
	if err != nil {
		return merchantEffect{}, err
	}
	expected, err := merchantFee(gross, policy.exit)
	if err != nil || used || version != policy.version || !now.Before(expires) || expected != fee {
		return merchantEffect{}, ErrStale
	}
	if err = s.outflowsAllowed(ctx, tx, p.Service, currency); err != nil {
		return merchantEffect{}, err
	}
	accounts, err := s.merchantAccounts(ctx, tx, p.Service, "", currency)
	if err != nil {
		return merchantEffect{}, err
	}
	if accounts.available() < gross {
		return merchantEffect{}, ErrFunds
	}
	if !s.now().Before(expires) {
		return merchantEffect{}, ErrStale
	}
	if _, err = tx.Exec(ctx, `UPDATE merchant_exit_quotes SET used=true WHERE (environment,brand_id,service_id,id)=($1,$2,$3,$4)`,
		s.Environment, s.Brand, p.Service, input.QuoteID); err != nil {
		return merchantEffect{}, err
	}

	result := MerchantResult{Currency: currency, Gross: decimal(gross), Fee: decimal(fee), Net: decimal(gross - fee)}
	if route == "withdrawals" {
		ref, err := s.allocateReference(ctx, tx, "voucher_event")
		if err != nil {
			return merchantEffect{}, err
		}
		if err = s.updateServiceReserve(ctx, tx, accounts.treasury, gross); err != nil {
			return merchantEffect{}, err
		}
		var id string
		err = tx.QueryRow(ctx, `INSERT INTO merchant_settlements (environment,brand_id,service_id,reference,currency,gross,fee,status,policy_version,created_at)
            VALUES ($1,$2,$3,$4,$5,$6,$7,'held',$8,$9) RETURNING id::text`,
			s.Environment, s.Brand, p.Service, ref, currency, gross, fee, version, now).Scan(&id)
		result.Reference, result.SettlementID, result.State, result.Reserved, result.NextAction = ref, id, "held", decimal(gross), "await_sandbox_settlement"
		return merchantEffect{result: result, aggregate: "settlement/" + id, event: "settlement.held"}, err
	}
	if recipient == nil || gross-fee < 5*units {
		return merchantEffect{}, ErrInvalid
	}
	if _, _, err = s.tier(ctx, tx, *recipient, now); err != nil {
		return merchantEffect{}, err
	}
	v, err := s.create(ctx, tx, Voucher{Owner: *recipient, Issuer: *recipient, Beneficiary: *recipient, Currency: currency,
		Kind: "standard", Expires: expiry(now, 30), value: gross - fee})
	if err != nil {
		return merchantEffect{}, err
	}
	entries := []posting{{accounts.treasury, currency, "debit", gross}, {accounts.voucher, currency, "credit", gross - fee}}
	if fee > 0 {
		entries = append(entries, posting{accounts.fee, currency, "credit", fee})
	}
	j, err := s.post(ctx, tx, "voucher", nil, entries)
	if err != nil {
		return merchantEffect{}, err
	}
	if _, err = tx.Exec(ctx, `INSERT INTO merchant_issued_vouchers VALUES ($1,$2,$3,$4,$5)`, s.Environment, s.Brand, p.Service, v.ID, j.id); err != nil {
		return merchantEffect{}, err
	}
	if _, err = s.event(ctx, tx, *recipient, "treasury_issue", voucherEffect{voucher: v, result: VoucherResult{Status: "active", Net: decimal(gross - fee)}}, now); err != nil {
		return merchantEffect{}, err
	}
	result.State = "issued"
	return merchantEffect{journal: j, result: result, event: "treasury.voucher_issued"}, nil
}

func (s MerchantStore) cancelSettlement(ctx context.Context, tx pgx.Tx, p MerchantPrincipal, input MerchantCommand, now time.Time) (merchantEffect, error) {
	if !uuidPattern.MatchString(input.SettlementID) {
		return merchantEffect{}, ErrInvalid
	}
	var ref, currency, status string
	var gross, fee int64
	var version int
	err := tx.QueryRow(ctx, `SELECT reference,currency,gross,fee,status,policy_version FROM merchant_settlements
        WHERE (environment,brand_id,service_id,id)=($1,$2,$3,$4) FOR UPDATE`,
		s.Environment, s.Brand, p.Service, input.SettlementID).Scan(&ref, &currency, &gross, &fee, &status, &version)
	if errors.Is(err, pgx.ErrNoRows) {
		return merchantEffect{}, ErrMissing
	}
	if err != nil {
		return merchantEffect{}, err
	}
	if status != "held" {
		return merchantEffect{}, ErrConflict
	}
	a, err := s.merchantAccounts(ctx, tx, p.Service, "", currency)
	if err != nil {
		return merchantEffect{}, err
	}
	if err = s.updateServiceReserve(ctx, tx, a.treasury, -gross); err != nil {
		return merchantEffect{}, err
	}
	if _, err = tx.Exec(ctx, `UPDATE merchant_settlements SET status='cancelled'
        WHERE (environment,brand_id,service_id,id)=($1,$2,$3,$4)`, s.Environment, s.Brand, p.Service, input.SettlementID); err != nil {
		return merchantEffect{}, err
	}
	if err = s.resumeRefunds(ctx, tx, p, currency, now); err != nil {
		return merchantEffect{}, err
	}
	return merchantEffect{aggregate: "settlement/" + input.SettlementID, event: "settlement.cancelled", result: MerchantResult{
		Reference: ref, SettlementID: input.SettlementID, State: "cancelled", Version: 2, PolicyVersion: version,
		Currency: currency, Gross: decimal(gross), Fee: decimal(fee), Net: decimal(gross - fee), Reserved: decimal(0)}}, nil
}

func (s MerchantStore) fundService(ctx context.Context, tx pgx.Tx, p MerchantPrincipal, input MerchantCommand, now time.Time) (merchantEffect, error) {
	amount, err := parseAmount(input.Amount)
	if err != nil || !supportedCurrency(input.Currency) || !keyPattern.MatchString(input.Evidence) {
		return merchantEffect{}, ErrInvalid
	}
	var duplicate bool
	if err = tx.QueryRow(ctx, `SELECT EXISTS (SELECT 1 FROM merchant_funding_evidence WHERE (environment,brand_id,evidence)=($1,$2,$3))`,
		s.Environment, s.Brand, input.Evidence).Scan(&duplicate); err != nil {
		return merchantEffect{}, err
	}
	if duplicate {
		return merchantEffect{}, ErrConflict
	}
	a, err := s.merchantAccounts(ctx, tx, p.Service, "", input.Currency)
	if err != nil {
		return merchantEffect{}, err
	}
	j, err := s.post(ctx, tx, "voucher", nil, []posting{{a.funding, input.Currency, "debit", amount}, {a.treasury, input.Currency, "credit", amount}})
	if err != nil {
		return merchantEffect{}, err
	}
	if _, err = tx.Exec(ctx, `INSERT INTO merchant_funding_evidence VALUES ($1,$2,$3,$4,$5)`, s.Environment, s.Brand, p.Service, input.Evidence, j.id); err != nil {
		return merchantEffect{}, err
	}
	if err = s.resumeRefunds(ctx, tx, p, input.Currency, now); err != nil {
		return merchantEffect{}, err
	}
	return merchantEffect{journal: j, event: "treasury.funded", result: MerchantResult{
		State: "funded", Currency: input.Currency, Gross: decimal(amount), Net: decimal(amount)}}, nil
}
