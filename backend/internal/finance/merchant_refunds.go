package finance

import (
	"context"
	"errors"
	"math/big"
	"time"

	"github.com/jackc/pgx/v5"
)

type refund struct {
	id, orderID, buyer, currency, ref, status string
	amount, reserved                          int64
}

func (s MerchantStore) requestMerchantRefund(ctx context.Context, tx pgx.Tx, p MerchantPrincipal, input MerchantCommand, now time.Time) (merchantEffect, error) {
	o, err := s.order(ctx, tx, input.OrderID)
	if err != nil {
		return merchantEffect{}, err
	}
	if o.service != p.Service {
		return merchantEffect{}, ErrMissing
	}
	amount, err := parseAmount(input.Amount)
	if err != nil || input.Currency != o.currency {
		return merchantEffect{}, ErrInvalid
	}
	var buyer string
	var fits bool
	err = tx.QueryRow(ctx, `SELECT p.buyer_id::text,
        coalesce((SELECT sum(amount) FROM merchant_refunds r WHERE (r.environment,r.brand_id,r.service_id,r.order_id)=
        (p.environment,p.brand_id,p.service_id,p.order_id)),0)+$5::bigint <= $6::bigint
        FROM merchant_purchases p WHERE (p.environment,p.brand_id,p.service_id,p.order_id)=($1,$2,$3,$4) FOR UPDATE OF p`,
		s.Environment, s.Brand, p.Service, o.id, amount, o.amount).Scan(&buyer, &fits)
	if errors.Is(err, pgx.ErrNoRows) {
		return merchantEffect{}, ErrMissing
	}
	if err != nil {
		return merchantEffect{}, err
	}
	if !fits || amount < o.amount && !o.partial {
		return merchantEffect{}, ErrRefundCapacity
	}
	ref, err := s.allocateReference(ctx, tx, "voucher_event")
	if err != nil {
		return merchantEffect{}, err
	}
	r := refund{ref: ref, orderID: o.id, buyer: buyer, currency: o.currency, amount: amount, status: "pending_funds"}
	err = tx.QueryRow(ctx, `INSERT INTO merchant_refunds (environment,brand_id,service_id,order_id,amount,reserved,reference,status,created_at)
        VALUES ($1,$2,$3,$4,$5,0,$6,'pending_funds',$7) RETURNING id::text`,
		s.Environment, s.Brand, p.Service, o.id, amount, ref, now).Scan(&r.id)
	if err != nil {
		return merchantEffect{}, err
	}
	result, j, err := s.processOneRefund(ctx, tx, p, r, now)
	return merchantEffect{result: result, journal: j, aggregate: "refund/" + r.id, event: "refund." + result.State}, err
}

