package finance

import (
	"context"
	"encoding/hex"
	"errors"
	"strings"
	"time"

	"github.com/jackc/pgx/v5"
)

const sandboxCryptoQuoteSource = "sandbox-usdt-usd-parity-fixture"

type SandboxCryptoOrder struct {
	ID                 string    `json:"id"`
	Amount             string    `json:"amount"`
	USD                string    `json:"usd"`
	Network            string    `json:"network"`
	Contract           string    `json:"contract"`
	Destination        string    `json:"destination"`
	QuoteSource        string    `json:"quoteSource"`
	QuoteVersion       int       `json:"quoteVersion"`
	ExpiresAt          time.Time `json:"expiresAt"`
	State              string    `json:"state"`
	Attempt            int       `json:"attempt"`
	TXID               *string   `json:"txid,omitempty"`
	Reason             *string   `json:"reason,omitempty"`
	RecoveryEventIndex *int32    `json:"recoveryEventIndex,omitempty"`
	RecoveryCycle      *int32    `json:"recoveryCycle,omitempty"`
	RecoveryShortfall  *string   `json:"recoveryShortfall,omitempty"`
	Reference          *string   `json:"reference,omitempty"`
}

type SandboxChainEvent struct {
	TXID        string `json:"txid"`
	Index       int32  `json:"eventIndex"`
	Contract    string `json:"contract"`
	Beneficiary string `json:"beneficiary"`
	Amount      string `json:"amount"`
	Executed    bool   `json:"executed"`
	Finalized   bool   `json:"finalized"`
}

// Each claim is joined to its own order, including orders awaiting their first claim.
const cryptoOrders = `SELECT o.id::text,o.native_amount,o.usd,o.network,o.asset_contract,o.destination,o.quote_source,o.quote_version,o.expires_at,
 CASE WHEN z.txid IS NOT NULL THEN 'credited' WHEN v.journal_id IS NOT NULL THEN 'reversed' WHEN x.txid IS NOT NULL THEN 'disputed' WHEN r.journal_id IS NOT NULL THEN 'credited' WHEN r.reason IS NOT NULL THEN 'exception' WHEN c.txid IS NOT NULL THEN 'under_review' ELSE 'ordered' END,
 COALESCE(c.attempt,0),c.txid,r.reason,j.reference,
 CASE WHEN x.txid IS NOT NULL AND y.txid IS NULL AND v.journal_id IS NULL THEN x.event_index END,
 CASE WHEN x.txid IS NOT NULL AND y.txid IS NULL AND v.journal_id IS NULL THEN o.usd-x.held_usd-COALESCE(f.amount,0) END,
 CASE WHEN x.txid IS NOT NULL AND y.txid IS NULL AND v.journal_id IS NULL THEN x.cycle END
 FROM sandbox_crypto_orders o
 LEFT JOIN LATERAL (
     SELECT c.* FROM sandbox_crypto_claims c
     WHERE (c.environment,c.brand_id,c.order_id)=(o.environment,o.brand_id,o.id)
     ORDER BY c.attempt DESC LIMIT 1
 ) c ON true
 LEFT JOIN sandbox_crypto_reviews r ON (r.environment,r.brand_id,r.order_id,r.attempt)=(c.environment,c.brand_id,c.order_id,c.attempt)
 LEFT JOIN LATERAL (
     SELECT x.* FROM sandbox_chain_orphans x WHERE (x.environment,x.brand_id,x.network,x.txid,x.event_index)=(r.environment,r.brand_id,r.network,r.txid,r.event_index)
     ORDER BY x.cycle DESC LIMIT 1
 ) x ON true
 LEFT JOIN sandbox_chain_reversals v ON (v.environment,v.brand_id,v.network,v.txid,v.event_index,v.cycle)=(x.environment,x.brand_id,x.network,x.txid,x.event_index,x.cycle)
 LEFT JOIN sandbox_chain_reinstatements z ON (z.environment,z.brand_id,z.network,z.txid,z.event_index,z.cycle)=(x.environment,x.brand_id,x.network,x.txid,x.event_index,x.cycle)
 LEFT JOIN sandbox_chain_reinclusions y ON (y.environment,y.brand_id,y.network,y.txid,y.event_index,y.cycle)=(x.environment,x.brand_id,x.network,x.txid,x.event_index,x.cycle)
 LEFT JOIN sandbox_chain_recovery_funds f ON (f.environment,f.brand_id,f.network,f.txid,f.event_index,f.cycle)=(x.environment,x.brand_id,x.network,x.txid,x.event_index,x.cycle)
 LEFT JOIN LATERAL (
     SELECT prior.journal_id FROM sandbox_chain_reinstatements prior
     WHERE (prior.environment,prior.brand_id,prior.network,prior.txid,prior.event_index)=(x.environment,x.brand_id,x.network,x.txid,x.event_index)
     AND prior.cycle<x.cycle AND prior.journal_id IS NOT NULL ORDER BY prior.cycle DESC LIMIT 1
 ) prior ON true
 LEFT JOIN journals j ON (j.environment,j.brand_id,j.id)=(r.environment,r.brand_id,COALESCE(z.journal_id,v.journal_id,prior.journal_id,r.journal_id))
 WHERE (o.environment,o.brand_id)=($1,$2)`

