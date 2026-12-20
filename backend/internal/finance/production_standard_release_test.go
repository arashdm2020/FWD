package finance

import (
	"context"
	"testing"

	"github.com/jackc/pgx/v5/pgxpool"
)

// The VIP request must be rejected before any database or key access.
func TestProductionRejectsVIPIssuance(t *testing.T) {
	s := &ProductionVoucherStore{Keyring: &VoucherKeyring{}}
	s.DB = &pgxpool.Pool{}
	s.Environment = "production"
	s.Brand = "fwd"
	_, err := s.Issue(context.Background(), "", "standard-test", VoucherCommand{
		Action: "issue", Currency: "USD", Amount: "10", Kind: "vip",
	})
	if err != ErrInvalid {
		t.Fatalf("VIP issuance: got %v, want ErrInvalid", err)
	}
}
