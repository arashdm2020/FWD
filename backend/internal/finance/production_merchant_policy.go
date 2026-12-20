package finance

import (
	"context"
	"encoding/json"

	"github.com/jackc/pgx/v5"
)

func (s *ProductionVoucherStore) ProposeMerchantPolicy(ctx context.Context, token, id string, orders, small int, reason string) (string, error) {
	if s == nil || s.Environment != "production" || s.Brand != "fwd" || s.DB == nil || !uuidPattern.MatchString(id) || orders < 1 || orders > 100000 || small < 1 || small > orders {
		return "", ErrInvalid
	}
	var result string
	err := s.DB.QueryRow(ctx, `SELECT public.propose_production_merchant_policy($1::text,$2::uuid,$3::integer,$4::integer,$5::text)::text`, pgx.QueryExecModeExec, token, id, orders, small, reason).Scan(&result)
	return result, adminError(err)
}
func (s *ProductionVoucherStore) DecideMerchantPolicy(ctx context.Context, token, id string, approved bool) (*int, error) {
	if s == nil || s.Environment != "production" || s.Brand != "fwd" || s.DB == nil || !uuidPattern.MatchString(id) {
		return nil, ErrInvalid
	}
	var version *int
	err := s.DB.QueryRow(ctx, `SELECT public.decide_production_merchant_policy($1::text,$2::uuid,$3::boolean)`, pgx.QueryExecModeExec, token, id, approved).Scan(&version)
	return version, adminError(err)
}
func (s *ProductionVoucherStore) MerchantPolicy(ctx context.Context, token string) (json.RawMessage, error) {
	if s == nil || s.Environment != "production" || s.Brand != "fwd" || s.DB == nil {
		return nil, ErrPolicy
	}
	var raw []byte
	err := s.DB.QueryRow(ctx, `SELECT public.read_production_merchant_policy($1::text)`, pgx.QueryExecModeExec, token).Scan(&raw)
	return json.RawMessage(raw), adminError(err)
}