func scanCryptoOrder(row pgx.Row) (SandboxCryptoOrder, error) {
	var o SandboxCryptoOrder
	var amount, usd int64
	var shortfall *int64
	err := row.Scan(&o.ID, &amount, &usd, &o.Network, &o.Contract, &o.Destination, &o.QuoteSource, &o.QuoteVersion, &o.ExpiresAt, &o.State, &o.Attempt, &o.TXID, &o.Reason, &o.Reference, &o.RecoveryEventIndex, &shortfall, &o.RecoveryCycle)
	if errors.Is(err, pgx.ErrNoRows) {
		return o, ErrMissing
	}
	o.Amount, o.USD = decimal(amount), decimal(usd)
	if shortfall != nil {
		value := decimal(*shortfall)
		o.RecoveryShortfall = &value
	}
	return o, err
}

func validSandboxTXID(txid string) bool {
	_, err := hex.DecodeString(txid)
	return len(txid) == 64 && err == nil
}

func (s VoucherStore) CryptoOrders(ctx context.Context, actor string, review bool) ([]SandboxCryptoOrder, error) {
	tx, err := s.begin(ctx)
	if err != nil {
		return nil, err
	}
	defer tx.Rollback(ctx)
	args := []any{s.Environment, s.Brand}
	query := cryptoOrders
	if review {
		if err = s.treasuryRole(ctx, tx, actor, "reviewer"); err != nil {
			return nil, err
		}
		query += " AND c.txid IS NOT NULL"
	} else {
		query += " AND o.buyer_id=$3"
		args = append(args, actor)
	}
	rows, err := tx.Query(ctx, query+" ORDER BY o.quoted_at DESC,o.id LIMIT 100", args...)
	if err != nil {
		return nil, err
	}
	return pgx.CollectRows(rows, func(row pgx.CollectableRow) (SandboxCryptoOrder, error) { return scanCryptoOrder(row) })
}

func (s VoucherStore) CreateCryptoOrder(ctx context.Context, actor, key, value string) (SandboxCryptoOrder, error) {
	amount, err := parseAmount(value)
	if err != nil || !keyPattern.MatchString(key) {
		return SandboxCryptoOrder{}, ErrInvalid
	}
	tx, err := s.begin(ctx)
	if err != nil {
		return SandboxCryptoOrder{}, err
	}
	defer tx.Rollback(ctx)
	now := s.now()
	if _, _, err = s.tier(ctx, tx, actor, now); err != nil {
		return SandboxCryptoOrder{}, err
	}
	// This explicitly named provider fixture quotes one test USDT for one test USD.
	_, err = tx.Exec(ctx, `INSERT INTO sandbox_crypto_orders(environment,brand_id,buyer_id,request_key,native_amount,usd,network,asset_contract,native_precision,quote_source,quote_version,quoted_at,expires_at)
 VALUES ($1,$2,$3,$4,$5,$5,'TRON','SIM-USDT-TRON',6,$6,1,$7,$8) ON CONFLICT(environment,brand_id,buyer_id,request_key) DO NOTHING`,
		s.Environment, s.Brand, actor, key, amount, sandboxCryptoQuoteSource, now, now.Add(15*time.Minute))
	if err != nil {
		return SandboxCryptoOrder{}, err
	}
	o, err := scanCryptoOrder(tx.QueryRow(ctx, cryptoOrders+" AND o.buyer_id=$3 AND o.request_key=$4", s.Environment, s.Brand, actor, key))
	if err != nil {
		return o, err
	}
	if o.Amount != decimal(amount) {
		return o, ErrConflict
	}
	return o, tx.Commit(ctx)
}

