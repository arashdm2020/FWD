package finance

import (
	"context"
	"errors"
	"strings"

	"github.com/jackc/pgx/v5"
)

type SandboxCryptoEventKey struct {
	TXID  string `json:"txid"`
	Index int32  `json:"eventIndex"`
	Cycle int32  `json:"cycle,omitempty"`
}

func (key SandboxCryptoEventKey) cycle() int32 {
	if key.Cycle == 0 {
		return 1
	}
	return key.Cycle
}

func (s VoucherStore) OrphanCryptoEvent(ctx context.Context, actor string, key SandboxCryptoEventKey) error {
	key.TXID = strings.ToLower(key.TXID)
	if !validSandboxTXID(key.TXID) || key.Index < 0 || key.Cycle < 0 {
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
	var last int32
	var closed bool
	var buyer, account *string
	var usd, available *int64
	err = tx.QueryRow(ctx, `SELECT COALESCE(x.cycle,0),y.txid IS NOT NULL,o.buyer_id::text,a.id::text,o.usd,a.balance-a.reserved
 FROM sandbox_chain_events e LEFT JOIN LATERAL (
     SELECT x.* FROM sandbox_chain_orphans x WHERE (x.environment,x.brand_id,x.network,x.txid,x.event_index)=(e.environment,e.brand_id,e.network,e.txid,e.event_index)
     ORDER BY x.cycle DESC LIMIT 1
 ) x ON true
 LEFT JOIN sandbox_chain_reinstatements y ON (y.environment,y.brand_id,y.network,y.txid,y.event_index,y.cycle)=(x.environment,x.brand_id,x.network,x.txid,x.event_index,x.cycle)
 LEFT JOIN sandbox_crypto_reviews r ON (r.environment,r.brand_id,r.network,r.txid,r.event_index)=(e.environment,e.brand_id,e.network,e.txid,e.event_index)
 LEFT JOIN sandbox_crypto_orders o ON (o.environment,o.brand_id,o.id)=(r.environment,r.brand_id,r.order_id)
 LEFT JOIN ledger_accounts a ON (a.environment,a.brand_id,a.owner_id,a.currency)=(o.environment,o.brand_id,o.buyer_id,'USD')
 WHERE (e.environment,e.brand_id,e.network,e.txid,e.event_index)=($1,$2,'TRON',$3,$4)`, s.Environment, s.Brand, key.TXID, key.Index).
		Scan(&last, &closed, &buyer, &account, &usd, &available)
	if errors.Is(err, pgx.ErrNoRows) {
		return ErrMissing
	}
	if err != nil {
		return err
	}
	if key.cycle() <= last {
		return nil
	}
	if key.cycle()-last != 1 || (last != 0 && !closed) {
		return ErrConflict
	}

	var hold *string
	var held int64
	if account != nil && available != nil && usd != nil && buyer != nil && *available > 0 {
		// Lock the wallet before determining the remaining exposure if other posting paths are concurrent.
		err = tx.QueryRow(ctx, `SELECT balance-reserved FROM ledger_accounts WHERE (environment,brand_id,id)=($1,$2,$3) FOR UPDATE`, s.Environment, s.Brand, *account).Scan(available)
		if err != nil {
			return err
		}
		held = min(*available, *usd)
		if held > 0 {
			id, err := s.reserveInTx(ctx, tx, *buyer, "USD", held, nil)
			if err != nil {
				return err
			}
			hold = &id
		}
	}
	_, err = tx.Exec(ctx, `INSERT INTO sandbox_chain_orphans(environment,brand_id,network,txid,event_index,observer_id,recorded_at,hold_id,held_usd,cycle) VALUES ($1,$2,'TRON',$3,$4,$5,$6,$7,$8,$9)`,
		s.Environment, s.Brand, key.TXID, key.Index, actor, s.now(), hold, held, key.cycle())
	if err != nil {
		return err
	}
	return tx.Commit(ctx)
}

func (s VoucherStore) ReverseOrphanedCryptoCredit(ctx context.Context, actor string, key SandboxCryptoEventKey) (string, error) {
	key.TXID = strings.ToLower(key.TXID)
	if !validSandboxTXID(key.TXID) || key.Index < 0 || key.Cycle < 0 {
		return "", ErrInvalid
	}
	tx, err := s.begin(ctx)
	if err != nil {
		return "", err
	}
	defer tx.Rollback(ctx)
	if err = s.treasuryRole(ctx, tx, actor, "reviewer"); err != nil {
		return "", err
	}
	var observer, buyer, original string
	var hold, recovery, existing *string
	var reIncluded bool
	var held, recovered, usd int64
	err = tx.QueryRow(ctx, `SELECT x.observer_id::text,o.buyer_id::text,COALESCE(prior.journal_id,r.journal_id)::text,x.hold_id::text,x.held_usd,o.usd,j.reference,y.txid IS NOT NULL,f.hold_id::text,COALESCE(f.amount,0)
 FROM sandbox_chain_orphans x JOIN sandbox_crypto_reviews r USING(environment,brand_id,network,txid,event_index)
 JOIN sandbox_crypto_orders o ON (o.environment,o.brand_id,o.id)=(r.environment,r.brand_id,r.order_id)
 LEFT JOIN sandbox_chain_reversals v ON (v.environment,v.brand_id,v.network,v.txid,v.event_index,v.cycle)=(x.environment,x.brand_id,x.network,x.txid,x.event_index,x.cycle)
 LEFT JOIN sandbox_chain_reinclusions y ON (y.environment,y.brand_id,y.network,y.txid,y.event_index,y.cycle)=(x.environment,x.brand_id,x.network,x.txid,x.event_index,x.cycle)
 LEFT JOIN sandbox_chain_recovery_funds f ON (f.environment,f.brand_id,f.network,f.txid,f.event_index,f.cycle)=(x.environment,x.brand_id,x.network,x.txid,x.event_index,x.cycle)
 LEFT JOIN LATERAL (
     SELECT prior.journal_id FROM sandbox_chain_reinstatements prior
     WHERE (prior.environment,prior.brand_id,prior.network,prior.txid,prior.event_index)=(x.environment,x.brand_id,x.network,x.txid,x.event_index)
     AND prior.cycle<x.cycle AND prior.journal_id IS NOT NULL ORDER BY prior.cycle DESC LIMIT 1
 ) prior ON true
 LEFT JOIN journals j ON (j.environment,j.brand_id,j.id)=(v.environment,v.brand_id,v.journal_id)
 WHERE (x.environment,x.brand_id,x.network,x.txid,x.event_index,x.cycle)=($1,$2,'TRON',$3,$4,$5)`, s.Environment, s.Brand, key.TXID, key.Index, key.cycle()).
		Scan(&observer, &buyer, &original, &hold, &held, &usd, &existing, &reIncluded, &recovery, &recovered)
	if errors.Is(err, pgx.ErrNoRows) {
		return "", ErrMissing
	}
	if err != nil {
		return "", err
	}
	if actor == observer || actor == buyer {
		return "", ErrRestricted
	}
	if existing != nil {
		return *existing, nil
	}
	if reIncluded {
		return "", ErrConflict
	}
	if held+recovered != usd {
		return "", ErrFunds
	}
	for _, reserved := range []*string{hold, recovery} {
		if reserved != nil {
			if _, err = s.resolveHoldInTx(ctx, tx, buyer, *reserved, ""); err != nil {
				return "", err
			}
		}
	}

	entries, err := s.inverseCryptoJournal(ctx, tx, original)
	if err != nil {
		return "", err
	}

	j, err := s.post(ctx, tx, "correction", &original, entries)
	if err != nil {
		return "", err
	}
	_, err = tx.Exec(ctx, `INSERT INTO sandbox_chain_reversals VALUES ($1,$2,'TRON',$3,$4,$5,$6,$7,$8)`, s.Environment, s.Brand, key.TXID, key.Index, actor, j.id, s.now(), key.cycle())
	if err != nil {
		return "", err
	}
	_, err = tx.Exec(ctx, `INSERT INTO financial_outbox (environment,brand_id,journal_id,event_type,payload)
 VALUES ($1,$2,$3,'deposit.reversed',jsonb_build_object('reference',$4::text))`, s.Environment, s.Brand, j.id, j.reference)
	if err != nil {
		return "", err
	}
	return j.reference, tx.Commit(ctx)
}

func (s VoucherStore) inverseCryptoJournal(ctx context.Context, tx pgx.Tx, journalID string) ([]posting, error) {
	rows, err := tx.Query(ctx, `SELECT account_id::text,currency,CASE side WHEN 'credit' THEN 'debit' ELSE 'credit' END,amount
 FROM ledger_entries WHERE (environment,brand_id,journal_id)=($1,$2,$3) ORDER BY line`, s.Environment, s.Brand, journalID)
	if err != nil {
		return nil, err
	}
	return pgx.CollectRows(rows, func(row pgx.CollectableRow) (posting, error) {
		var p posting
		err := row.Scan(&p.account, &p.currency, &p.side, &p.amount)
		return p, err
	})
}
