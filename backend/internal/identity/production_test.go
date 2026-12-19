package identity

import (
	"context"
	"errors"
	"os"
	"sync"
	"testing"
	"time"

	"github.com/arashdm2020/FWD/db/migrations"
	"github.com/jackc/pgx/v5/pgxpool"
)

func TestProductionRegistration(t *testing.T) {
	dsn := os.Getenv("FWD_IDENTITY_TEST_DATABASE_URL")
	if dsn == "" {
		t.Skip("isolated PostgreSQL required")
	}

	ctx, cancel := context.WithTimeout(
		context.Background(), 90*time.Second,
	)
	defer cancel()

	db, err := pgxpool.New(ctx, dsn)
	if err != nil {
		t.Fatal(err)
	}
	defer db.Close()

	if err := migrations.Apply(ctx, db); err != nil {
		t.Fatal(err)
	}

	store := Store{
		DB: db,
		Scope: Scope{
			Environment: "production",
			Brand:       "fwd",
		},
	}

	botToken := "123456:synthetic-test-token"

	raw := signedTelegramData(
		botToken,
		time.Now().UTC(),
	)

	_, err = store.SignInTelegram(
		ctx, raw, botToken, "",
	)

	if !errors.Is(err, ErrRegistrationRequired) {
		t.Fatalf("expected registration required: %v", err)
	}

	token, err := store.SignInTelegram(
		ctx, raw, botToken, "ProductionTest",
	)

	if err != nil {
		t.Fatal(err)
	}

	profile, err := store.Profile(ctx, token)

	if err != nil {
		t.Fatal(err)
	}

	if profile.Username != "ProductionTest" {
		t.Fatal("incorrect username")
	}

	var wallets, accounts int
	var balance, reserved int64

	err = db.QueryRow(ctx, `
        SELECT count(*)
        FROM wallets
        WHERE environment='production'
          AND brand_id='fwd'
          AND user_id=$1
    `, profile.ID).Scan(&wallets)

	if err != nil || wallets != 1 {
		t.Fatalf("wallet invariant: %d %v", wallets, err)
	}

	err = db.QueryRow(ctx, `
        SELECT count(*),
               COALESCE(sum(balance),0),
               COALESCE(sum(reserved),0)
        FROM ledger_accounts
        WHERE environment='production'
          AND brand_id='fwd'
          AND owner_id=$1
          AND purpose='wallet'
    `, profile.ID).Scan(
		&accounts, &balance, &reserved,
	)

	if err != nil ||
		accounts != 2 ||
		balance != 0 ||
		reserved != 0 {
		t.Fatalf("ledger invariant failed: %v", err)
	}

	_, err = store.SignInTelegram(
		ctx, raw, botToken, "ProductionTest",
	)

	if !errors.Is(err, ErrTelegramReplay) {
		t.Fatalf("replay was not rejected: %v", err)
	}

	fresh := signedTelegramData(
		botToken,
		time.Now().UTC().Add(-time.Second),
	)

	results := make(chan error, 8)
	var wg sync.WaitGroup

	for i := 0; i < 8; i++ {
		wg.Add(1)

		go func() {
			defer wg.Done()

			_, err := store.SignInTelegram(
				ctx, fresh, botToken, "",
			)
			results <- err
		}()
	}

	wg.Wait()
	close(results)

	success, rejected := 0, 0

	for err := range results {
		switch {
		case err == nil:
			success++
		case errors.Is(err, ErrTelegramReplay):
			rejected++
		default:
			t.Fatal(err)
		}
	}

	if success != 1 || rejected != 7 {
		t.Fatalf(
			"concurrency invariant: success=%d rejected=%d",
			success, rejected,
		)
	}

	if err := store.SignOut(ctx, token); err != nil {
		t.Fatal(err)
	}

	if _, err := store.Profile(ctx, token); err == nil {
		t.Fatal("revoked session remains valid")
	}

	t.Log("Registration: PASS")
	t.Log("Wallet initialization: PASS")
	t.Log("Zero balance invariant: PASS")
	t.Log("Replay rejection: PASS")
	t.Log("Concurrent replay rejection: PASS")
	t.Log("Session revocation: PASS")
}
