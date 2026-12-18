package finance

import (
	"context"
	"errors"
	"math/big"
	"strings"
	"time"

	"github.com/jackc/pgx/v5"
)

const sandboxRialRate int64 = 800000

type ManualDeposit struct {
	ID               string    `json:"id"`
	Evidence         string    `json:"evidenceId"`
	Rial             string    `json:"rial"`
	USD              string    `json:"usd"`
	Rate             string    `json:"rialPerUsd"`
	State            string    `json:"state"`
	Reason           *string   `json:"reason,omitempty"`
	Reference        *string   `json:"reference,omitempty"`
	Destination      *string   `json:"destinationCard,omitempty"`
	ReceiptReference *string   `json:"receiptReference,omitempty"`
	Toman            string    `json:"toman"`
	Expires          time.Time `json:"expiresAt"`
}

const manualDepositQuery = `SELECT d.id::text,d.evidence_id::text,d.rial::text,d.usd,d.rate::text,
 CASE WHEN r.journal_id IS NOT NULL THEN 'credited' WHEN r.order_id IS NOT NULL THEN 'rejected'
 WHEN b.evidence_id IS NOT NULL THEN 'review'
 WHEN c.order_id IS NOT NULL THEN 'awaiting_bank_match'
 WHEN d.expires_at<= $3 THEN 'expired' WHEN d.destination_card IS NOT NULL THEN 'awaiting_receipt' ELSE 'awaiting_evidence' END,
 r.reason,j.reference,d.expires_at,d.destination_card,c.bank_reference
 FROM sandbox_deposit_orders d LEFT JOIN sandbox_deposit_reviews r
 ON (r.environment,r.brand_id,r.order_id)=(d.environment,d.brand_id,d.id)
 LEFT JOIN sandbox_bank_statement b ON (b.environment,b.brand_id,b.evidence_id)=(d.environment,d.brand_id,d.evidence_id)
 LEFT JOIN sandbox_manual_card_receipts c ON (c.environment,c.brand_id,c.order_id)=(d.environment,d.brand_id,d.id)
 LEFT JOIN journals j ON (j.environment,j.brand_id,j.id)=(r.environment,r.brand_id,r.journal_id)
 WHERE (d.environment,d.brand_id)=($1,$2)`

func scanManualDeposit(row pgx.Row) (ManualDeposit, error) {
	var d ManualDeposit
	var usd int64
	err := row.Scan(&d.ID, &d.Evidence, &d.Rial, &usd, &d.Rate, &d.State, &d.Reason, &d.Reference, &d.Expires, &d.Destination, &d.ReceiptReference)
	d.USD = decimal(usd)
	if rial, ok := new(big.Rat).SetString(d.Rial); ok {
		d.Toman = rial.Quo(rial, big.NewRat(10, 1)).FloatString(1)
	}
	if errors.Is(err, pgx.ErrNoRows) {
		err = ErrMissing
	}
	return d, err
}

func (s VoucherStore) treasuryRole(ctx context.Context, tx pgx.Tx, actor, role string) error {
	var ok bool
	err := tx.QueryRow(ctx, `SELECT EXISTS (SELECT FROM sandbox_treasury_roles WHERE
 (environment,brand_id,user_id,role)=($1,$2,$3,$4))`, s.Environment, s.Brand, actor, role).Scan(&ok)
	if err == nil && !ok {
		return ErrRestricted
	}
	return err
}

func (s VoucherStore) ManualDeposits(ctx context.Context, actor string, operator bool) ([]ManualDeposit, error) {
	tx, err := s.begin(ctx)
	if err != nil {
		return nil, err
	}
	defer tx.Rollback(ctx)
	query := manualDepositQuery
	args := []any{s.Environment, s.Brand, s.now()}
	if operator {
		err = s.manualDepositOperator(ctx, tx, actor)
		if err != nil {
			return nil, err
		}
	} else {
		query += " AND d.buyer_id=$4"
		args = append(args, actor)
	}
	rows, err := tx.Query(ctx, query+" ORDER BY d.expires_at DESC,d.id LIMIT 100", args...)
	if err != nil {
		return nil, err
	}
	return pgx.CollectRows(rows, func(row pgx.CollectableRow) (ManualDeposit, error) { return scanManualDeposit(row) })
}

func (s VoucherStore) CreateManualDeposit(ctx context.Context, actor, key, rialText string) (ManualDeposit, error) {
	return s.createManualDeposit(ctx, actor, key, rialText, nil)
}

