package finance

import (
	"context"
	"encoding/json"

	"github.com/jackc/pgx/v5"
)

func (s *ProductionVoucherStore) readRecords(ctx context.Context, token, view, ref string, dest any) error {
	if s == nil || s.Environment != "production" || s.Brand != "fwd" || s.DB == nil {
		return ErrPolicy
	}
	if ref != "" && !referencePattern.MatchString(ref) {
		return ErrMissing
	}
	var raw []byte
	err := s.DB.QueryRow(ctx, `SELECT public.read_wallet_voucher_records($1::text,$2::text,$3::text)`,
		pgx.QueryExecModeExec, token, view, ref).Scan(&raw)
	if err != nil {
		return productionTransferError(err)
	}
	return json.Unmarshal(raw, dest)
}

func (s *ProductionVoucherStore) Inbox(ctx context.Context, token string) ([]VoucherInboxItem, error) {
	result := []VoucherInboxItem{}
	err := s.readRecords(ctx, token, "inbox", "", &result)
	return result, err
}

func (s *ProductionVoucherStore) Notices(ctx context.Context, token string) ([]VoucherNotice, error) {
	result := []VoucherNotice{}
	err := s.readRecords(ctx, token, "notices", "", &result)
	return result, err
}

func (s *ProductionVoucherStore) History(ctx context.Context, token, ref string) ([]VoucherHistory, error) {
	result := []VoucherHistory{}
	err := s.readRecords(ctx, token, "history", ref, &result)
	if err == nil && ref != "" && len(result) == 0 {
		err = ErrMissing
	}
	return result, err
}
