package identity

import (
	"context"
	"errors"
	"time"

	"github.com/jackc/pgx/v5"
)

var ErrTelegramReplay = errors.New(
	"telegram authentication already consumed",
)

func (s Store) consumeTelegramIdentity(
	ctx context.Context,
	tx pgx.Tx,
	verified TelegramIdentity,
) error {
	if s.Scope.Environment != "production" ||
		verified.User.ID <= 0 ||
		verified.AuthDate.IsZero() {
		return ErrTelegramAuth
	}

	expires := verified.AuthDate.Add(
		TelegramAuthTTL + time.Minute,
	)

	tag, err := tx.Exec(ctx, `
        INSERT INTO telegram_auth_replays (
            environment,
            brand_id,
            replay_digest,
            telegram_user_id,
            auth_date,
            expires_at
        )
        SELECT $1, $2, $3, $4, $5, $6
        WHERE $5::timestamptz >=
            clock_timestamp() - interval '5 minutes'
        AND $5::timestamptz <=
            clock_timestamp() + interval '30 seconds'
        ON CONFLICT DO NOTHING
    `,
		s.Scope.Environment,
		s.Scope.Brand,
		verified.ReplayKey[:],
		verified.User.ID,
		verified.AuthDate,
		expires,
	)

	if err != nil {
		return err
	}

	if tag.RowsAffected() != 1 {
		return ErrTelegramReplay
	}

	return nil
}

func (s Store) PurgeTelegramReplays(
	ctx context.Context,
) (int64, error) {
	if s.Scope.Environment != "production" {
		return 0, ErrTelegramAuth
	}

	if s.Restricted {
		var count int64
		err := s.DB.QueryRow(ctx, `SELECT public.purge_production_identity()`).Scan(&count)
		return count, err
	}
	tag, err := s.DB.Exec(ctx, `
        DELETE FROM telegram_auth_replays
        WHERE environment = $1
          AND brand_id = $2
          AND expires_at <= clock_timestamp()
    `,
		s.Scope.Environment,
		s.Scope.Brand,
	)

	return tag.RowsAffected(), err
}
