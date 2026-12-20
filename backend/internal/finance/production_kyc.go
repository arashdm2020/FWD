package finance

import (
	"context"
	"encoding/hex"
	"encoding/json"
	"strings"

	"github.com/jackc/pgx/v5"
)

func (s *ProductionVoucherStore) KYCSubmit(ctx context.Context, token, id, country, document, evidence string) (string, error) {
	if s == nil || s.Environment != "production" || s.Brand != "fwd" || s.DB == nil || !uuidPattern.MatchString(id) {
		return "", ErrInvalid
	}
	var result string
	err := s.DB.QueryRow(ctx, `SELECT public.submit_production_kyc($1::text,$2::uuid,$3::text,$4::text,$5::text)::text`,
		pgx.QueryExecModeExec, token, id, country, document, evidence).Scan(&result)
	return result, adminError(err)
}
func (s *ProductionVoucherStore) KYCRead(ctx context.Context, token string, staff bool) (json.RawMessage, error) {
	if s == nil || s.Environment != "production" || s.Brand != "fwd" || s.DB == nil {
		return nil, ErrPolicy
	}
	var raw []byte
	err := s.DB.QueryRow(ctx, `SELECT public.read_production_kyc($1::text,$2::boolean)`, pgx.QueryExecModeExec, token, staff).Scan(&raw)
	return json.RawMessage(raw), adminError(err)
}
func (s *ProductionVoucherStore) KYCDecide(ctx context.Context, token, id string, approve bool, reason, identity string) (bool, error) {
	if s == nil || s.Environment != "production" || s.Brand != "fwd" || s.DB == nil || !uuidPattern.MatchString(id) {
		return false, ErrInvalid
	}
	var result bool
	var digest any
	if approve {
		if len(identity) != 64 {
			return false, ErrInvalid
		}
		if _, err := hex.DecodeString(identity); err != nil || strings.ToLower(identity) != identity {
			return false, ErrInvalid
		}
		digest = identity
	} else if identity != "" {
		return false, ErrInvalid
	}
	err := s.DB.QueryRow(ctx, `SELECT public.decide_production_kyc($1::text,$2::uuid,$3::boolean,$4::text,$5::text)`,
		pgx.QueryExecModeExec, token, id, approve, reason, digest).Scan(&result)
	return result, adminError(err)
}
func (s *ProductionVoucherStore) KYCRevoke(ctx context.Context, token, id, user, reason string) error {
	if s == nil || s.Environment != "production" || s.Brand != "fwd" || s.DB == nil || !uuidPattern.MatchString(id) || !uuidPattern.MatchString(user) {
		return ErrInvalid
	}
	_, err := s.DB.Exec(ctx, `SELECT public.revoke_production_kyc($1::text,$2::uuid,$3::uuid,$4::text)`, pgx.QueryExecModeExec, token, id, user, reason)
	return adminError(err)
}
