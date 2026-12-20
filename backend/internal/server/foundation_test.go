package server_test

import (
	"context"
	"errors"
	"os"
	"testing"
	"time"

	"github.com/arashdm2020/FWD/backend/internal/identity"
	"github.com/arashdm2020/FWD/db/migrations"
	"github.com/jackc/pgx/v5"
	"github.com/jackc/pgx/v5/pgconn"
	"github.com/jackc/pgx/v5/pgxpool"
)

func TestFoundation(t *testing.T) {
	url := os.Getenv("FWD_TEST_DATABASE_URL")
	if url == "" {
		t.Skip("FWD_TEST_DATABASE_URL needs an empty disposable PostgreSQL database")
	}
	ctx, cancel := context.WithTimeout(context.Background(), 15*time.Second)
	defer cancel()
	db, err := pgxpool.New(ctx, url)
	if err != nil {
		t.Fatal("invalid test database configuration")
	}
	defer db.Close()
	if migrations.Ready(ctx, db) {
		t.Fatal("test database must be empty")
	}
	for range 2 {
		if err := migrations.Apply(ctx, db); err != nil {
			t.Fatal(err)
		}
	}
	if !migrations.Ready(ctx, db) {
		t.Fatal("database not ready after migration")
	}
	web := identity.Store{DB: db, Scope: identity.Scope{Environment: "sandbox", Brand: "fwd"}}
	webToken, err := web.SignInFixture(ctx, "sandbox-web")
	if err != nil {
		t.Fatal(err)
	}
	telegramToken, err := web.SignInFixture(ctx, "sandbox-telegram")
	if err != nil {
		t.Fatal(err)
	}
	webUser, err := web.Profile(ctx, webToken)
	if err != nil {
		t.Fatal(err)
	}
	telegramUser, err := web.Profile(ctx, telegramToken)
	if err != nil || webUser != telegramUser {
		t.Fatalf("channel identity mismatch: %v", err)
	}
	var users, links int
	if err := db.QueryRow(ctx, "SELECT (SELECT count(*) FROM users), (SELECT count(*) FROM identity_links)").Scan(&users, &links); err != nil || users != 4 || links != 5 {
		t.Fatalf("unexpected seed counts: users=%d links=%d error=%v", users, links, err)
	}
	if _, err := db.Exec(ctx, "INSERT INTO brands VALUES ('sandbox', 'other'), ('production', 'fwd') ON CONFLICT DO NOTHING"); err != nil {
		t.Fatal(err)
	}
	for _, scope := range []identity.Scope{{Environment: "sandbox", Brand: "other"}, {Environment: "production", Brand: "fwd"}} {
		other := identity.Store{DB: db, Scope: scope}
		if _, err := other.Profile(ctx, webToken); !errors.Is(err, pgx.ErrNoRows) {
			t.Fatalf("cross-scope session lookup: %v", err)
		}
		_, err := db.Exec(ctx, "INSERT INTO identity_links VALUES ($1, $2, 'sandbox-web', 'demo', $3)", scope.Environment, scope.Brand, webUser.ID)
		requireSQLState(t, err, "23503")
	}
	_, err = db.Exec(ctx, `INSERT INTO users (environment,brand_id,id,username,display_name)
        VALUES ('sandbox','fwd','cccccccc-cccc-cccc-cccc-cccccccccccc','sandboxdemo','Duplicate')`)
	requireSQLState(t, err, "23505")
	_, err = db.Exec(ctx, "UPDATE users SET username='renamed' WHERE environment='sandbox' AND brand_id='fwd'")
	requireSQLState(t, err, "23514")
}

func requireSQLState(t *testing.T, err error, state string) {
	t.Helper()
	var pgError *pgconn.PgError
	if !errors.As(err, &pgError) || pgError.Code != state {
		t.Fatalf("expected SQLSTATE %s, got %v", state, err)
	}
}
