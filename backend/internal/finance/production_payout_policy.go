package finance

import (
	"context"
	"encoding/json"
	"errors"

	"github.com/jackc/pgx/v5"
	"github.com/jackc/pgx/v5/pgconn"
)

func (s *ProductionVoucherStore) ChangePayoutPolicy(ctx context.Context, token string, version int, stopped bool, reason string) (json.RawMessage, error) {
	if s == nil || s.Environment != "production" || s.Brand != "fwd" || s.DB == nil || version < 0 || version > 2147483646 {
		return nil, ErrInvalid
	}
	var raw []byte
	err := s.DB.QueryRow(ctx, `SELECT public.change_production_payout_policy($1::text,$2::integer,$3::boolean,$4::text)`,
		pgx.QueryExecModeExec, token, version, stopped, reason).Scan(&raw)
	var dbErr *pgconn.PgError
	if errors.As(err, &dbErr) && dbErr.Message == "treasury_restricted" {
		return nil, ErrRestricted
	}
	return json.RawMessage(raw), productionTransferError(err)
}
