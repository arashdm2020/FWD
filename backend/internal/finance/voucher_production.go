package finance

import (
	"context"

	"github.com/jackc/pgx/v5"
)

// ProductionVoucherStore isolates production voucher execution
// from sandbox, merchant and treasury transaction entry points.
type ProductionVoucherStore struct {
	Store
	Keyring *VoucherKeyring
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

// Production execution remains disabled until the restricted
// database execution contract has been installed and verified.
func (s *ProductionVoucherStore) begin(
	ctx context.Context,
) (pgx.Tx, error) {
	return nil, ErrPolicy
}
