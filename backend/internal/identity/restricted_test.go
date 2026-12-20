package identity

import (
	"context"
	"crypto/rand"
	"encoding/hex"
	"errors"
	"os"
	"testing"
	"time"

	"github.com/arashdm2020/FWD/backend/internal/dbrole"
	"github.com/jackc/pgx/v5"
	"github.com/jackc/pgx/v5/pgxpool"
)

func TestRestrictedTelegramIdentity(t *testing.T) {
	dsn := os.Getenv("FWD_RESTRICTED_IDENTITY_TEST_DATABASE_URL")
	if dsn == "" {
		t.Skip("isolated candidate identity database required")
	}
	ctx, cancel := context.WithTimeout(context.Background(), 30*time.Second)
	defer cancel()
	admin, err := pgxpool.New(ctx, dsn)
	if err != nil {
		t.Fatal(err)
	}
	defer admin.Close()
	var name string
	if err = admin.QueryRow(ctx, "SELECT current_database()").Scan(&name); err != nil || name != "fwd_production_identity_test" {
		t.Fatal("unexpected database")
	}
	var random [16]byte
	if _, err = rand.Read(random[:]); err != nil {
		t.Fatal(err)
	}
	password := hex.EncodeToString(random[:])
	login := "identity_test_" + password
	if _, err = admin.Exec(ctx, "CREATE ROLE "+login+" LOGIN NOINHERIT PASSWORD '"+password+"'; GRANT fwd_identity_runtime TO "+login); err != nil {
		t.Fatal(err)
	}
	defer func() {
		if _, e := admin.Exec(ctx, "DROP ROLE "+login); e != nil {
			t.Error(e)
		}
	}()
	cfg, err := pgxpool.ParseConfig(dsn)
	if err != nil {
		t.Fatal(err)
	}
	cfg.ConnConfig.User = login
	cfg.ConnConfig.Password = password
	cfg.AfterConnect = func(ctx context.Context, c *pgx.Conn) error {
		if _, e := c.Exec(ctx, "SET ROLE fwd_identity_runtime"); e != nil {
			return e
		}
		return dbrole.Validate(ctx, c, "fwd_identity_runtime")
	}
	pool, err := pgxpool.NewWithConfig(ctx, cfg)
	if err != nil {
		t.Fatal(err)
	}
	defer pool.Close()
	s := Store{DB: pool, Scope: Scope{Environment: "production", Brand: "fwd"}, Restricted: true}
	token := "123456:synthetic-test-token"
	raw := signedTelegramData(token, time.Now().UTC())
	if _, err = s.SignInTelegram(ctx, raw, token, ""); !errors.Is(err, ErrRegistrationRequired) {
		t.Fatal("registration required", err)
	}
	session, err := s.SignInTelegram(ctx, raw, token, "RestrictedTest")
	if err != nil {
		t.Fatal(err)
	}
	if _, err = s.SignInTelegram(ctx, raw, token, "RestrictedTest"); !errors.Is(err, ErrTelegramReplay) {
		t.Fatal("replay", err)
	}
	profile, err := s.Profile(ctx, session)
	if err != nil || profile.Username != "RestrictedTest" {
		t.Fatal("profile", err)
	}
	if err = s.SignOut(ctx, session); err != nil {
		t.Fatal(err)
	}
	if _, err = s.Profile(ctx, session); !errors.Is(err, pgx.ErrNoRows) {
		t.Fatal("logout", err)
	}
}
