package finance

import (
	"context"
	"encoding/json"
	"errors"

	"github.com/jackc/pgx/v5"
	"github.com/jackc/pgx/v5/pgconn"
)

var ErrUnauthenticated = errors.New("unauthenticated")

func productionTransferError(err error) error {
	if err == nil {
		return nil
	}

	var e *pgconn.PgError

	if !errors.As(err, &e) {
		return err
	}

	switch e.Code {
	case "28000":
		return ErrUnauthenticated
	case "22023", "22003", "22P02":
		return ErrInvalid
	}

	switch e.Message {
	case "invalid_transfer":
		return ErrInvalid
	case "not_found":
		return ErrMissing
	case "insufficient_funds":
		return ErrFunds
	case "preview_consumed":
		return ErrConsumed
	case "idempotency_conflict":
		return ErrConflict
	case "policy_unavailable":
		return ErrPolicy
	case "stale_preview",
		"Invalid or expired transfer preview",
		"Inactive transfer policy",
		"Transfer wallet unavailable",
		"Transfer tier mismatch",
		"Transfer fee policy violation":
		return ErrStale
	}

	return err
}

func (s Store) ProductionPreview(
	ctx context.Context,
	token, recipient, currency, value string,
) (Quote, error) {
	var quote Quote

	if s.Environment != "production" ||
		s.Brand != "fwd" {
		return quote, ErrInvalid
	}

	amount, err := parseAmount(value)

	if err != nil ||
		!supportedCurrency(currency) ||
		!uuidPattern.MatchString(recipient) {
		return quote, ErrInvalid
	}

	var raw []byte

	err = s.DB.QueryRow(ctx,
		`SELECT public.create_wallet_transfer_preview(
            $1::text,$2::uuid,$3::text,$4::bigint
        )`,
		pgx.QueryExecModeExec,
		token, recipient, currency, amount,
	).Scan(&raw)

	if err != nil {
		return quote, productionTransferError(err)
	}

	if err := json.Unmarshal(raw, &quote); err != nil {
		return Quote{}, err
	}

	quote.ExpiresAt = quote.ExpiresAt.UTC()

	return quote, nil
}

func (s Store) ProductionConfirm(
	ctx context.Context,
	token, preview, key string,
) (Receipt, error) {
	var receipt Receipt

	if s.Environment != "production" ||
		s.Brand != "fwd" ||
		!uuidPattern.MatchString(preview) ||
		!keyPattern.MatchString(key) {
		return receipt, ErrInvalid
	}

	var raw []byte

	err := s.DB.QueryRow(ctx,
		`SELECT public.execute_wallet_transfer(
            $1::text,$2::uuid,$3::text
        )`,
		pgx.QueryExecModeExec,
		token, preview, key,
	).Scan(&raw)

	if err != nil {
		return receipt, productionTransferError(err)
	}

	if err := json.Unmarshal(raw, &receipt); err != nil {
		return Receipt{}, err
	}

	if !referencePattern.MatchString(receipt.Reference) {
		return Receipt{}, errors.New(
			"invalid production receipt reference",
		)
	}

	receipt.OccurredAt = receipt.OccurredAt.UTC()

	return receipt, nil
}