func (s MerchantStore) processOneRefund(ctx context.Context, tx pgx.Tx, p MerchantPrincipal, r refund, now time.Time) (MerchantResult, journal, error) {
	result := MerchantResult{Reference: r.ref, OrderID: r.orderID, RefundID: r.id, Currency: r.currency, Gross: decimal(r.amount), Fee: decimal(0)}
	var j journal
	a, err := s.merchantAccounts(ctx, tx, p.Service, r.buyer, r.currency)
	if err != nil {
		return result, j, err
	}
	var enabled bool
	err = tx.QueryRow(ctx, `SELECT enabled FROM wallets WHERE (environment,brand_id,user_id)=($1,$2,$3) FOR SHARE`,
		s.Environment, s.Brand, r.buyer).Scan(&enabled)
	if err != nil {
		return result, j, err
	}
	extra := min(r.amount-r.reserved, a.available())
	reserved := r.reserved + extra
	status := "pending_funds"
	var journalID *string
	if !enabled || a.wallet == "" {
		status = "pending_review"
	}
	if status != "pending_review" && reserved == r.amount {
		status, reserved = "completed", 0
		if err = s.updateServiceReserve(ctx, tx, a.treasury, -r.reserved); err != nil {
			return result, j, err
		}
		j, err = s.post(ctx, tx, "voucher", nil, []posting{{a.treasury, r.currency, "debit", r.amount}, {a.wallet, r.currency, "credit", r.amount}})
		if err != nil {
			return result, j, err
		}
		journalID = &j.id
	} else if extra > 0 {
		if err = s.updateServiceReserve(ctx, tx, a.treasury, extra); err != nil {
			return result, j, err
		}
	}
	if _, err = tx.Exec(ctx, `UPDATE merchant_refunds SET status=$5,reserved=$6,journal_id=$7
        WHERE (environment,brand_id,service_id,id)=($1,$2,$3,$4)`, s.Environment, s.Brand, p.Service, r.id, status, reserved, journalID); err != nil {
		return result, j, err
	}
	result.State, result.Reserved, result.Net = status, decimal(reserved), decimal(0)
	if status == "completed" {
		result.Net = decimal(r.amount)
		if err = s.reversePurchaseTurnover(ctx, tx, p.Service, r.orderID, r.id, r.buyer, now); err != nil {
			return result, j, err
		}
	} else {
		result.Missing = decimal(r.amount - reserved)
		if status == "pending_review" {
			result.NextAction = "review_wallet"
		} else {
			result.NextAction = "fund_service"
		}
	}
	return result, j, nil
}

func (s MerchantStore) resumeRefunds(ctx context.Context, tx pgx.Tx, p MerchantPrincipal, currency string, now time.Time) error {
	rows, err := tx.Query(ctx, `SELECT r.id::text,r.order_id::text,p.buyer_id::text,o.currency,r.reference,r.status,r.amount,r.reserved
        FROM merchant_refunds r JOIN merchant_purchases p USING (environment,brand_id,service_id,order_id)
        JOIN merchant_orders o ON (r.environment,r.brand_id,r.service_id,r.order_id)=(o.environment,o.brand_id,o.service_id,o.id)
        WHERE (r.environment,r.brand_id,r.service_id,o.currency)=($1,$2,$3,$4) AND r.status<>'completed'
        ORDER BY r.created_at,r.id LIMIT 100 FOR UPDATE OF r`, s.Environment, s.Brand, p.Service, currency)
	if err != nil {
		return err
	}
	pending, err := pgx.CollectRows(rows, func(row pgx.CollectableRow) (refund, error) {
		var r refund
		err := row.Scan(&r.id, &r.orderID, &r.buyer, &r.currency, &r.ref, &r.status, &r.amount, &r.reserved)
		return r, err
	})
	if err != nil {
		return err
	}
	for _, r := range pending {
		result, j, err := s.processOneRefund(ctx, tx, p, r, now)
		if err != nil {
			return err
		}
		if result.State == r.status && result.Reserved == decimal(r.reserved) {
			continue
		}
		if err = s.merchantEvent(ctx, tx, p.Service, "refund/"+r.id, "refund."+result.State, result, j, now); err != nil {
			return err
		}
	}
	return nil
}