func (s VoucherStore) ClaimCryptoOrder(ctx context.Context, actor, id, txid string) (SandboxCryptoOrder, error) {
	txid = strings.ToLower(txid)
	if !uuidPattern.MatchString(id) || !validSandboxTXID(txid) {
		return SandboxCryptoOrder{}, ErrInvalid
	}
	tx, err := s.begin(ctx)
	if err != nil {
		return SandboxCryptoOrder{}, err
	}
	defer tx.Rollback(ctx)
	if _, err = scanCryptoOrder(tx.QueryRow(ctx, cryptoOrders+" AND o.id=$3 AND o.buyer_id=$4", s.Environment, s.Brand, id, actor)); err != nil {
		return SandboxCryptoOrder{}, err
	}
	_, err = tx.Exec(ctx, `INSERT INTO sandbox_crypto_claims(environment,brand_id,order_id,txid,claimed_at) VALUES ($1,$2,$3,$4,$5) ON CONFLICT DO NOTHING`, s.Environment, s.Brand, id, txid, s.now())
	if err != nil {
		return SandboxCryptoOrder{}, err
	}
	o, err := scanCryptoOrder(tx.QueryRow(ctx, cryptoOrders+" AND o.id=$3", s.Environment, s.Brand, id))
	if err != nil {
		return o, err
	}
	if o.TXID == nil || *o.TXID != txid {
		return o, ErrConflict
	}
	return o, tx.Commit(ctx)
}

// CorrectCryptoClaim appends a new claim only after an exception was recorded.
// An exact retry is tied to the same previous attempt and cannot create another.
func (s VoucherStore) CorrectCryptoClaim(ctx context.Context, actor, id, txid string, previous int) (SandboxCryptoOrder, error) {
	txid = strings.ToLower(txid)
	if !uuidPattern.MatchString(id) || !validSandboxTXID(txid) || previous < 1 || previous >= 2147483647 {
		return SandboxCryptoOrder{}, ErrInvalid
	}
	tx, err := s.begin(ctx)
	if err != nil {
		return SandboxCryptoOrder{}, err
	}
	defer tx.Rollback(ctx)
	query := cryptoOrders + " AND o.id=$3 AND o.buyer_id=$4"
	o, err := scanCryptoOrder(tx.QueryRow(ctx, query, s.Environment, s.Brand, id, actor))
	if err != nil {
		return o, err
	}
	if o.Attempt == previous+1 && o.TXID != nil && *o.TXID == txid {
		return o, nil
	}
	if o.Attempt != previous || o.State != "exception" {
		return o, ErrStale
	}
	_, err = tx.Exec(ctx, `INSERT INTO sandbox_crypto_claims(environment,brand_id,order_id,txid,claimed_at,attempt)
 VALUES ($1,$2,$3,$4,$5,$6)`, s.Environment, s.Brand, id, txid, s.now(), previous+1)
	if err != nil {
		return o, err
	}
	o, err = scanCryptoOrder(tx.QueryRow(ctx, query, s.Environment, s.Brand, id, actor))
	if err != nil {
		return o, err
	}
	return o, tx.Commit(ctx)
}

