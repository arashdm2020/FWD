package finance

import (
	"context"
	"encoding/json"
	"errors"

	"github.com/jackc/pgx/v5"
	"github.com/jackc/pgx/v5/pgconn"
)

func (s *ProductionVoucherStore) TreasuryReconcile(ctx context.Context, token, id string) (json.RawMessage, error) {
	if s == nil || s.Environment != "production" || s.Brand != "fwd" || s.DB == nil || !uuidPattern.MatchString(id) {
		return nil, ErrInvalid
	}
	var raw []byte
	err := s.DB.QueryRow(ctx, `SELECT public.run_production_treasury_reconciliation($1::text,$2::uuid)`, pgx.QueryExecModeExec, token, id).Scan(&raw)
	var pgErr *pgconn.PgError
	if errors.As(err, &pgErr) && pgErr.Message == "treasury_restricted" {
		return nil, ErrRestricted
	}
	return json.RawMessage(raw), productionTransferError(err)
}
