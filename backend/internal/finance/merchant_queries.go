package finance

import (
	"context"
	"encoding/json"
	"errors"
	"time"

	"github.com/jackc/pgx/v5"
)

type TreasuryStatement struct {
	Currency             string `json:"currency"`
	Opening              string `json:"opening"`
	Sales                string `json:"sales"`
	SaleFees             string `json:"saleFees"`
	Funding              string `json:"funding"`
	Refunds              string `json:"refunds"`
	Issuance             string `json:"issuance"`
	IssuanceFees         string `json:"issuanceFees"`
	SettlementHeld       string `json:"settlementHeld"`
	SettlementFeesQuoted string `json:"settlementFeesQuoted"`
	RefundHeld           string `json:"refundHeld"`
	Closing              string `json:"closing"`
	Reserved             string `json:"reserved"`
	Available            string `json:"available"`
	Reconciled           bool   `json:"reconciled"`
}

func (s MerchantStore) Treasury(ctx context.Context, p MerchantPrincipal) ([]TreasuryStatement, error) {
	if !p.permits("read") {
		return nil, ErrMerchantScope
	}
	rows, err := s.DB.Query(ctx, `WITH accounts AS (
        SELECT * FROM ledger_accounts WHERE (environment,brand_id,service_id,purpose)=($1,$2,$3,'merchant')
    ), posted AS (
        SELECT a.currency,l.side,l.amount,o.amount AS price,q.fee AS sale_fee,
            f.journal_id IS NOT NULL AS funded,r.journal_id IS NOT NULL AS refunded,
            vi.journal_id IS NOT NULL AS issued,
            coalesce((SELECT sum(e.amount) FROM ledger_entries e JOIN ledger_accounts fee ON (e.environment,e.brand_id,e.account_id)=(fee.environment,fee.brand_id,fee.id)
                WHERE (e.environment,e.brand_id,e.journal_id,e.side,fee.purpose)=(l.environment,l.brand_id,l.journal_id,'credit','fee')),0) AS issued_fee
        FROM accounts a JOIN ledger_entries l ON (a.environment,a.brand_id,a.id)=(l.environment,l.brand_id,l.account_id)
        JOIN journals j ON (l.environment,l.brand_id,l.journal_id)=(j.environment,j.brand_id,j.id) AND j.posted
        LEFT JOIN merchant_purchases p ON (a.environment,a.brand_id,a.service_id,l.journal_id)=(p.environment,p.brand_id,p.service_id,p.journal_id)
        LEFT JOIN merchant_orders o ON (p.environment,p.brand_id,p.service_id,p.order_id)=(o.environment,o.brand_id,o.service_id,o.id)
        LEFT JOIN merchant_quotes q ON (p.environment,p.brand_id,p.service_id,p.authorization_id)=(q.environment,q.brand_id,q.service_id,q.id)
        LEFT JOIN merchant_funding_evidence f ON (a.environment,a.brand_id,a.service_id,l.journal_id)=(f.environment,f.brand_id,f.service_id,f.journal_id)
        LEFT JOIN merchant_refunds r ON (a.environment,a.brand_id,a.service_id,l.journal_id)=(r.environment,r.brand_id,r.service_id,r.journal_id)
        LEFT JOIN merchant_issued_vouchers vi ON (a.environment,a.brand_id,a.service_id,l.journal_id)=(vi.environment,vi.brand_id,vi.service_id,vi.journal_id)
    ), totals AS (
        SELECT currency,coalesce(sum(price),0) sales,coalesce(sum(sale_fee),0) sale_fees,
            coalesce(sum(amount) FILTER (WHERE funded),0) funding,coalesce(sum(amount) FILTER (WHERE refunded),0) refunds,
            coalesce(sum(amount) FILTER (WHERE issued),0) issuance,
            coalesce(sum(issued_fee) FILTER (WHERE issued),0) issuance_fees,
            coalesce(sum(CASE side WHEN 'credit' THEN amount ELSE -amount END),0) net
        FROM posted GROUP BY currency
    )
    SELECT a.currency,0::bigint,
        coalesce(t.sales,0)::bigint,coalesce(t.sale_fees,0)::bigint,coalesce(t.funding,0)::bigint,
        coalesce(t.refunds,0)::bigint,coalesce(t.issuance,0)::bigint,coalesce(t.issuance_fees,0)::bigint,
        holds.total::bigint,holds.fees::bigint,refunds.total::bigint,a.balance,a.reserved,a.balance-a.reserved,
        a.balance=coalesce(t.net,0) AND a.balance=coalesce(t.sales-t.sale_fees+t.funding-t.refunds-t.issuance,0)
        AND a.reserved=holds.total+refunds.total
    FROM accounts a LEFT JOIN totals t USING (currency)
    CROSS JOIN LATERAL (SELECT coalesce(sum(gross),0) total,coalesce(sum(fee),0) fees FROM merchant_settlements
        WHERE (environment,brand_id,service_id,currency,status)=(a.environment,a.brand_id,a.service_id,a.currency,'held')) holds
    CROSS JOIN LATERAL (SELECT coalesce(sum(r.reserved),0) total FROM merchant_refunds r
        JOIN merchant_orders o ON (r.environment,r.brand_id,r.service_id,r.order_id)=(o.environment,o.brand_id,o.service_id,o.id)
        WHERE (r.environment,r.brand_id,r.service_id,o.currency)=(a.environment,a.brand_id,a.service_id,a.currency)
        AND r.status<>'completed') refunds ORDER BY a.currency DESC`, s.Environment, s.Brand, p.Service)
	if err != nil {
		return nil, err
	}
	return pgx.CollectRows(rows, func(row pgx.CollectableRow) (TreasuryStatement, error) {
		var item TreasuryStatement
		var opening, sales, saleFees, funding, refunds, issuance, issueFees, settledHold, heldFees, refundHold, closing, reserved, available int64
		err := row.Scan(&item.Currency, &opening, &sales, &saleFees, &funding, &refunds, &issuance, &issueFees, &settledHold, &heldFees, &refundHold,
			&closing, &reserved, &available, &item.Reconciled)
		item.Opening, item.Sales, item.SaleFees, item.Funding = decimal(opening), decimal(sales), decimal(saleFees), decimal(funding)
		item.Refunds, item.Issuance, item.IssuanceFees = decimal(refunds), decimal(issuance), decimal(issueFees)
		item.SettlementHeld, item.SettlementFeesQuoted, item.RefundHeld = decimal(settledHold), decimal(heldFees), decimal(refundHold)
		item.Closing, item.Reserved, item.Available = decimal(closing), decimal(reserved), decimal(available)
		return item, err
	})
}

