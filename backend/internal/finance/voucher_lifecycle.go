package finance

import (
	"context"
	"errors"
	"time"

	"github.com/jackc/pgx/v5"
)

func (s VoucherStore) execute(ctx context.Context, tx pgx.Tx, actor, session string, input VoucherCommand, now time.Time) (voucherEffect, error) {
	switch input.Action {
	case "issue":
		return s.issue(ctx, tx, actor, input, now)
	case "claim":
		return s.claim(ctx, tx, actor, input.Code, now)
	case "send", "offer":
		return s.confirmVoucher(ctx, tx, actor, input.RelatedID, input.Action == "offer", now)
	case "accept", "decline", "cancel_offer":
		return s.resolveOffer(ctx, tx, actor, input.RelatedID, input.Action, now)
	case "decline_claim":
		return s.declineClaim(ctx, tx, actor, input.RelatedID, now)
	case "redeem", "cancel", "split", "freeze", "unfreeze", "refund":
	default:
		return voucherEffect{}, ErrInvalid
	}
	v, err := s.load(ctx, tx, input.VoucherID, now)
	if err != nil {
		return voucherEffect{}, err
	}
	if v.Owner != actor {
		return voucherEffect{}, ErrMissing
	}
	switch input.Action {
	case "freeze", "unfreeze":
		return s.changeLock(ctx, tx, actor, session, v, input.Action == "freeze", now)
	case "refund":
		return s.requestRefund(ctx, tx, actor, v, now)
	}
	if err = v.spendable(false); err != nil {
		return voucherEffect{}, err
	}
	switch input.Action {
	case "split":
		return s.split(ctx, tx, actor, v, input.Weights, now)
	case "cancel":
		if v.Issuer != actor || v.Transfers != 0 {
			return voucherEffect{}, ErrRestricted
		}
		var treasuryIssued bool
		if err := tx.QueryRow(ctx, `SELECT EXISTS (SELECT 1 FROM merchant_issued_vouchers
            WHERE (environment,brand_id,voucher_id)=($1,$2,$3))`,
			s.Environment, s.Brand, v.Root).Scan(&treasuryIssued); err != nil {
			return voucherEffect{}, err
		}
		if treasuryIssued {
			return voucherEffect{}, ErrRestricted
		}

		return s.walletDisposition(ctx, tx, actor, v, "cancelled", 0)
	default:
		var fee int64
		if v.Transfers > 0 {
			tier, _, err := s.tier(ctx, tx, actor, now)
			if err != nil {
				return voucherEffect{}, err
			}
			rate := 100
			if tier == "vip" {
				rate = 10
			}
			fee, _, err = charge(v.value, rate)
			if err != nil {
				return voucherEffect{}, err
			}
		}
		return s.walletDisposition(ctx, tx, actor, v, "redeemed", fee)
	}
}

func expiry(now time.Time, days int) time.Time {
	return now.AddDate(0, 0, days)
}

func (s VoucherStore) issue(ctx context.Context, tx pgx.Tx, actor string, input VoucherCommand, now time.Time) (voucherEffect, error) {
	amount, err := parseAmount(input.Amount)
	if err != nil || amount < 5*units || !supportedCurrency(input.Currency) || (input.Kind != "standard" && input.Kind != "vip") {
		return voucherEffect{}, ErrInvalid
	}
	tier, verified, err := s.tier(ctx, tx, actor, now)
	if err != nil {
		return voucherEffect{}, err
	}
	if input.Kind == "vip" {
		var allowed bool
		err = tx.QueryRow(ctx, `SELECT vip_issue_allowed FROM wallets WHERE (environment,brand_id,user_id)=($1,$2,$3)`,
			s.Environment, s.Brand, actor).Scan(&allowed)
		if err != nil {
			return voucherEffect{}, err
		}
		if tier != "vip" || !allowed {
			return voucherEffect{}, ErrRestricted
		}
	}
	if input.Days == 0 {
		input.Days = 30
	}
	ends := expiry(now, input.Days)
	if input.Days < 1 || input.Days > 184 || (input.Kind == "standard" && input.Days != 30) || ends.After(calendarMonths(now, 6)) {
		return voucherEffect{}, ErrInvalid
	}
	prices, err := s.voucherPolicy(ctx, tx, input.Currency, now)
	if err != nil {
		return voucherEffect{}, err
	}
	dollars, err := usdBasis(amount, input.Currency, prices)
	if err != nil {
		return voucherEffect{}, err
	}
	if verified && input.Kind == "standard" && dollars > 2000*units {
		return voucherEffect{}, ErrLimit
	}
	accounts, err := s.accounts(ctx, tx, actor, input.Currency)
	if err != nil {
		return voucherEffect{}, err
	}
	if accounts.available < amount {
		return voucherEffect{}, ErrFunds
	}
	if !verified {
		p, err := s.activePolicy(ctx, tx)
		if err != nil {
			return voucherEffect{}, err
		}
		month := financialMonth(now)
		if err = s.reserveUsage(ctx, tx, actor, month, quota{"issuance", dollars}, p.issuance); err != nil {
			return voucherEffect{}, err
		}
		if _, err = tx.Exec(ctx, `UPDATE usage_buckets SET reserved=reserved-$5,consumed=consumed+$5
            WHERE (environment,brand_id,user_id,kind,month)=($1,$2,$3,'issuance',$4::text::date)`,
			s.Environment, s.Brand, actor, month, dollars); err != nil {
			return voucherEffect{}, err
		}
	}
	v, err := s.create(ctx, tx, Voucher{Owner: actor, Issuer: actor, Beneficiary: actor, Currency: input.Currency, Kind: input.Kind, Expires: ends, value: amount})
	if err != nil {
		return voucherEffect{}, err
	}
	posted, err := s.post(ctx, tx, "voucher", nil, []posting{{accounts.wallet, v.Currency, "debit", amount}, {accounts.control, v.Currency, "credit", amount}})
	return voucherEffect{voucher: v, journal: posted, result: VoucherResult{Status: "active", Net: decimal(amount)}}, err
}

