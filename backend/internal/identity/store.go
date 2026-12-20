package identity

import (
	"context"
	"crypto/rand"
	"crypto/sha256"
	"encoding/base64"
	"encoding/json"
	"time"

	"github.com/jackc/pgx/v5"
	"github.com/jackc/pgx/v5/pgxpool"
)

const SessionTTL = 20 * time.Minute

type Profile struct {
	ID          string `json:"id"`
	Username    string `json:"username"`
	DisplayName string `json:"displayName"`
	Locale      string `json:"locale"`
}

type Scope struct {
	Environment string
	Brand       string
}

type Store struct {
	DB         *pgxpool.Pool
	Scope      Scope
	Restricted bool
}

// SignInFixture accepts an adapter selected by server routing.
func (s Store) SignInFixture(ctx context.Context, provider string) (string, error) {
	var random [32]byte
	if _, err := rand.Read(random[:]); err != nil {
		return "", err
	}
	token := base64.RawURLEncoding.EncodeToString(random[:])
	digest := sha256.Sum256([]byte(token))
	tx, err := s.DB.Begin(ctx)
	if err != nil {
		return "", err
	}
	defer tx.Rollback(ctx)
	if _, err := tx.Exec(ctx, `DELETE FROM sessions
        WHERE environment=$1 AND brand_id=$2 AND expires_at <= now()`, s.Scope.Environment, s.Scope.Brand); err != nil {
		return "", err
	}
	var userID string
	if err := tx.QueryRow(ctx, `INSERT INTO sessions
        SELECT environment, brand_id, $4, user_id, now() + $5 * interval '1 second'
        FROM identity_links WHERE environment=$1 AND brand_id=$2 AND provider=$3 AND subject='demo'
        RETURNING user_id::text`,
		s.Scope.Environment, s.Scope.Brand, provider, digest[:], int(SessionTTL.Seconds())).Scan(&userID); err != nil {
		return "", err
	}
	return token, tx.Commit(ctx)
}

func (s Store) Profile(ctx context.Context, token string) (Profile, error) {
	digest := sha256.Sum256([]byte(token))
	if s.Restricted && s.Scope.Environment == "production" {
		var p Profile
		var raw []byte
		err := s.DB.QueryRow(ctx, `SELECT public.production_identity_profile($1::bytea)`, digest[:]).Scan(&raw)
		if err != nil || len(raw) == 0 {
			return p, pgx.ErrNoRows
		}
		err = json.Unmarshal(raw, &p)
		return p, err
	}
	var p Profile
	err := s.DB.QueryRow(ctx, `SELECT u.id::text, u.username, u.display_name, COALESCE(l.locale, 'en')
        FROM sessions s JOIN users u ON (s.environment,s.brand_id,s.user_id)=(u.environment,u.brand_id,u.id)
        LEFT JOIN locale_preferences l ON (l.environment,l.brand_id,l.user_id)=(u.environment,u.brand_id,u.id)
        WHERE s.environment=$1 AND s.brand_id=$2 AND s.digest=$3 AND s.expires_at > now()`,
		s.Scope.Environment, s.Scope.Brand, digest[:]).Scan(&p.ID, &p.Username, &p.DisplayName, &p.Locale)
	return p, err
}

func (s Store) SignOut(ctx context.Context, token string) error {
	digest := sha256.Sum256([]byte(token))
	if s.Restricted && s.Scope.Environment == "production" {
		_, err := s.DB.Exec(ctx, `SELECT public.end_production_identity_session($1::bytea)`, digest[:])
		return err
	}
	_, err := s.DB.Exec(ctx, "DELETE FROM sessions WHERE environment=$1 AND brand_id=$2 AND digest=$3",
		s.Scope.Environment, s.Scope.Brand, digest[:])
	return err
}