func (s VoucherStore) CreateManualCardDeposit(ctx context.Context, actor, key, rialText, card string) (ManualDeposit, error) {
	if !manualCardPattern.MatchString(card) {
		return ManualDeposit{}, ErrPolicy
	}
	return s.createManualDeposit(ctx, actor, key, rialText, &card)
}

func (s VoucherStore) createManualDeposit(ctx context.Context, actor, key, rialText string, card *string) (ManualDeposit, error) {
	rial, ok := new(big.Int).SetString(rialText, 10)
	if !keyPattern.MatchString(key) || len(rialText) > 12 || !ok || rial.Sign() <= 0 || rial.String() != rialText {
		return ManualDeposit{}, ErrInvalid
	}
	usd := roundUnits(new(big.Rat).SetFrac(new(big.Int).Mul(rial, big.NewInt(units)), big.NewInt(sandboxRialRate)))
	if usd <= 0 {
		return ManualDeposit{}, ErrInvalid
	}
	tx, err := s.begin(ctx)
	if err != nil {
		return ManualDeposit{}, err
	}
	defer tx.Rollback(ctx)
	now := s.now()
	if _, _, err = s.tier(ctx, tx, actor, now); err != nil {
		return ManualDeposit{}, err
	}
	var version *int
	if card != nil {
		p, err := s.activePolicy(ctx, tx)
		if err != nil {
			return ManualDeposit{}, err
		}
		version = &p.version
	}
	_, err = tx.Exec(ctx, `INSERT INTO sandbox_deposit_orders
 (environment,brand_id,buyer_id,request_key,rial,usd,rate,expires_at,destination_card,policy_version)
 VALUES ($1,$2,$3,$4,$5,$6,$7,$8,$9,$10) ON CONFLICT (environment,brand_id,buyer_id,request_key) DO NOTHING`,
		s.Environment, s.Brand, actor, key, rial.Int64(), usd, sandboxRialRate, now.Add(15*time.Minute), card, version)
	if err != nil {
		return ManualDeposit{}, err
	}
	d, err := scanManualDeposit(tx.QueryRow(ctx, manualDepositQuery+" AND d.buyer_id=$4 AND d.request_key=$5", s.Environment, s.Brand, now, actor, key))
	if err != nil {
		return d, err
	}
	if d.Rial != rialText || (d.Destination == nil) != (card == nil) {
		return d, ErrConflict
	}
	return d, tx.Commit(ctx)
}

