package finance

import (
	"context"
	"encoding/json"
	"errors"

	"github.com/jackc/pgx/v5"
	"github.com/jackc/pgx/v5/pgconn"
)

func (s *ProductionVoucherStore) TreasuryOverview(ctx context.Context, token string) (json.RawMessage, error) {
	if s == nil || s.Environment != "production" || s.Brand != "fwd" || s.DB == nil {
		return nil, ErrInvalid
	}
	var raw []byte
	err := s.DB.QueryRow(ctx, `SELECT public.read_production_treasury_overview($1::text)`, pgx.QueryExecModeExec, token).Scan(&raw)
	var dbErr *pgconn.PgError
	if errors.As(err, &dbErr) && dbErr.Message == "treasury_restricted" {
		return nil, ErrRestricted
	}
	return json.RawMessage(raw), productionTransferError(err)
}

func (s *ProductionVoucherStore) TreasuryIntakeRisk(ctx context.Context, token string) (json.RawMessage, error) {
	if s == nil || s.Environment != "production" || s.Brand != "fwd" || s.DB == nil {
		return nil, ErrInvalid
	}
	var raw []byte
	err := s.DB.QueryRow(ctx, `SELECT public.read_production_intake_risk($1::text)`, pgx.QueryExecModeExec, token).Scan(&raw)
	var dbErr *pgconn.PgError
	if errors.As(err, &dbErr) && dbErr.Message == "treasury_restricted" {
		return nil, ErrRestricted
	}
	return json.RawMessage(raw), productionTransferError(err)
}
