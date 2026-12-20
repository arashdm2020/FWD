package finance

import (
	"context"
	"encoding/json"
	"errors"
	"regexp"

	"github.com/jackc/pgx/v5"
	"github.com/jackc/pgx/v5/pgconn"
)

var irrIBANPattern = regexp.MustCompile(`^IR[0-9]{24}$`)
var bankEvidencePattern = regexp.MustCompile(`^[A-Za-z0-9._:-]{1,100}$`)
var bankReferencePattern = regexp.MustCompile(`^[A-Z0-9._:-]{1,100}$`)

func (s *ProductionVoucherStore) PreviewIRRWithdrawal(ctx context.Context, token, key, amount, iban string) (json.RawMessage, error) {
	if s == nil || s.Environment != "production" || s.Brand != "fwd" || s.DB == nil {
		return nil, ErrPolicy
	}
	gross, err := parseAmount(amount)
	if err != nil || !keyPattern.MatchString(key) || !irrIBANPattern.MatchString(iban) {
		return nil, ErrInvalid
	}
	var raw []byte
	err = s.DB.QueryRow(ctx, `SELECT public.preview_production_irr_withdrawal($1::text,$2::text,$3::bigint,$4::text)`,
		pgx.QueryExecModeExec, token, key, gross, iban).Scan(&raw)
	return json.RawMessage(raw), treasuryReviewError(err)
}

func (s *ProductionVoucherStore) ProgressIRRWithdrawal(ctx context.Context, token, id string, confirm bool) (json.RawMessage, error) {
	if s == nil || s.Environment != "production" || s.Brand != "fwd" || s.DB == nil {
		return nil, ErrPolicy
	}
	if !uuidPattern.MatchString(id) {
		return nil, ErrInvalid
	}
	var raw []byte
	err := s.DB.QueryRow(ctx, `SELECT public.progress_production_irr_withdrawal($1::text,$2::uuid,$3::boolean)`,
		pgx.QueryExecModeExec, token, id, confirm).Scan(&raw)
	return json.RawMessage(raw), treasuryReviewError(err)
}

func (s *ProductionTreasuryReview) IRRWithdrawalReview(ctx context.Context, token, action, id string, approved *bool, bankRef, evidence string) (json.RawMessage, error) {
	if s == nil || s.db == nil {
		return nil, ErrPolicy
	}
	if action != "queue" && !uuidPattern.MatchString(id) {
		return nil, ErrInvalid
	}
	var raw []byte
	var err error
	switch action {
	case "queue":
		err = s.db.QueryRow(ctx, `SELECT public.read_production_irr_withdrawal_queue($1::text)`, pgx.QueryExecModeExec, token).Scan(&raw)
	case "review":
		if approved == nil || !bankEvidencePattern.MatchString(evidence) {
			return nil, ErrInvalid
		}
		err = s.db.QueryRow(ctx, `SELECT public.review_production_irr_withdrawal($1::text,$2::uuid,$3::boolean,$4::text)`, pgx.QueryExecModeExec, token, id, *approved, evidence).Scan(&raw)
	case "begin":
		err = s.db.QueryRow(ctx, `SELECT public.begin_production_irr_withdrawal($1::text,$2::uuid)`, pgx.QueryExecModeExec, token, id).Scan(&raw)
	case "decide":
		if approved == nil || !bankEvidencePattern.MatchString(evidence) || (bankRef != "" && !bankReferencePattern.MatchString(bankRef)) || (*approved && bankRef == "") {
			return nil, ErrInvalid
		}
		var ref any
		if bankRef != "" {
			ref = bankRef
		}
		for range 4 {
			err = s.db.QueryRow(ctx, `SELECT public.decide_production_irr_withdrawal($1::text,$2::uuid,$3::boolean,$4::text,$5::text,$6::text)`,
				pgx.QueryExecModeExec, token, id, *approved, ref, evidence, reference()).Scan(&raw)
			var e *pgconn.PgError
			if !errors.As(err, &e) || e.Message != "reference_collision" {
				break
			}
		}
	default:
		return nil, ErrInvalid
	}
	return json.RawMessage(raw), treasuryReviewError(err)
}

func (s *ProductionVoucherStore) ReadIRRWithdrawals(ctx context.Context, token string) (json.RawMessage, error) {
	if s == nil || s.Environment != "production" || s.Brand != "fwd" || s.DB == nil {
		return nil, ErrPolicy
	}
	var raw []byte
	err := s.DB.QueryRow(ctx, `SELECT public.read_production_customer_irr_withdrawals($1::text)`, pgx.QueryExecModeExec, token).Scan(&raw)
	return json.RawMessage(raw), treasuryReviewError(err)
}
