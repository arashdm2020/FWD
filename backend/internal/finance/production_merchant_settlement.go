package finance

import (
	"context"
	"encoding/json"
	"errors"

	"github.com/jackc/pgx/v5"
	"github.com/jackc/pgx/v5/pgconn"
)

func (s *ProductionVoucherStore) MerchantSettlementReview(ctx context.Context, token, action, service, id string, confirmed *bool, evidence string) (json.RawMessage, error) {
	if s == nil || s.DB == nil || s.Environment != "production" || s.Brand != "fwd" {
		return nil, ErrPolicy
	}
	if action != "queue" && (!uuidPattern.MatchString(service) || !uuidPattern.MatchString(id)) {
		return nil, ErrInvalid
	}
	var raw []byte
	var err error
	switch action {
	case "queue":
		err = s.DB.QueryRow(ctx, `SELECT public.read_production_merchant_settlement_queue($1::text)`, pgx.QueryExecModeExec, token).Scan(&raw)
	case "begin":
		err = s.DB.QueryRow(ctx, `SELECT public.begin_production_merchant_settlement($1::text,$2::uuid,$3::uuid)`, pgx.QueryExecModeExec, token, service, id).Scan(&raw)
	case "decide":
		if confirmed == nil {
			return nil, ErrInvalid
		}
		for range 4 {
			err = s.DB.QueryRow(ctx, `SELECT public.decide_production_merchant_settlement($1::text,$2::uuid,$3::uuid,$4::boolean,$5::text,$6::text)`,
				pgx.QueryExecModeExec, token, service, id, *confirmed, evidence, reference()).Scan(&raw)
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