type MerchantOrderView struct {
	OrderID   string `json:"orderId"`
	OrderKey  string `json:"orderKey"`
	Currency  string `json:"currency"`
	Amount    string `json:"amount"`
	State     string `json:"state"`
	Reference string `json:"reference,omitempty"`
	Refunded  string `json:"refunded"`
	Pending   string `json:"pending"`
}

type MerchantActivity struct {
	Orders     []MerchantOrderView `json:"orders"`
	Operations []MerchantResult    `json:"operations"`
}

func (s MerchantStore) ActivityMerchant(ctx context.Context, p MerchantPrincipal) (MerchantActivity, error) {
	var result MerchantActivity
	if !p.permits("read") {
		return result, ErrMerchantScope
	}
	rows, err := s.DB.Query(ctx, `SELECT o.id::text,o.order_key,o.currency,o.amount,
        CASE WHEN p.order_id IS NOT NULL THEN 'settled'
        WHEN o.expires_at<=$4 THEN 'expired'
        WHEN EXISTS (SELECT 1 FROM merchant_quotes q WHERE (q.environment,q.brand_id,q.service_id,q.order_id)=(o.environment,o.brand_id,o.service_id,o.id)
            AND confirmed_at IS NOT NULL AND expires_at>$4 AND used_at IS NULL) THEN 'authorized' ELSE 'open' END,
        coalesce(p.reference,''),coalesce(r.paid,0)::bigint,coalesce(r.pending,0)::bigint
        FROM merchant_orders o LEFT JOIN merchant_purchases p ON (o.environment,o.brand_id,o.service_id,o.id)=(p.environment,p.brand_id,p.service_id,p.order_id)
        LEFT JOIN LATERAL (SELECT sum(amount) FILTER (WHERE status='completed') paid,sum(amount) FILTER (WHERE status<>'completed') pending
            FROM merchant_refunds WHERE (environment,brand_id,service_id,order_id)=(o.environment,o.brand_id,o.service_id,o.id)) r ON true
        WHERE (o.environment,o.brand_id,o.service_id)=($1,$2,$3) ORDER BY o.created_at DESC,o.id LIMIT 100`, s.Environment, s.Brand, p.Service, s.now())
	if err != nil {
		return result, err
	}
	result.Orders, err = pgx.CollectRows(rows, func(row pgx.CollectableRow) (MerchantOrderView, error) {
		var item MerchantOrderView
		var amount, refunded, pending int64
		err := row.Scan(&item.OrderID, &item.OrderKey, &item.Currency, &amount, &item.State, &item.Reference, &refunded, &pending)
		item.Amount, item.Refunded, item.Pending = decimal(amount), decimal(refunded), decimal(pending)
		return item, err
	})
	if err != nil {
		return result, err
	}
	rows, err = s.DB.Query(ctx, `SELECT payload FROM (
        SELECT DISTINCT ON (reference) payload,occurred_at,reference FROM merchant_events
        WHERE (environment,brand_id,service_id)=($1,$2,$3) ORDER BY reference,state_version DESC,occurred_at DESC
        ) latest ORDER BY occurred_at DESC,reference LIMIT 100`, s.Environment, s.Brand, p.Service)
	if err != nil {
		return result, err
	}
	result.Operations, err = pgx.CollectRows(rows, func(row pgx.CollectableRow) (MerchantResult, error) { return scanMerchantResult(row) })
	if result.Orders == nil {
		result.Orders = []MerchantOrderView{}
	}
	if result.Operations == nil {
		result.Operations = []MerchantResult{}
	}
	return result, err
}

