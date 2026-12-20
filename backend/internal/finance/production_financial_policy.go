package finance

import (
	"context"
	"encoding/json"
	"strconv"
	"time"

	"github.com/jackc/pgx/v5"
)

type FinancialPolicyProposal struct {
	ID               string     `json:"id"`
	FinancialVersion int        `json:"financialVersion"`
	VoucherVersion   int        `json:"voucherVersion"`
	Issuance         string     `json:"issuanceUnits"`
	Withdrawal       string     `json:"withdrawalUnits"`
	Verified         string     `json:"verifiedWithdrawalUnits"`
	FXNumerator      string     `json:"fxNumerator,omitempty"`
	FXDenominator    string     `json:"fxDenominator,omitempty"`
	FXUntil          *time.Time `json:"fxUntil,omitempty"`
	Reason           string     `json:"reason"`
}

func policyUnits(s string) (int64, bool) {
	if len(s) == 0 || len(s) > 19 {
		return 0, false
	}
	n, e := strconv.ParseInt(s, 10, 64)
	return n, e == nil && n >= 0 && strconv.FormatInt(n, 10) == s
}
func (s *ProductionVoucherStore) ProposeFinancialPolicy(ctx context.Context, token string, p FinancialPolicyProposal) (string, error) {
	if s == nil || s.Environment != "production" || s.Brand != "fwd" || s.DB == nil || !uuidPattern.MatchString(p.ID) || p.FinancialVersion < 1 || p.VoucherVersion < 0 {
		return "", ErrInvalid
	}
	issue, a := policyUnits(p.Issuance)
	withdraw, b := policyUnits(p.Withdrawal)
	verified, c := policyUnits(p.Verified)
	if !a || !b || !c {
		return "", ErrInvalid
	}
	var num, den any
	if p.FXNumerator != "" || p.FXDenominator != "" || p.FXUntil != nil {
		n, ok := policyUnits(p.FXNumerator)
		d, ok2 := policyUnits(p.FXDenominator)
		if !ok || !ok2 || n == 0 || d == 0 || p.FXUntil == nil {
			return "", ErrInvalid
		}
		num, den = n, d
	}
	var id string
	err := s.DB.QueryRow(ctx, `SELECT public.propose_production_financial_policy($1::text,$2::uuid,$3::integer,$4::integer,
 $5::bigint,$6::bigint,$7::bigint,$8::bigint,$9::bigint,$10::timestamptz,$11::text)::text`,
		pgx.QueryExecModeExec, token, p.ID, p.FinancialVersion, p.VoucherVersion, issue, withdraw, verified, num, den, p.FXUntil, p.Reason).Scan(&id)
	return id, adminError(err)
}
func (s *ProductionVoucherStore) DecideFinancialPolicy(ctx context.Context, token, id string, approved bool) (json.RawMessage, error) {
	if s == nil || s.Environment != "production" || s.Brand != "fwd" || s.DB == nil || !uuidPattern.MatchString(id) {
		return nil, ErrInvalid
	}
	var raw []byte
	err := s.DB.QueryRow(ctx, `SELECT public.decide_production_financial_policy($1::text,$2::uuid,$3::boolean)`, pgx.QueryExecModeExec, token, id, approved).Scan(&raw)
	return json.RawMessage(raw), adminError(err)
}
func (s *ProductionVoucherStore) FinancialPolicy(ctx context.Context, token string) (json.RawMessage, error) {
	if s == nil || s.Environment != "production" || s.Brand != "fwd" || s.DB == nil {
		return nil, ErrInvalid
	}
	var raw []byte
	err := s.DB.QueryRow(ctx, `SELECT public.read_production_financial_policy($1::text)`, pgx.QueryExecModeExec, token).Scan(&raw)
	return json.RawMessage(raw), adminError(err)
}