// Independently reviewed Sandbox purchases qualify only after settlement.
// Reversals use the original USD basis, with cumulative rounding to preserve conservation.
func (s MerchantStore) reviewPurchase(ctx context.Context, tx pgx.Tx, p MerchantPrincipal, input MerchantCommand, now time.Time) (merchantEffect, error) {
	o, err := s.order(ctx, tx, input.OrderID)
	if err != nil {
		return merchantEffect{}, err
	}
	if o.service != p.Service || !keyPattern.MatchString(input.Evidence) {
		return merchantEffect{}, ErrMerchantScope
	}
	var buyer, root string
	var usd int64
	var settled time.Time
	err = tx.QueryRow(ctx, `SELECT p.buyer_id::text,v.root_id::text,p.settled_at,p.turnover_usd
        FROM merchant_purchases p JOIN vouchers v ON (p.environment,p.brand_id,p.voucher_id)=(v.environment,v.brand_id,v.id)
        WHERE (p.environment,p.brand_id,p.service_id,p.order_id)=($1,$2,$3,$4)`, s.Environment, s.Brand, p.Service, o.id).
		Scan(&buyer, &root, &settled, &usd)
	if errors.Is(err, pgx.ErrNoRows) {
		return merchantEffect{}, ErrMissing
	}
	if err != nil {
		return merchantEffect{}, err
	}
	if p.Actor == buyer {
		return merchantEffect{}, ErrMerchantScope
	}
	// The review actor has a separate scoped role and cannot fund or operate the service.
	if p.Role != "reviewer" {
		return merchantEffect{}, ErrMerchantScope
	}
	if usd <= 0 {
		return merchantEffect{}, ErrPolicy
	}
	tag, err := tx.Exec(ctx, `INSERT INTO merchant_turnover_reviews VALUES ($1,$2,$3,$4,$5,$6,$7,$8) ON CONFLICT DO NOTHING`,
		s.Environment, s.Brand, p.Service, o.id, p.Actor, usd, input.Evidence, now)
	if err != nil {
		return merchantEffect{}, err
	}
	if tag.RowsAffected() != 1 {
		return merchantEffect{}, ErrConflict
	}
	month := financialMonth(settled)
	tag, err = tx.Exec(ctx, `INSERT INTO vip_turnover VALUES ($1,$2,$3,$4,$5::text::date,$6,$7,$8) ON CONFLICT DO NOTHING`,
		s.Environment, s.Brand, "purchase-"+o.id, buyer, month, usd, "purchase-"+root, settled)
	if err != nil {
		return merchantEffect{}, err
	}
	if tag.RowsAffected() != 1 {
		return merchantEffect{}, ErrConflict
	}
	if err = s.reversePurchaseTurnover(ctx, tx, p.Service, o.id, "review-"+o.id, buyer, now); err != nil {
		return merchantEffect{}, err
	}
	if err = s.refreshTurnover(ctx, tx, buyer, month, now); err != nil {
		return merchantEffect{}, err
	}
	return merchantEffect{event: "purchase.reviewed", result: MerchantResult{OrderID: o.id, State: "reviewed", Currency: o.currency, Gross: decimal(o.amount)}}, nil
}

func (s MerchantStore) reversePurchaseTurnover(ctx context.Context, tx pgx.Tx, service, orderID, id, buyer string, now time.Time) error {
	var usd, gross, refunded, reversed int64
	var month string
	operation := "purchase-" + orderID
	err := tx.QueryRow(ctx, `SELECT t.eligible_usd,o.amount,t.month::text,
        coalesce((SELECT sum(r.amount) FROM merchant_refunds r
        WHERE (r.environment,r.brand_id,r.service_id,r.order_id)=(o.environment,o.brand_id,o.service_id,o.id) AND r.status='completed'),0)::bigint,
        coalesce((SELECT sum(usd_amount) FROM vip_turnover_reversals WHERE (environment,brand_id,operation)=($1,$2,$5)),0)::bigint
        FROM merchant_orders o JOIN vip_turnover t ON (o.environment,o.brand_id,t.operation)=(t.environment,t.brand_id,$5)
        WHERE (o.environment,o.brand_id,o.service_id,o.id)=($1,$2,$3,$4)`, s.Environment, s.Brand, service, orderID, operation).
		Scan(&usd, &gross, &month, &refunded, &reversed)
	if errors.Is(err, pgx.ErrNoRows) {
		return nil
	}
	if err != nil {
		return err
	}
	eligible := big.NewRat(usd, gross)
	target := roundUnits(eligible.Mul(eligible, big.NewRat(refunded, 1)))
	if target <= reversed {
		return nil
	}
	if _, err = tx.Exec(ctx, `INSERT INTO vip_turnover_reversals VALUES ($1,$2,$3,$4,$5)`,
		s.Environment, s.Brand, "refund-"+id, operation, target-reversed); err != nil {
		return err
	}
	return s.refreshTurnover(ctx, tx, buyer, month, now)
}
