package finance

import (
	"context"
	"encoding/json"
	"strconv"

	"github.com/jackc/pgx/v5"
)

func (s *ProductionVoucherStore) CreateIRROrder(ctx context.Context, token, key, rial string) (json.RawMessage, error) {
	if s == nil || s.Environment != "production" || s.Brand != "fwd" || s.DB == nil {
		return nil, ErrPolicy
	}
	n, err := strconv.ParseInt(rial, 10, 64)
	if err != nil || n <= 0 || strconv.FormatInt(n, 10) != rial || !keyPattern.MatchString(key) {
		return nil, ErrInvalid
	}
	var raw []byte
	err = s.DB.QueryRow(ctx, `SELECT public.create_production_irr_order($1::text,$2::text,$3::bigint)`,
		pgx.QueryExecModeExec, token, key, n).Scan(&raw)
	return json.RawMessage(raw), productionTransferError(err)
}

func (s *ProductionVoucherStore) SubmitIRRReceipt(ctx context.Context, token, order, reference, media string, body []byte) error {
	if s == nil || s.Environment != "production" || s.Brand != "fwd" || s.DB == nil {
		return ErrPolicy
	}
	if !uuidPattern.MatchString(order) || len(body) > 524288 || len(body) < 8 {
		return ErrInvalid
	}
	_, err := s.DB.Exec(ctx, `SELECT public.submit_production_irr_receipt($1::text,$2::uuid,$3::text,$4::text,$5::bytea)`,
		pgx.QueryExecModeExec, token, order, reference, media, body)
	return productionTransferError(err)
}
