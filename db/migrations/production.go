package migrations

import (
	"context"
	"errors"

	"github.com/jackc/pgx/v5/pgxpool"
)

var ErrProductionSchemaPending = errors.New(
	"production schema manifest is not approved",
)

var ErrInvalidEnvironment = errors.New(
	"invalid migration environment",
)

// Production migrations must be explicitly reviewed.
// Never fall back to the historical Sandbox manifest.
func ApplyForEnvironment(
	ctx context.Context,
	db *pgxpool.Pool,
	environment string,
) error {
	switch environment {
	case "sandbox":
		return Apply(ctx, db)
	case "production":
		return ErrProductionSchemaPending
	default:
		return ErrInvalidEnvironment
	}
}

func ReadyForEnvironment(
	ctx context.Context,
	db *pgxpool.Pool,
	environment string,
) bool {
	switch environment {
	case "sandbox":
		return Ready(ctx, db)
	default:
		return false
	}
}
