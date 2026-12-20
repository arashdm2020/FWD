package finance

import (
	"context"
	"encoding/json"

	"github.com/jackc/pgx/v5"
)

// ProductionVoucherStore isolates production voucher execution
// from sandbox, merchant and treasury transaction entry points.
type ProductionVoucherStore struct {
	Store
	Keyring         *VoucherKeyring
	MerchantManager *ProductionMerchantManager
	TreasuryReview  *ProductionTreasuryReview
	VoucherReview   *ProductionVoucherReview
}

func NewProductionVoucherStore(
	store Store,
	keyring *VoucherKeyring,
) (*ProductionVoucherStore, error) {
	if store.Environment != "production" ||
		store.Brand != "fwd" ||
		store.DB == nil ||
		keyring == nil {
		return nil, ErrPolicy
	}

	if _, _, err := keyring.Active(); err != nil {
		return nil, err
	}

	if _, err := keyring.Version(1); err != nil {
		return nil, err
	}

	return &ProductionVoucherStore{
		Store:   store,
		Keyring: keyring,
	}, nil
}

// Command dispatches only implemented production operations. The sandbox
// VoucherStore transaction entry point is deliberately not used.
func (s *ProductionVoucherStore) Command(ctx context.Context, token, key string, input VoucherCommand) (VoucherResult, error) {
	switch input.Action {
	case "issue":
		return s.Issue(ctx, token, key, input)
	case "redeem", "cancel", "refund", "freeze":
		return s.Dispose(ctx, token, key, input)
	case "split":
		return s.Split(ctx, token, key, input)
	case "send", "offer", "accept", "decline", "cancel_offer":
		return s.Transfer(ctx, token, key, input)
	case "claim":
		return s.Claim(ctx, token, key, input)
	default:
		return VoucherResult{}, ErrPolicy
	}
}

func (s *ProductionVoucherStore) List(ctx context.Context, token string) ([]Voucher, error) {
	if s == nil || s.Environment != "production" || s.Brand != "fwd" || s.DB == nil {
		return nil, ErrPolicy
	}
	var raw []byte
	err := s.DB.QueryRow(ctx, `SELECT public.list_owner_vouchers($1::text)`,
		pgx.QueryExecModeExec, token).Scan(&raw)
	if err != nil {
		return nil, productionTransferError(err)
	}
	var vouchers []Voucher
	if err := json.Unmarshal(raw, &vouchers); err != nil {
		return nil, err
	}
	return vouchers, nil
}