// Calendar-month deadlines clamp to the final day of the target month.
func calendarMonths(now time.Time, months int) time.Time {
	first := time.Date(now.Year(), now.Month(), 1, now.Hour(), now.Minute(), now.Second(), now.Nanosecond(), now.Location()).AddDate(0, months, 0)
	return first.AddDate(0, 0, min(now.Day(), first.AddDate(0, 1, -1).Day())-1)
}

func (s VoucherStore) walletDisposition(ctx context.Context, tx pgx.Tx, actor string, v Voucher, state string, fee int64) (voucherEffect, error) {
	if _, _, err := s.tier(ctx, tx, actor, s.now()); err != nil {
		return voucherEffect{}, err
	}
	a, err := s.accounts(ctx, tx, actor, v.Currency)
	if err != nil {
		return voucherEffect{}, err
	}
	net := v.value - fee
	entries := []posting{{a.control, v.Currency, "debit", v.value}, {a.wallet, v.Currency, "credit", net}}
	if fee > 0 {
		entries = append(entries, posting{a.fee, v.Currency, "credit", fee})
	}
	if err = s.setState(ctx, tx, v, state); err != nil {
		return voucherEffect{}, err
	}
	posted, err := s.post(ctx, tx, "voucher", nil, entries)
	return voucherEffect{voucher: v, journal: posted, result: VoucherResult{Status: state, Fee: decimal(fee), Net: decimal(net)}}, err
}

func (s VoucherStore) split(ctx context.Context, tx pgx.Tx, actor string, v Voucher, weights []int, now time.Time) (voucherEffect, error) {
	if _, _, err := s.tier(ctx, tx, actor, now); err != nil {
		return voucherEffect{}, err
	}
	prices, err := s.voucherPolicy(ctx, tx, v.Currency, now)
	if err != nil {
		return voucherEffect{}, err
	}
	amounts, fee, err := splitAmounts(v.value, v.Depth, prices.SplitBPS, weights)
	if err != nil {
		return voucherEffect{}, err
	}

	var descendants, dayCount int
	local := now.In(financialZone)
	day := time.Date(local.Year(), local.Month(), local.Day(), 0, 0, 0, 0, financialZone)
	err = tx.QueryRow(ctx, `SELECT
        (SELECT count(*) FROM vouchers v JOIN vouchers parent
          ON (v.environment,v.brand_id,v.parent_id)=(parent.environment,parent.brand_id,parent.id)
          WHERE (v.environment,v.brand_id,v.root_id)=($1,$2,$3) AND v.depth=parent.depth+1),
        (SELECT count(*) FROM voucher_events WHERE (environment,brand_id,actor_id,action)=($1,$2,$4,'split')
            AND occurred_at >= $5 AND occurred_at < $6)`, s.Environment, s.Brand, v.Root, actor, day, day.AddDate(0, 0, 1)).Scan(&descendants, &dayCount)
	if err != nil {
		return voucherEffect{}, err
	}
	if descendants+len(amounts) > 100 || dayCount >= 20 {
		return voucherEffect{}, ErrLimit
	}
	a, err := s.accounts(ctx, tx, actor, v.Currency)
	if err != nil {
		return voucherEffect{}, err
	}
	if err = s.setState(ctx, tx, v, "split"); err != nil {
		return voucherEffect{}, err
	}
	result := VoucherResult{Status: "split", Fee: decimal(fee), Net: decimal(v.value - fee)}
	for _, amount := range amounts {
		child, err := s.create(ctx, tx, Voucher{Owner: v.Owner, Beneficiary: v.Beneficiary, Issuer: v.Issuer, Root: v.Root, Parent: &v.ID,
			Currency: v.Currency, Kind: v.Kind, Expires: v.Expires, Depth: v.Depth + 1, Transfers: v.Transfers, value: amount})
		if err != nil {
			return voucherEffect{}, err
		}
		result.Children = append(result.Children, child.ID)
	}
	var posted journal
	if fee > 0 {
		posted, err = s.post(ctx, tx, "voucher", nil, []posting{{a.control, v.Currency, "debit", fee}, {a.fee, v.Currency, "credit", fee}})
	}
	return voucherEffect{voucher: v, journal: posted, result: result}, err
}

