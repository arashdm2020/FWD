package identity

import (
	"context"
	"crypto/rand"
	"crypto/sha256"
	"encoding/base64"
	"errors"
	"regexp"
	"strconv"
	"strings"
	"time"
	"unicode/utf8"

	"github.com/jackc/pgx/v5"
	"github.com/jackc/pgx/v5/pgconn"
)

var (
	ErrRegistrationRequired = errors.New("registration required")
	ErrInvalidUsername      = errors.New("invalid username")
	ErrUsernameUnavailable  = errors.New("username unavailable")

	usernamePattern = regexp.MustCompile(
		`^[A-Za-z][A-Za-z0-9_]{2,31}$`,
	)
)

func (s Store) SignInTelegram(
	ctx context.Context,
	rawInitData string,
	botToken string,
	requestedUsername string,
) (string, error) {

	if s.Scope.Environment != "production" {
		return "", ErrTelegramAuth
	}

	verified, err := VerifyTelegramInitData(
		rawInitData,
		botToken,
		time.Now().UTC(),
	)
	if err != nil {
		return "", err
	}

	if s.Restricted {
		return s.signInVerifiedRestricted(ctx, verified, requestedUsername)
	}
	subject := strconv.FormatInt(verified.User.ID, 10)

	tx, err := s.DB.Begin(ctx)
	if err != nil {
		return "", err
	}
	defer tx.Rollback(ctx)

	// Serialize registration and login for this identity.
	lockKey := s.Scope.Environment + ":" +
		s.Scope.Brand + ":telegram:" + subject

	_, err = tx.Exec(ctx, `
        SELECT pg_advisory_xact_lock(
            hashtextextended($1, 0)
        )
    `, lockKey)

	if err != nil {
		return "", err
	}

	var userID string

	err = tx.QueryRow(ctx, `
        SELECT user_id::text
        FROM identity_links
        WHERE environment = $1
          AND brand_id = $2
          AND provider = 'telegram'
          AND subject = $3
    `,
		s.Scope.Environment,
		s.Scope.Brand,
		subject,
	).Scan(&userID)

	switch {
	case errors.Is(err, pgx.ErrNoRows):

		username := strings.TrimSpace(requestedUsername)

		if username == "" {
			return "", ErrRegistrationRequired
		}

		if !usernamePattern.MatchString(username) {
			return "", ErrInvalidUsername
		}

		displayName := strings.TrimSpace(
			verified.User.FirstName + " " +
				verified.User.LastName,
		)

		if displayName == "" ||
			!utf8.ValidString(displayName) ||
			utf8.RuneCountInString(displayName) > 256 {
			displayName = username
		}

		err = tx.QueryRow(ctx, `
            INSERT INTO users (
                environment,
                brand_id,
                id,
                username,
                display_name
            )
            VALUES (
                $1, $2, gen_random_uuid(), $3, $4
            )
            RETURNING id::text
        `,
			s.Scope.Environment,
			s.Scope.Brand,
			username,
			displayName,
		).Scan(&userID)

		if err != nil {
			var pgErr *pgconn.PgError

			if errors.As(err, &pgErr) &&
				pgErr.Code == "23505" {
				return "", ErrUsernameUnavailable
			}

			return "", err
		}

		_, err = tx.Exec(ctx, `
            INSERT INTO identity_links (
                environment,
                brand_id,
                provider,
                subject,
                user_id
            )
            VALUES ($1, $2, 'telegram', $3, $4)
        `,
			s.Scope.Environment,
			s.Scope.Brand,
			subject,
			userID,
		)

		if err != nil {
			return "", err
		}

		locale := "en"

		if verified.User.LanguageCode == "fa" ||
			strings.HasPrefix(
				verified.User.LanguageCode, "fa-",
			) {
			locale = "fa"
		}

		_, err = tx.Exec(ctx, `
            INSERT INTO locale_preferences (
                environment,
                brand_id,
                user_id,
                locale
            )
            VALUES ($1, $2, $3, $4)
        `,
			s.Scope.Environment,
			s.Scope.Brand,
			userID,
			locale,
		)

		if err != nil {
			return "", err
		}

	case err != nil:
		return "", err
	}

	_, err = tx.Exec(ctx, `
        INSERT INTO wallets (
            environment,
            brand_id,
            user_id,
            tier,
            verified,
            enabled
        )
        VALUES ($1, $2, $3, 'standard', false, true)
        ON CONFLICT (environment, brand_id, user_id)
        DO NOTHING
    `,
		s.Scope.Environment,
		s.Scope.Brand,
		userID,
	)

	if err != nil {
		return "", err
	}

	_, err = tx.Exec(ctx, `
        INSERT INTO ledger_accounts (
            environment,
            brand_id,
            owner_id,
            purpose,
            currency
        )
        SELECT $1, $2, $3, 'wallet', currency
        FROM (VALUES ('USD'), ('EUR')) AS c(currency)
        ON CONFLICT (
            environment,
            brand_id,
            owner_id,
            purpose,
            currency,
            service_id
        ) DO NOTHING
    `,
		s.Scope.Environment,
		s.Scope.Brand,
		userID,
	)

	if err != nil {
		return "", err
	}

	var walletAccounts int

	err = tx.QueryRow(ctx, `
        SELECT count(*)
        FROM ledger_accounts
        WHERE environment = $1
          AND brand_id = $2
          AND owner_id = $3
          AND purpose = 'wallet'
          AND service_id IS NULL
          AND currency IN ('USD', 'EUR')
    `,
		s.Scope.Environment,
		s.Scope.Brand,
		userID,
	).Scan(&walletAccounts)

	if err != nil {
		return "", err
	}

	if walletAccounts != 2 {
		return "", errors.New(
			"wallet ledger initialization invariant failed",
		)
	}

	// Consume signed InitData in the same transaction.
	if err := s.consumeTelegramIdentity(
		ctx, tx, verified,
	); err != nil {
		return "", err
	}

	var random [32]byte

	if _, err := rand.Read(random[:]); err != nil {
		return "", err
	}

	token := base64.RawURLEncoding.EncodeToString(
		random[:],
	)

	digest := sha256.Sum256([]byte(token))

	_, err = tx.Exec(ctx, `
        INSERT INTO sessions (
            environment,
            brand_id,
            digest,
            user_id,
            expires_at
        )
        VALUES (
            $1, $2, $3, $4,
            clock_timestamp() +
                $5 * interval '1 second'
        )
    `,
		s.Scope.Environment,
		s.Scope.Brand,
		digest[:],
		userID,
		int(SessionTTL.Seconds()),
	)

	if err != nil {
		return "", err
	}

	if err := tx.Commit(ctx); err != nil {
		return "", err
	}

	return token, nil
}

