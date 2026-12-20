package finance

import (
	"context"
	"encoding/json"

	"github.com/jackc/pgx/v5"
)

func (s *ProductionVoucherStore) ProposeVIP(ctx context.Context, token, id, target, action string, months *int, grant *string, reason string) (string, error) {
	if s == nil || s.Environment != "production" || s.Brand != "fwd" || s.DB == nil || !uuidPattern.MatchString(id) || !uuidPattern.MatchString(target) ||
		(grant != nil && !uuidPattern.MatchString(*grant)) {
		return "", ErrInvalid
	}
	var result string
	err := s.DB.QueryRow(ctx, `SELECT public.propose_production_vip($1::text,$2::uuid,$3::uuid,$4::text,$5::integer,$6::uuid,$7::text)::text`,
		pgx.QueryExecModeExec, token, id, target, action, months, grant, reason).Scan(&result)
	return result, adminError(err)
}
func (s *ProductionVoucherStore) DecideVIP(ctx context.Context, token, id string, approve bool) (bool, error) {
	if s == nil || s.Environment != "production" || s.Brand != "fwd" || s.DB == nil || !uuidPattern.MatchString(id) {
		return false, ErrInvalid
	}
	var result bool
	err := s.DB.QueryRow(ctx, `SELECT public.decide_production_vip($1::text,$2::uuid,$3::boolean)`, pgx.QueryExecModeExec, token, id, approve).Scan(&result)
	return result, adminError(err)
}
func (s *ProductionVoucherStore) VIPActions(ctx context.Context, token string) (json.RawMessage, error) {
	if s == nil || s.Environment != "production" || s.Brand != "fwd" || s.DB == nil {
		return nil, ErrPolicy
	}
	var raw []byte
	err := s.DB.QueryRow(ctx, `SELECT public.read_production_vip_actions($1::text)`, pgx.QueryExecModeExec, token).Scan(&raw)
	return json.RawMessage(raw), adminError(err)
}
