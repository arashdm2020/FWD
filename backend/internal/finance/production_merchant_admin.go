package finance

import (
	"context"
	"encoding/json"

	"github.com/jackc/pgx/v5"
)

func (s *ProductionVoucherStore) ProposeMerchant(ctx context.Context, token, id, manager, name, reason string) (string, error) {
	if s == nil || s.Environment != "production" || s.Brand != "fwd" || s.DB == nil || !uuidPattern.MatchString(id) || !uuidPattern.MatchString(manager) {
		return "", ErrInvalid
	}
	var result string
	err := s.DB.QueryRow(ctx, `SELECT public.propose_production_merchant($1::text,$2::uuid,$3::uuid,$4::text,$5::text)::text`, pgx.QueryExecModeExec, token, id, manager, name, reason).Scan(&result)
	return result, adminError(err)
}
func (s *ProductionVoucherStore) DecideMerchant(ctx context.Context, token, id string, approve bool) (bool, error) {
	if s == nil || s.Environment != "production" || s.Brand != "fwd" || s.DB == nil || !uuidPattern.MatchString(id) {
		return false, ErrInvalid
	}
	var result bool
	err := s.DB.QueryRow(ctx, `SELECT public.decide_production_merchant($1::text,$2::uuid,$3::boolean)`, pgx.QueryExecModeExec, token, id, approve).Scan(&result)
	return result, adminError(err)
}
func (s *ProductionVoucherStore) MerchantApplications(ctx context.Context, token string) (json.RawMessage, error) {
	if s == nil || s.Environment != "production" || s.Brand != "fwd" || s.DB == nil {
		return nil, ErrPolicy
	}
	var raw []byte
	err := s.DB.QueryRow(ctx, `SELECT public.read_production_merchant_applications($1::text)`, pgx.QueryExecModeExec, token).Scan(&raw)
	return json.RawMessage(raw), adminError(err)
}
