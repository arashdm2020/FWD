package finance

import (
	"context"
	"errors"
	"strings"

	"github.com/jackc/pgx/v5"
)

func (s VoucherStore) ObserveCryptoReinclusion(ctx context.Context, actor string, key SandboxCryptoEventKey, block string) error {
	key.TXID = strings.ToLower(key.TXID)
	if !validSandboxTXID(key.TXID) || key.Index < 0 || key.Cycle < 0 || !strings.HasPrefix(block, "SIM-") || !keyPattern.MatchString(block) {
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
	var old *string
	err = tx.QueryRow(ctx, `SELECT y.block_reference FROM sandbox_chain_orphans x LEFT JOIN sandbox_chain_reinclusions y
 USING(environment,brand_id,network,txid,event_index,cycle)
 WHERE (x.environment,x.brand_id,x.network,x.txid,x.event_index,cycle)=($1,$2,'TRON',$3,$4,$5)`, s.Environment, s.Brand, key.TXID, key.Index, key.cycle()).Scan(&old)
	if errors.Is(err, pgx.ErrNoRows) {
		return ErrMissing
	}
	if err != nil {
		return err
	}
	if old != nil {
		if *old != block {
			return ErrConflict
		}
		return nil
	}
	_, err = tx.Exec(ctx, `INSERT INTO sandbox_chain_reinclusions VALUES ($1,$2,'TRON',$3,$4,$5,$6,$7,$8)`, s.Environment, s.Brand, key.TXID, key.Index, actor, block, s.now(), key.cycle())
	if err != nil {
		return err
	}
	return tx.Commit(ctx)
}

func (s VoucherStore) ReviewCryptoReinclusion(ctx context.Context, actor string, key SandboxCryptoEventKey) (*string, error) {
	key.TXID = strings.ToLower(key.TXID)
	if !validSandboxTXID(key.TXID) || key.Index < 0 || key.Cycle < 0 {
		return nil, ErrInvalid
	}
	tx, err := s.begin(ctx)
	if err != nil {
		return nil, err
	}
	defer tx.Rollback(ctx)
	if err = s.treasuryRole(ctx, tx, actor, "reviewer"); err != nil {
		return nil, err
	}
	var observer string
	var hold, recovery, buyer, reversal, reference *string
	var reviewed bool
	err = tx.QueryRow(ctx, `SELECT y.observer_id::text,x.hold_id::text,o.buyer_id::text,v.journal_id::text,z.txid IS NOT NULL,j.reference,f.hold_id::text
 FROM sandbox_chain_reinclusions y JOIN sandbox_chain_orphans x USING(environment,brand_id,network,txid,event_index,cycle)
 LEFT JOIN sandbox_chain_reversals v USING(environment,brand_id,network,txid,event_index,cycle)
 LEFT JOIN sandbox_chain_reinstatements z USING(environment,brand_id,network,txid,event_index,cycle)
 LEFT JOIN sandbox_chain_recovery_funds f USING(environment,brand_id,network,txid,event_index,cycle)
 LEFT JOIN sandbox_crypto_reviews r USING(environment,brand_id,network,txid,event_index)
 LEFT JOIN sandbox_crypto_orders o ON (o.environment,o.brand_id,o.id)=(r.environment,r.brand_id,r.order_id)
 LEFT JOIN journals j ON (j.environment,j.brand_id,j.id)=(z.environment,z.brand_id,z.journal_id)
 WHERE (y.environment,y.brand_id,y.network,y.txid,y.event_index,cycle)=($1,$2,'TRON',$3,$4,$5)`, s.Environment, s.Brand, key.TXID, key.Index, key.cycle()).
		Scan(&observer, &hold, &buyer, &reversal, &reviewed, &reference, &recovery)
	if errors.Is(err, pgx.ErrNoRows) {
		return nil, ErrMissing
	}
	if err != nil {
		return nil, err
	}
	if actor == observer || (buyer != nil && actor == *buyer) {
		return nil, ErrRestricted
	}
	if reviewed {
		return reference, nil
	}
	var journalID *string
	if reversal != nil {
		entries, err := s.inverseCryptoJournal(ctx, tx, *reversal)
		if err != nil {
			return nil, err
		}
		j, err := s.post(ctx, tx, "correction", reversal, entries)
		if err != nil {
			return nil, err
		}
		journalID, reference = &j.id, &j.reference
		_, err = tx.Exec(ctx, `INSERT INTO financial_outbox (environment,brand_id,journal_id,event_type,payload)
 VALUES ($1,$2,$3,'deposit.reinstated',jsonb_build_object('reference',$4::text))`, s.Environment, s.Brand, j.id, j.reference)
		if err != nil {
			return nil, err
		}
	} else if buyer != nil {
		for _, reserved := range []*string{hold, recovery} {
			if reserved != nil {
				if _, err = s.resolveHoldInTx(ctx, tx, *buyer, *reserved, ""); err != nil {
					return nil, err
				}
			}
		}
	}
	_, err = tx.Exec(ctx, `INSERT INTO sandbox_chain_reinstatements VALUES ($1,$2,'TRON',$3,$4,$5,$6,$7,$8)`, s.Environment, s.Brand, key.TXID, key.Index, actor, journalID, s.now(), key.cycle())
	if err != nil {
		return nil, err
	}
	return reference, tx.Commit(ctx)
}
