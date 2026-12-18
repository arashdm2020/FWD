package finance

import (
	"context"
	"errors"
	"strings"

	"github.com/jackc/pgx/v5"
)

// FundCryptoRecovery reserves only the specific outstanding amount the buyer confirms.
func (s VoucherStore) FundCryptoRecovery(ctx context.Context, actor string, key SandboxCryptoEventKey, amount string) error {
	key.TXID = strings.ToLower(key.TXID)
	usd, err := parseAmount(amount)
	if err != nil || !validSandboxTXID(key.TXID) || key.Index < 0 || key.Cycle < 0 {
		return ErrInvalid
	}
	tx, err := s.begin(ctx)
	if err != nil {
		return err
	}
	defer tx.Rollback(ctx)
	var due int64
	var recorded *int64
	var invalidated bool
	err = tx.QueryRow(ctx, `SELECT o.usd-x.held_usd,f.amount,(y.txid IS NOT NULL OR v.txid IS NOT NULL)
 FROM sandbox_chain_orphans x JOIN sandbox_crypto_reviews r USING(environment,brand_id,network,txid,event_index)
 LEFT JOIN sandbox_chain_recovery_funds f USING(environment,brand_id,network,txid,event_index,cycle)
 LEFT JOIN sandbox_chain_reinclusions y USING(environment,brand_id,network,txid,event_index,cycle)
 LEFT JOIN sandbox_chain_reversals v USING(environment,brand_id,network,txid,event_index,cycle)
 JOIN sandbox_crypto_orders o ON (o.environment,o.brand_id,o.id)=(r.environment,r.brand_id,r.order_id)
 WHERE (x.environment,x.brand_id,x.network,x.txid,x.event_index,o.buyer_id,x.cycle)=($1,$2,'TRON',$3,$4,$5,$6)`,
		s.Environment, s.Brand, key.TXID, key.Index, actor, key.cycle()).Scan(&due, &recorded, &invalidated)
	if errors.Is(err, pgx.ErrNoRows) {
		return ErrMissing
	}
	if err != nil {
		return err
	}
	if recorded != nil {
		if *recorded != usd {
			return ErrConflict
		}
		return nil
	}
	if invalidated || due != usd {
		return ErrConflict
	}
	hold, err := s.reserveInTx(ctx, tx, actor, "USD", usd, nil)
	if err != nil {
		return err
	}
	_, err = tx.Exec(ctx, `INSERT INTO sandbox_chain_recovery_funds VALUES ($1,$2,'TRON',$3,$4,$5,$6,$7,$8,$9)`,
		s.Environment, s.Brand, key.TXID, key.Index, actor, hold, usd, s.now(), key.cycle())
	if err != nil {
		return err
	}
	return tx.Commit(ctx)
}
