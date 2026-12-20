package finance

import (
	"context"
	"encoding/json"
	"errors"

	"github.com/jackc/pgx/v5"
	"github.com/jackc/pgx/v5/pgconn"
)

// Dispose redeems, cancels or refunds a registered voucher into the authenticated owner's
// wallet. The SQL boundary resolves ownership and calculates the fee.
func (s *ProductionVoucherStore) Dispose(ctx context.Context, token, key string, input VoucherCommand) (VoucherResult, error) {
	var result VoucherResult
	if s == nil || s.Environment != "production" || s.Brand != "fwd" || s.DB == nil ||
		!keyPattern.MatchString(key) || !uuidPattern.MatchString(input.VoucherID) ||
		(input.Action != "redeem" && input.Action != "cancel" && input.Action != "refund" && input.Action != "freeze") || input.RelatedID != "" ||
		input.Code != "" || input.Amount != "" || input.Currency != "" || input.Kind != "" ||
		input.Days != 0 || len(input.Weights) != 0 {
		return result, ErrInvalid
	}
	expected := "redeemed"
	if input.Action == "cancel" {
		expected = "cancelled"
	} else if input.Action == "refund" {
		expected = "refunded"
	} else if input.Action == "freeze" {
		expected = "frozen"
	}
	for range 4 {
		var raw []byte
		err := s.DB.QueryRow(ctx, `SELECT public.dispose_wallet_voucher($1::text,$2::text,$3::text,$4::uuid,$5::text)`,
			pgx.QueryExecModeExec, token, key, input.Action, input.VoucherID, reference()).Scan(&raw)
		if err == nil {
			if err := json.Unmarshal(raw, &result); err != nil {
				return VoucherResult{}, err
			}
			if !uuidPattern.MatchString(result.VoucherID) || !referencePattern.MatchString(result.Reference) ||
				(result.Status != expected && !(input.Action == "refund" && result.Status == "pending_review")) {
				return VoucherResult{}, errors.New("invalid voucher disposition receipt")
			}
			return result, nil
		}
		var dbErr *pgconn.PgError
		if errors.As(err, &dbErr) {
			if dbErr.Code == "23505" {
				continue
			}
			switch dbErr.Message {
			case "voucher_disposed":
				return result, ErrConsumed
			case "voucher_window_closed":
				return result, ErrWindow
			case "voucher_restricted":
				return result, ErrRestricted
			}
		}
		return result, productionTransferError(err)
	}
	return result, errors.New("voucher reference allocation failed")
}