// The caller has already verified the Telegram signature and freshness.
func (s Store) signInVerifiedRestricted(ctx context.Context, v TelegramIdentity, requested string) (string, error) {
	username := strings.TrimSpace(requested)
	if username != "" && !usernamePattern.MatchString(username) {
		return "", ErrInvalidUsername
	}
	display := strings.TrimSpace(v.User.FirstName + " " + v.User.LastName)
	if display == "" || !utf8.ValidString(display) || utf8.RuneCountInString(display) > 256 {
		display = username
	}
	locale := "en"
	if v.User.LanguageCode == "fa" || strings.HasPrefix(v.User.LanguageCode, "fa-") {
		locale = "fa"
	}
	var random [32]byte
	if _, err := rand.Read(random[:]); err != nil {
		return "", err
	}
	token := base64.RawURLEncoding.EncodeToString(random[:])
	digest := sha256.Sum256([]byte(token))
	var id string
	err := s.DB.QueryRow(ctx, `SELECT public.provision_verified_telegram_identity($1::bigint,$2::text,$3::text,$4::text,$5::bytea,$6::timestamptz,$7::bytea)::text`,
		pgx.QueryExecModeExec, v.User.ID, username, display, locale, v.ReplayKey[:], v.AuthDate, digest[:]).Scan(&id)
	if err != nil {
		var e *pgconn.PgError
		if errors.As(err, &e) {
			switch e.Message {
			case "registration_required":
				return "", ErrRegistrationRequired
			case "invalid_username":
				return "", ErrInvalidUsername
			case "telegram_replay":
				return "", ErrTelegramReplay
			}
			if e.Code == "23505" {
				return "", ErrUsernameUnavailable
			}
		}
		return "", err
	}
	return token, nil
}