func (s VoucherStore) DecideManualDeposit(ctx context.Context, actor, id, action, reason string) (ManualDeposit, error) {
	if !uuidPattern.MatchString(id) || strings.TrimSpace(reason) == "" || len(reason) > 300 {
		return ManualDeposit{}, ErrInvalid
	}
	role := "reviewer"
	if action == "observe" {
		role = "evidence"
	} else if action != "approve" && action != "reject" {
		return ManualDeposit{}, ErrInvalid
	}
	tx, err := s.begin(ctx)
	if err != nil {
		return ManualDeposit{}, err
	}
	defer tx.Rollback(ctx)
	if err = s.treasuryRole(ctx, tx, actor, role); err != nil {
		return ManualDeposit{}, err
	}
	now := s.now()
	var buyer, evidence string
	var rial, usd int64
	var expiry time.Time
	err = tx.QueryRow(ctx, `SELECT buyer_id::text,evidence_id::text,rial,usd,expires_at FROM sandbox_deposit_orders
 WHERE (environment,brand_id,id)=($1,$2,$3) FOR UPDATE`, s.Environment, s.Brand, id).Scan(&buyer, &evidence, &rial, &usd, &expiry)
	if errors.Is(err, pgx.ErrNoRows) {
		return ManualDeposit{}, ErrMissing
	}
	if err != nil {
		return ManualDeposit{}, err
	}
	if buyer == actor {
		return ManualDeposit{}, ErrRestricted
	}
	d, err := scanManualDeposit(tx.QueryRow(ctx, manualDepositQuery+" AND d.id=$4", s.Environment, s.Brand, now, id))
	if err != nil {
		return d, err
	}
	if d.State == "credited" || d.State == "rejected" {
		if action == "approve" && d.State == "credited" || action == "reject" && d.State == "rejected" {
			return d, nil
		}
		return d, ErrConflict
	}
	if action == "observe" {
		if d.Destination != nil {
			return d, ErrInvalid
		}
		if !now.Before(expiry) {
			return d, ErrStale
		}
		_, err = tx.Exec(ctx, `INSERT INTO sandbox_bank_statement(environment,brand_id,evidence_id,rial,observed_at) VALUES ($1,$2,$3,$4,$5) ON CONFLICT DO NOTHING`, s.Environment, s.Brand, evidence, rial, now)
	} else {
		var journalID *string
		if action == "approve" {
			var observed bool
			err = tx.QueryRow(ctx, `SELECT EXISTS (SELECT FROM sandbox_bank_statement WHERE (environment,brand_id,evidence_id,rial)=($1,$2,$3,$4)
   AND observed_at<$5 AND ($6::text IS NULL OR (destination_card=$6 AND bank_reference=$7 AND observer_id<>$8)))`, s.Environment, s.Brand, evidence, rial, expiry, d.Destination, d.ReceiptReference, actor).Scan(&observed)
			if err != nil {
				return d, err
			}
			if !observed {
				return d, ErrStale
			}
			var wallet, funding string
			err = tx.QueryRow(ctx, `SELECT w.id::text,f.id::text FROM ledger_accounts w JOIN ledger_accounts f USING (environment,brand_id,currency)
   JOIN wallets u ON (w.environment,w.brand_id,w.owner_id)=(u.environment,u.brand_id,u.user_id)
   WHERE (w.environment,w.brand_id,w.owner_id,w.currency)=($1,$2,$3,'USD') AND f.purpose='funding' AND u.enabled`,
				s.Environment, s.Brand, buyer).Scan(&wallet, &funding)
			if err != nil {
				return d, err
			}
			j, err := s.post(ctx, tx, "voucher", nil, []posting{{funding, "USD", "debit", usd}, {wallet, "USD", "credit", usd}})
			if err != nil {
				return d, err
			}
			journalID = &j.id
			if _, err = tx.Exec(ctx, `INSERT INTO financial_outbox (environment,brand_id,journal_id,event_type,payload)
   VALUES ($1,$2,$3,'deposit.credited',jsonb_build_object('orderId',$4::text,'reference',$5::text))`,
				s.Environment, s.Brand, j.id, id, j.reference); err != nil {
				return d, err
			}
		}
		_, err = tx.Exec(ctx, `INSERT INTO sandbox_deposit_reviews VALUES ($1,$2,$3,$4,$5,$6,$7)`, s.Environment, s.Brand, id, actor, reason, journalID, now)
	}
	if err != nil {
		return d, err
	}
	d, err = scanManualDeposit(tx.QueryRow(ctx, manualDepositQuery+" AND d.id=$4", s.Environment, s.Brand, now, id))
	if err != nil {
		return d, err
	}
	return d, tx.Commit(ctx)
}

type RialPosition struct {
	ObservedRial  string `json:"observedRial"`
	AllocatedRial string `json:"allocatedRial"`
	CreditedUSD   string `json:"creditedUsd"`
	StressUSD     string `json:"stressUsd"`
	GapUSD        string `json:"gapUsd"`
}

func (s VoucherStore) ManualRialPosition(ctx context.Context, actor string) (RialPosition, error) {
	tx, err := s.begin(ctx)
	if err != nil {
		return RialPosition{}, err
	}
	defer tx.Rollback(ctx)
	if err = s.treasuryRole(ctx, tx, actor, "reviewer"); err != nil {
		return RialPosition{}, err
	}
	var p RialPosition
	var amount, credit int64
	err = tx.QueryRow(ctx, `SELECT coalesce(sum(b.rial),0)::text,
 coalesce(sum(b.rial) FILTER (WHERE r.journal_id IS NOT NULL),0)::bigint,
 coalesce(sum(d.usd) FILTER (WHERE r.journal_id IS NOT NULL),0)::bigint
 FROM sandbox_bank_statement b JOIN sandbox_deposit_orders d
 ON (b.environment,b.brand_id,b.evidence_id)=(d.environment,d.brand_id,d.evidence_id)
 LEFT JOIN sandbox_deposit_reviews r ON (d.environment,d.brand_id,d.id)=(r.environment,r.brand_id,r.order_id)
 WHERE (b.environment,b.brand_id)=($1,$2)`, s.Environment, s.Brand).Scan(&p.ObservedRial, &amount, &credit)
	if err != nil {
		return p, err
	}
	// At 1,000,000 IRR/USD, one rial is one USD micro-unit.
	p.AllocatedRial = big.NewInt(amount).String()
	p.CreditedUSD, p.StressUSD, p.GapUSD = decimal(credit), decimal(amount), decimal(max(0, credit-amount))
	return p, nil
}
