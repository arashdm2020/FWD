package finance

import (
	"context"
	"encoding/json"
	"errors"
	"testing"

	"github.com/jackc/pgx/v5/pgconn"
)

func TestProductionTransferContract(t *testing.T) {
	cases := []struct {
		code    string
		message string
		want    error
	}{
		{"28000", "unauthenticated", ErrUnauthenticated},
		{"22023", "invalid_transfer", ErrInvalid},
		{"P0001", "not_found", ErrMissing},
		{"P0001", "insufficient_funds", ErrFunds},
		{"P0001", "preview_consumed", ErrConsumed},
		{"P0001", "idempotency_conflict", ErrConflict},
		{"P0001", "policy_unavailable", ErrPolicy},
		{"P0001", "stale_preview", ErrStale},
		{"23514", "Transfer fee policy violation", ErrStale},
	}

	for _, c := range cases {
		err := productionTransferError(&pgconn.PgError{
			Code:    c.code,
			Message: c.message,
		})

		if !errors.Is(err, c.want) {
			t.Fatalf("%s: got %v", c.message, err)
		}
	}

	var receipt Receipt

	raw := []byte(`{
        "reference":"TR-01234567-89A-BC-DEFGH",
        "currency":"USD",
        "tier":"standard",
        "principal":"10.000000",
        "fee":"0.100000",
        "total":"10.100000",
        "net":"10.000000",
        "policyVersion":1,
        "occurredAt":"2026-12-19T10:00:00+00:00"
    }`)

	if err := json.Unmarshal(raw, &receipt); err != nil {
		t.Fatal(err)
	}

	if !referencePattern.MatchString(receipt.Reference) ||
		receipt.Total != "10.100000" {
		t.Fatal("receipt contract mismatch")
	}
}

func TestProductionLegacyPostingDenied(t *testing.T) {
	var s Store
	s.Environment = "production"
	s.Brand = "fwd"

	ctx := context.Background()

	if _, err := s.Confirm(ctx, "", "", ""); !errors.Is(err, ErrInvalid) {
		t.Fatal("legacy confirmation must fail closed")
	}

	if _, err := s.Preview(ctx, "", "", "", ""); !errors.Is(err, ErrInvalid) {
		t.Fatal("legacy preview must fail closed")
	}
}