func (s VoucherStore) ObserveCryptoEvent(ctx context.Context, actor string, event SandboxChainEvent) error {
	event.TXID = strings.ToLower(event.TXID)
	units, err := parseAmount(event.Amount)
	if err != nil || !validSandboxTXID(event.TXID) || event.Index < 0 || !keyPattern.MatchString(event.Contract) || !keyPattern.MatchString(event.Beneficiary) {
		return ErrInvalid
	}
	tx, err := s.begin(ctx)
	if err != nil {
		return err
	}
	defer tx.Rollback(ctx)
	if err = s.treasuryRole(ctx, tx, actor, "evidence"); err != nil {
		return err
	}
	tag, err := tx.Exec(ctx, `INSERT INTO sandbox_chain_events VALUES ($1,$2,'TRON',$3,$4,$5,$6,$7,$8,$9,$10,$11) ON CONFLICT DO NOTHING`,
		s.Environment, s.Brand, event.TXID, event.Index, event.Contract, event.Beneficiary, units, event.Executed, event.Finalized, actor, s.now())
	if err != nil {
		return err
	}
	if tag.RowsAffected() == 0 {
		var same bool
		err = tx.QueryRow(ctx, `SELECT (asset_contract,beneficiary,native_amount,executed,observer_id)=($5,$6,$7,$8,$9)
 FROM sandbox_chain_events WHERE (environment,brand_id,network,txid,event_index)=($1,$2,'TRON',$3,$4)`,
			s.Environment, s.Brand, event.TXID, event.Index, event.Contract, event.Beneficiary, units, event.Executed, actor).Scan(&same)
		if err != nil {
			return err
		}
		if !same {
			return ErrConflict
		}
	}
	if event.Finalized {
		_, err = tx.Exec(ctx, `INSERT INTO sandbox_chain_finality VALUES ($1,$2,'TRON',$3,$4,$5) ON CONFLICT DO NOTHING`,
			s.Environment, s.Brand, event.TXID, event.Index, s.now())
		if err != nil {
			return err
		}
	}

	return tx.Commit(ctx)
}

func (s VoucherStore) ReviewCryptoOrder(ctx context.Context, actor, id string) (SandboxCryptoOrder, error) {
	return s.ReviewCryptoAttempt(ctx, actor, id, 1)
}

