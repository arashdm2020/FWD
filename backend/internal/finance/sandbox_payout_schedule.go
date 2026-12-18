package finance

import (
	"context"
	"errors"

	"github.com/jackc/pgx/v5"
)

func (s VoucherStore) SandboxPayouts(ctx context.Context, actor string) ([]SandboxPayout, error) {
	tx, err := s.begin(ctx)
	if err != nil {
		return nil, err
	}
	defer tx.Rollback(ctx)
	rows, err := tx.Query(ctx, payoutSelect+" WHERE (environment,brand_id,buyer_id)=($1,$2,$3) ORDER BY expires_at DESC,id LIMIT 100", s.Environment, s.Brand, actor)
	if err != nil {
		return nil, err
	}
	return pgx.CollectRows(rows, func(row pgx.CollectableRow) (SandboxPayout, error) { return readPayout(row) })
}

func (s VoucherStore) RunDuePayouts(ctx context.Context) error {
	if s.Environment != "sandbox" {
		return ErrPolicy
	}
	rows, err := s.DB.Query(ctx, `SELECT id::text FROM sandbox_payouts WHERE (environment,brand_id)=($1,$2)
 AND status IN ('preview','pending_liquidity','reserved') AND dispatch_intent IS NULL AND executor IS NULL
 AND expires_at <= $3 ORDER BY expires_at,id LIMIT 50`, s.Environment, s.Brand, s.now())
	if err != nil {
		return err
	}
	ids, err := pgx.CollectRows(rows, pgx.RowTo[string])
	if err != nil {
		return err
	}
	for _, id := range ids {
		_, err = s.progressPayout(ctx, nil, id, "expire")
		if err != nil && !errors.Is(err, ErrStale) && !errors.Is(err, ErrConsumed) {
			return err
		}
	}
	return nil
}