func scanMerchantResult(row pgx.Row) (MerchantResult, error) {
	var item MerchantResult
	var payload []byte
	err := row.Scan(&payload)
	if err != nil {
		return item, err
	}
	err = json.Unmarshal(payload, &item)
	return item, err
}

func (s MerchantStore) Transaction(ctx context.Context, p MerchantPrincipal, reference string) (MerchantResult, error) {
	if !p.permits("read") {
		return MerchantResult{}, ErrMerchantScope
	}
	if !referencePattern.MatchString(reference) {
		return MerchantResult{}, ErrMissing
	}
	return s.transactionForService(ctx, p.Service, reference)
}

func (s MerchantStore) transactionForService(ctx context.Context, service, reference string) (MerchantResult, error) {
	result, err := scanMerchantResult(s.DB.QueryRow(ctx, `SELECT payload FROM merchant_events WHERE (environment,brand_id,service_id,reference)=($1,$2,$3,$4)
        ORDER BY state_version DESC LIMIT 1`, s.Environment, s.Brand, service, reference))
	if !errors.Is(err, pgx.ErrNoRows) {
		return result, err
	}
	var stored []byte
	err = s.DB.QueryRow(ctx, `SELECT operation,status,result FROM merchant_batch_items
        WHERE (environment,brand_id,service_id,reference)=($1,$2,$3,$4)`,
		s.Environment, s.Brand, service, reference).Scan(&result.OperationID, &result.State, &stored)
	if errors.Is(err, pgx.ErrNoRows) {
		return result, ErrMissing
	}
	if err != nil {
		return result, err
	}
	if len(stored) > 0 {
		if err = json.Unmarshal(stored, &result); err != nil {
			return result, err
		}
	}
	result.Reference = reference
	return result, nil
}