func (s VoucherStore) changeLock(ctx context.Context, tx pgx.Tx, actor, session string, v Voucher, locked bool, now time.Time) (voucherEffect, error) {
	if v.State != "active" && !(v.State == "expired" && v.RefundPending && !locked) {
		return voucherEffect{}, ErrConsumed
	}
	if !locked {
		if err := s.requireStepUp(ctx, tx, actor, session, now); err != nil {
			return voucherEffect{}, err
		}
	}
	if _, err := tx.Exec(ctx, `UPDATE vouchers SET owner_locked=$4,version=version+1 WHERE (environment,brand_id,id)=($1,$2,$3)`,
		s.Environment, s.Brand, v.ID, locked); err != nil {
		return voucherEffect{}, err
	}
	state := "unfrozen"
	if locked {
		state = "frozen"
	}
	return voucherEffect{voucher: v, result: VoucherResult{Status: state}}, nil
}

func (s VoucherStore) requestRefund(ctx context.Context, tx pgx.Tx, actor string, v Voucher, now time.Time) (voucherEffect, error) {
	if actor != v.Beneficiary {
		return voucherEffect{}, ErrMissing
	}
	if v.State != "expired" || now.Before(v.Expires) || !now.Before(v.Expires.Add(168*time.Hour)) {
		return voucherEffect{}, ErrWindow
	}
	tag, err := tx.Exec(ctx, `INSERT INTO voucher_refunds (environment,brand_id,voucher_id,beneficiary_id,requested_at)
        VALUES ($1,$2,$3,$4,$5) ON CONFLICT DO NOTHING`, s.Environment, s.Brand, v.ID, actor, now)
	if err != nil {
		return voucherEffect{}, err
	}
	if tag.RowsAffected() == 0 {
		return voucherEffect{}, ErrConsumed
	}
	if _, _, err := s.tier(ctx, tx, actor, now); err != nil && !errors.Is(err, ErrRestricted) {
		return voucherEffect{}, err
	} else if errors.Is(err, ErrRestricted) || v.Blocked || v.Locked || v.Offered {
		return voucherEffect{voucher: v, result: VoucherResult{Status: "pending_review"}}, nil
	}
	return s.payRefund(ctx, tx, actor, v)
}

func (s VoucherStore) payRefund(ctx context.Context, tx pgx.Tx, actor string, v Voucher) (voucherEffect, error) {
	effect, err := s.walletDisposition(ctx, tx, actor, v, "refunded", 0)
	if err != nil {
		return effect, err
	}
	_, err = tx.Exec(ctx, `UPDATE voucher_refunds SET journal_id=$4 WHERE (environment,brand_id,voucher_id)=($1,$2,$3)`,
		s.Environment, s.Brand, v.ID, effect.journal.id)
	return effect, err
}

func (s VoucherStore) claim(ctx context.Context, tx pgx.Tx, actor, code string, now time.Time) (voucherEffect, error) {
	if !codePattern.MatchString(code) {
		return voucherEffect{}, ErrMissing
	}
	var id string
	err := tx.QueryRow(ctx, `SELECT id::text FROM vouchers WHERE (environment,brand_id,key_version,digest)=($1,$2,1,$3)`,
		s.Environment, s.Brand, s.Keys.digest(s.Environment+"/"+s.Brand, code)).Scan(&id)
	if errors.Is(err, pgx.ErrNoRows) {
		return voucherEffect{}, ErrMissing
	}
	if err != nil {
		return voucherEffect{}, err
	}
	v, err := s.load(ctx, tx, id, now)
	if err != nil {
		return voucherEffect{}, err
	}
	if v.Owner == actor || v.spendable(false) != nil {
		return voucherEffect{}, ErrMissing
	}
	if _, _, err = s.tier(ctx, tx, actor, now); err != nil {
		return voucherEffect{}, err
	}
	var claimID string
	err = tx.QueryRow(ctx, `INSERT INTO voucher_claims (environment,brand_id,voucher_id,claimant_id)
        VALUES ($1,$2,$3,$4) ON CONFLICT DO NOTHING RETURNING id::text`,
		s.Environment, s.Brand, v.ID, actor).Scan(&claimID)
	if errors.Is(err, pgx.ErrNoRows) {
		return voucherEffect{}, ErrConsumed
	}
	return voucherEffect{voucher: v, other: &v.Owner, result: VoucherResult{Status: "pending_owner", RelatedID: claimID}}, err
}