func (s VoucherStore) ReviewCryptoAttempt(ctx context.Context, actor, id string, attempt int) (SandboxCryptoOrder, error) {
	if !uuidPattern.MatchString(id) || attempt < 1 {
		return SandboxCryptoOrder{}, ErrInvalid
	}
	tx, err := s.begin(ctx)
	if err != nil {
		return SandboxCryptoOrder{}, err
	}
	defer tx.Rollback(ctx)
	if err = s.treasuryRole(ctx, tx, actor, "reviewer"); err != nil {
		return SandboxCryptoOrder{}, err
	}
	query := cryptoOrders + " AND o.id=$3 AND o.buyer_id<>$4"
	o, err := scanCryptoOrder(tx.QueryRow(ctx, query, s.Environment, s.Brand, id, actor))
	if err != nil {
		return o, err
	}
	if o.Attempt != attempt {
		return o, ErrStale
	}
	if o.State == "credited" || o.State == "exception" || o.State == "disputed" || o.State == "reversed" {
		return o, nil
	}
	if o.TXID == nil {
		return o, ErrStale
	}
	rows, err := tx.Query(ctx, `SELECT e.event_index,asset_contract,beneficiary,native_amount,executed,(e.finalized OR f.recorded_at IS NOT NULL),e.observer_id::text,e.observed_at,(x.txid IS NOT NULL AND z.txid IS NULL)
 FROM sandbox_chain_events e LEFT JOIN sandbox_chain_finality f USING(environment,brand_id,network,txid,event_index)
 LEFT JOIN LATERAL (
     SELECT x.* FROM sandbox_chain_orphans x WHERE (x.environment,x.brand_id,x.network,x.txid,x.event_index)=(e.environment,e.brand_id,e.network,e.txid,e.event_index)
     ORDER BY x.cycle DESC LIMIT 1
 ) x ON true
 LEFT JOIN sandbox_chain_reinstatements z ON (z.environment,z.brand_id,z.network,z.txid,z.event_index,z.cycle)=(x.environment,x.brand_id,x.network,x.txid,x.event_index,x.cycle)
 WHERE (e.environment,e.brand_id,e.network,e.txid)=($1,$2,$3,$4) ORDER BY e.event_index`, s.Environment, s.Brand, o.Network, *o.TXID)
	if err != nil {
		return o, err
	}
	type observation struct {
		index                           int32
		contract, beneficiary, observer string
		amount                          int64
		executed, finalized, orphaned   bool
		observed                        time.Time
	}
	events, err := pgx.CollectRows(rows, func(r pgx.CollectableRow) (observation, error) {
		var e observation
		err := r.Scan(&e.index, &e.contract, &e.beneficiary, &e.amount, &e.executed, &e.finalized, &e.observer, &e.observed, &e.orphaned)
		return e, err
	})
	if err != nil {
		return o, err
	}
	if len(events) == 0 {
		return o, ErrStale
	}
	var matches []observation
	for _, e := range events {
		if e.beneficiary == o.Destination && e.contract == o.Contract && e.observer != actor {
			matches = append(matches, e)
		}
	}
	reason := ""
	var event observation
	switch len(matches) {
	case 0:
		reason = "unmatched_attribution"
	case 1:
		event = matches[0]
		switch {
		case event.orphaned:
			reason = "orphaned_receipt"
		case !event.executed:
			reason = "execution_failed"
		case !event.finalized:
			return o, ErrStale
		case !event.observed.Before(o.ExpiresAt):
			reason = "late_receipt"
		case decimal(event.amount) != o.Amount:
			reason = "amount_mismatch"
		}
	default:
		reason = "ambiguous_receipt"
	}
	now := s.now()
	if reason != "" {
		_, err = tx.Exec(ctx, `INSERT INTO sandbox_crypto_reviews(environment,brand_id,order_id,reviewer_id,reviewed_at,reason,attempt)
 VALUES ($1,$2,$3,$4,$5,$6,$7)`, s.Environment, s.Brand, id, actor, now, reason, attempt)
	} else {
		var wallet, funding string
		err = tx.QueryRow(ctx, `SELECT w.id::text,f.id::text FROM ledger_accounts w JOIN ledger_accounts f USING(environment,brand_id,currency)
 JOIN sandbox_crypto_orders o ON (o.environment,o.brand_id,o.buyer_id)=(w.environment,w.brand_id,w.owner_id)
 JOIN wallets u ON (u.environment,u.brand_id,u.user_id)=(w.environment,w.brand_id,w.owner_id)
 WHERE (o.environment,o.brand_id,o.id)=($1,$2,$3) AND w.currency='USD' AND f.purpose='funding' AND u.enabled`, s.Environment, s.Brand, id).Scan(&wallet, &funding)
		if err != nil {
			return o, err
		}
		// The persisted fixture quote locks USD micros to native six-place units.
		usd, err := parseAmount(o.USD)
		if err != nil {
			return o, err
		}
		j, err := s.post(ctx, tx, "voucher", nil, []posting{{funding, "USD", "debit", usd}, {wallet, "USD", "credit", usd}})
		if err != nil {
			return o, err
		}
		_, err = tx.Exec(ctx, `INSERT INTO sandbox_crypto_reviews(environment,brand_id,order_id,reviewer_id,reviewed_at,network,txid,event_index,journal_id,attempt)
 VALUES ($1,$2,$3,$4,$5,$6,$7,$8,$9,$10)`, s.Environment, s.Brand, id, actor, now, o.Network, *o.TXID, event.index, j.id, attempt)
		if err != nil {
			return o, err
		}
		_, err = tx.Exec(ctx, `INSERT INTO financial_outbox (environment,brand_id,journal_id,event_type,payload)
 VALUES ($1,$2,$3,'deposit.credited',jsonb_build_object('orderId',$4::text,'reference',$5::text))`, s.Environment, s.Brand, j.id, id, j.reference)
		if err != nil {
			return o, err
		}
	}
	if err != nil {
		return o, err
	}
	o, err = scanCryptoOrder(tx.QueryRow(ctx, query, s.Environment, s.Brand, id, actor))
	if err != nil {
		return o, err
	}
	return o, tx.Commit(ctx)
}