func (s MerchantStore) OperationMerchant(ctx context.Context, p MerchantPrincipal, operation string) (MerchantResult, error) {
	if !p.permits("read") {
		return MerchantResult{}, ErrMerchantScope
	}
	if !keyPattern.MatchString(operation) {
		return MerchantResult{}, ErrMissing
	}
	result, err := scanMerchantResult(s.DB.QueryRow(ctx, `SELECT result FROM merchant_operations
        WHERE (environment,brand_id,service_id,operation)=($1,$2,$3,$4)`, s.Environment, s.Brand, p.Service, operation))
	if errors.Is(err, pgx.ErrNoRows) {
		return result, ErrMissing
	}
	return result, err
}

func (s MerchantStore) RunMerchantRefunds(ctx context.Context) error {
	tx, err := s.begin(ctx)
	if err != nil {
		return err
	}
	defer tx.Rollback(ctx)
	rows, err := tx.Query(ctx, `SELECT DISTINCT r.service_id::text,o.currency FROM merchant_refunds r
        JOIN merchant_orders o ON (r.environment,r.brand_id,r.service_id,r.order_id)=(o.environment,o.brand_id,o.service_id,o.id)
        WHERE (r.environment,r.brand_id)=($1,$2) AND r.status<>'completed' ORDER BY 1,2 LIMIT 20`, s.Environment, s.Brand)
	if err != nil {
		return err
	}
	type bucket struct{ service, currency string }
	pending, err := pgx.CollectRows(rows, func(row pgx.CollectableRow) (bucket, error) {
		var b bucket
		err := row.Scan(&b.service, &b.currency)
		return b, err
	})
	if err != nil {
		return err
	}
	for _, b := range pending {
		if err = s.resumeRefunds(ctx, tx, MerchantPrincipal{Service: b.service, Actor: "sandbox-scheduler"}, b.currency, s.now()); err != nil {
			return err
		}
	}
	return tx.Commit(ctx)
}

// The delivery list is operational metadata only. Signing keys never leave the server.
type DeliveryView struct {
	EventID       string            `json:"eventId"`
	DestinationID string            `json:"destinationId"`
	Type          string            `json:"type"`
	Reference     string            `json:"reference"`
	Status        string            `json:"status"`
	Attempts      int               `json:"attempts"`
	Due           time.Time         `json:"dueAt"`
	Error         *string           `json:"error,omitempty"`
	History       []DeliveryAttempt `json:"history"`
}

type DeliveryAttempt struct {
	Number   int        `json:"number"`
	Started  time.Time  `json:"startedAt"`
	Finished *time.Time `json:"finishedAt,omitempty"`
	Outcome  *string    `json:"outcome,omitempty"`
}

func (s MerchantStore) Deliveries(ctx context.Context, p MerchantPrincipal) ([]DeliveryView, error) {
	if !p.permits("read") {
		return nil, ErrMerchantScope
	}
	rows, err := s.DB.Query(ctx, `SELECT d.event_id::text,d.destination_id::text,e.event_type,e.reference,d.status,d.attempts,d.due_at,d.safe_error,
        coalesce((SELECT jsonb_agg(jsonb_build_object('number',a.attempt,'startedAt',a.started_at,'finishedAt',a.finished_at,'outcome',a.outcome) ORDER BY a.attempt DESC)
        FROM merchant_delivery_attempts a WHERE (a.environment,a.brand_id,a.service_id,a.destination_id,a.event_id)=
        (d.environment,d.brand_id,d.service_id,d.destination_id,d.event_id)), '[]'::jsonb)
        FROM merchant_deliveries d JOIN merchant_events e ON (d.environment,d.brand_id,d.service_id,d.event_id)=(e.environment,e.brand_id,e.service_id,e.id)
        WHERE (d.environment,d.brand_id,d.service_id)=($1,$2,$3) ORDER BY e.occurred_at DESC,d.event_id LIMIT 100`, s.Environment, s.Brand, p.Service)
	if err != nil {
		return nil, err
	}
	return pgx.CollectRows(rows, func(row pgx.CollectableRow) (DeliveryView, error) {
		var item DeliveryView
		var history []byte
		err := row.Scan(&item.EventID, &item.DestinationID, &item.Type, &item.Reference, &item.Status, &item.Attempts, &item.Due, &item.Error, &history)
		if err != nil {
			return item, err
		}
		err = json.Unmarshal(history, &item.History)
		return item, err
	})
}
