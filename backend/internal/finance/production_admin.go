package finance

import (
	"context"
	"encoding/json"
	"errors"

	"github.com/jackc/pgx/v5"
	"github.com/jackc/pgx/v5/pgconn"
)

func (s *ProductionVoucherStore) AdminHealth(ctx context.Context, token string) (json.RawMessage, error) {
	if s == nil || s.Environment != "production" || s.Brand != "fwd" || s.DB == nil {
		return nil, ErrPolicy
	}
	var raw []byte
	err := s.DB.QueryRow(ctx, "SELECT public.read_production_admin_health($1::text)", pgx.QueryExecModeExec, token).Scan(&raw)
	return json.RawMessage(raw), adminError(err)
}

func (s *ProductionVoucherStore) AdminRestriction(ctx context.Context, token, id, target string, block bool, reason, evidence string) (string, error) {
	if s == nil || s.Environment != "production" || s.Brand != "fwd" || s.DB == nil ||
		!uuidPattern.MatchString(id) || !uuidPattern.MatchString(target) {
		return "", ErrInvalid
	}
	var result string
	err := s.DB.QueryRow(ctx, "SELECT public.propose_production_wallet_restriction($1::text,$2::uuid,$3::uuid,$4::boolean,$5::text,$6::text)::text",
		pgx.QueryExecModeExec, token, id, target, block, reason, evidence).Scan(&result)
	return result, adminError(err)
}

func (s *ProductionVoucherStore) AdminDecision(ctx context.Context, token, id string, approve bool) (bool, error) {
	if s == nil || s.Environment != "production" || s.Brand != "fwd" || s.DB == nil || !uuidPattern.MatchString(id) {
		return false, ErrInvalid
	}
	var result bool
	err := s.DB.QueryRow(ctx, "SELECT public.decide_production_wallet_restriction($1::text,$2::uuid,$3::boolean)",
		pgx.QueryExecModeExec, token, id, approve).Scan(&result)
	return result, adminError(err)
}

func adminError(err error) error {
	var pgErr *pgconn.PgError
	if errors.As(err, &pgErr) && pgErr.Message == "identity_duplicate" {
		return ErrConflict
	}
	if errors.As(err, &pgErr) && pgErr.Message == "admin_forbidden" {
		return ErrRestricted
	}
	return productionTransferError(err)
}

func (s *ProductionVoucherStore) AdminActions(ctx context.Context, token string) (json.RawMessage, error) {
	if s == nil || s.Environment != "production" || s.Brand != "fwd" || s.DB == nil {
		return nil, ErrPolicy
	}
	var raw []byte
	err := s.DB.QueryRow(ctx, "SELECT public.read_production_admin_actions($1::text)", pgx.QueryExecModeExec, token).Scan(&raw)
	return json.RawMessage(raw), adminError(err)
}
