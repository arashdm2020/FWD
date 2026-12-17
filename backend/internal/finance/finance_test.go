package finance

import (
	"context"
	"errors"
	"os"
	"sync"
	"testing"
	"time"

	"github.com/arashdm2020/FWD/backend/internal/identity"
	"github.com/arashdm2020/FWD/db/migrations"
	"github.com/jackc/pgx/v5/pgconn"
	"github.com/jackc/pgx/v5/pgxpool"
)

const senderID = "046a7ac5-3777-4d2d-8e58-1fc1cb0e03f4"
const recipientID = "046a7ac5-3777-4d2d-8e58-1fc1cb0e03f5"

func check[T comparable](t *testing.T, got, want T) {
	t.Helper()
	if got != want {
		t.Fatalf("got %v, want %v", got, want)
	}
}

func TestExactMoney(t *testing.T) {
	for _, c := range []struct {
		value      string
		rate       int
		fee, total int64
	}{
		{"100", 100, 1000000, 101000000},
		{"100", 10, 100000, 100100000},
		{"0.000050", 100, 0, 50},
		{"0.000150", 100, 2, 152},
		{"0.000250", 100, 2, 252},
	} {
		amount, err := parseAmount(c.value)
		if err != nil {
			t.Fatal(err)
		}
		fee, total, err := charge(amount, c.rate)
		if err != nil {
			t.Fatal(err)
		}
		check(t, fee, c.fee)
		check(t, total, c.total)
	}
	for _, invalid := range []string{"0", "-1", "+1", "01e2", "1.0000001", ".1", "1.", "9223372036854.775808"} {
		if _, err := parseAmount(invalid); !errors.Is(err, ErrInvalid) {
			t.Fatal(invalid, err)
		}
	}
	amount, err := parseAmount("9223372036854.775807")
	if err != nil {
		t.Fatal(err)
	}
	if _, _, err = charge(amount, 100); !errors.Is(err, ErrInvalid) {
		t.Fatal(err)
	}
	check(t, financialMonth(time.Date(2027, 1, 31, 21, 0, 0, 0, time.UTC)), "2027-02-01")
}

func TestFinancialIntegration(t *testing.T) {
	url := os.Getenv("FWD_TEST_DATABASE_URL")
	if url == "" {
		t.Skip("FWD_TEST_DATABASE_URL is required")
	}
	ctx, cancel := context.WithTimeout(context.Background(), 30*time.Second)
	defer cancel()
	admin, err := pgxpool.New(ctx, url)
	if err != nil {
		t.Fatal(err)
	}
	defer admin.Close()
	if _, err = admin.Exec(ctx, "CREATE SCHEMA ledger_test"); err != nil {
		t.Fatal(err)
	}
	defer admin.Exec(context.Background(), "DROP SCHEMA ledger_test CASCADE")
	cfg, err := pgxpool.ParseConfig(url)
	if err != nil {
		t.Fatal(err)
	}
	cfg.ConnConfig.RuntimeParams["search_path"] = "ledger_test"
	db, err := pgxpool.NewWithConfig(ctx, cfg)
	if err != nil {
		t.Fatal(err)
	}
	defer db.Close()
	if err = migrations.Apply(ctx, db); err != nil {
		t.Fatal(err)
	}
	store := Store{DB: db, Scope: identity.Scope{Environment: "sandbox", Brand: "fwd"}}

	preview := func(actor, recipient, currency, amount string) Quote {
		t.Helper()
		quote, err := store.Preview(ctx, actor, recipient, currency, amount)
		if err != nil {
			t.Fatal(err)
		}
		return quote
	}
	confirm := func(actor, id, key string) Receipt {
		t.Helper()
		receipt, err := store.Confirm(ctx, actor, id, key)
		if err != nil {
			t.Fatal(err)
		}
		return receipt
	}
	wallet := func(actor string) []Balance {
		t.Helper()
		balance, err := store.Wallet(ctx, actor)
		if err != nil {
			t.Fatal(err)
		}
		return balance
	}
	exec := func(sql string, args ...any) {
		t.Helper()
		if _, err := db.Exec(ctx, sql, args...); err != nil {
			t.Fatal(err)
		}
	}

	t.Run("journal constraint and immutability", func(t *testing.T) {
		tx, err := db.Begin(ctx)
		if err != nil {
			t.Fatal(err)
		}
		defer tx.Rollback(ctx)
		_, err = tx.Exec(ctx, `INSERT INTO journals (environment,brand_id,kind,reference)
            VALUES ('sandbox','fwd','transfer','TR-11111111-111-11-11111')`)
		if err != nil {
			t.Fatal(err)
		}
		var dbErr *pgconn.PgError
		if err = tx.Commit(ctx); !errors.As(err, &dbErr) || dbErr.Code != "23514" {
			t.Fatal(err)
		}

		tx, err = db.Begin(ctx)
		if err != nil {
			t.Fatal(err)
		}
		defer tx.Rollback(ctx)
		var account string
		if err = tx.QueryRow(ctx, `SELECT id::text FROM ledger_accounts WHERE currency='USD' AND purpose='fee'`).Scan(&account); err != nil {
			t.Fatal(err)
		}
		if _, err = store.post(ctx, tx, "transfer", nil, []posting{{account, "USD", "credit", 1}}); !errors.As(err, &dbErr) || dbErr.Code != "23514" {
			t.Fatal(err)
		}
		if _, err = db.Exec(ctx, "UPDATE ledger_entries SET amount=amount+1"); !errors.As(err, &dbErr) || dbErr.Code != "23514" {
			t.Fatal(err)
		}
	})

	t.Run("transfer, replay and isolation", func(t *testing.T) {
		quote := preview(senderID, recipientID, "USD", "100")
		check(t, quote.Total, "101.000000")
		first := confirm(senderID, quote.ID, "same-key")
		second := confirm(senderID, quote.ID, "same-key")
		check(t, second.Reference, first.Reference)
		if _, err := store.Confirm(ctx, senderID, quote.ID, "different-key"); !errors.Is(err, ErrConsumed) {
			t.Fatal(err)
		}
		other := preview(senderID, recipientID, "USD", "1")
		if _, err := store.Confirm(ctx, senderID, other.ID, "same-key"); !errors.Is(err, ErrConflict) {
			t.Fatal(err)
		}
		if _, err := store.Confirm(ctx, recipientID, other.ID, "foreign-actor"); !errors.Is(err, ErrMissing) {
			t.Fatal(err)
		}
		phantom := Store{DB: db, Scope: identity.Scope{Environment: "sandbox", Brand: "other"}}
		if _, err := phantom.Receipt(ctx, senderID, first.Reference); !errors.Is(err, ErrMissing) {
			t.Fatal(err)
		}
		if _, err := phantom.Resolve(ctx, senderID, recipientID); !errors.Is(err, ErrMissing) {
			t.Fatal(err)
		}
		if _, err := store.Resolve(ctx, senderID, "@sAnDbOxReCiPiEnT"); err != nil {
			t.Fatal(err)
		}
		check(t, wallet(senderID)[0].Available, "149.000000")
		check(t, wallet(recipientID)[0].Available, "300.000000")
		if err := migrations.Apply(ctx, db); err != nil {
			t.Fatal(err)
		}
		check(t, wallet(senderID)[0].Available, "149.000000")
		var fee string
		var outbox, openings int
		if err := db.QueryRow(ctx, `SELECT balance::text,(SELECT count(*) FROM financial_outbox),
            (SELECT count(*) FROM journals WHERE kind='opening') FROM ledger_accounts WHERE purpose='fee' AND currency='USD'`).Scan(&fee, &outbox, &openings); err != nil {
			t.Fatal(err)
		}
		check(t, fee, "1000000")
		check(t, outbox, 1)
		check(t, openings, 4)
		reverse := preview(recipientID, senderID, "EUR", "10")
		check(t, reverse.Fee, "0.010000")
		confirm(recipientID, reverse.ID, "vip-key")
	})

	race := func(actor string, quotes []Quote, keys []string) (int, []error) {
		t.Helper()
		var wg sync.WaitGroup
		start := make(chan struct{})
		failures := make([]error, len(quotes))
		for i, quote := range quotes {
			wg.Add(1)
			go func() {
				defer wg.Done()
				<-start
				_, failures[i] = store.Confirm(ctx, actor, quote.ID, keys[i])
			}()
		}
		close(start)
		wg.Wait()
		wins := 0
		for _, err := range failures {
			if err == nil {
				wins++
			}
		}
		return wins, failures
	}

	t.Run("concurrent retries and overspend", func(t *testing.T) {
		duplicate := preview(senderID, recipientID, "EUR", "1")
		wins, failures := race(senderID, []Quote{duplicate, duplicate}, []string{"dup-a", "dup-b"})
		check(t, wins, 1)
		for _, err := range failures {
			if err != nil && !errors.Is(err, ErrConsumed) {
				t.Fatal(err)
			}
		}
		replay := preview(senderID, recipientID, "EUR", "1")
		wins, _ = race(senderID, []Quote{replay, replay}, []string{"racing-key", "racing-key"})
		check(t, wins, 2)
		a, b := preview(senderID, recipientID, "USD", "100"), preview(senderID, recipientID, "USD", "100")
		wins, failures = race(senderID, []Quote{a, b}, []string{"overspend-a", "overspend-b"})
		check(t, wins, 1)
		for _, err := range failures {
			if err != nil && !errors.Is(err, ErrFunds) {
				t.Fatal(err)
			}
		}
		check(t, wallet(senderID)[0].Available, "48.000000")
	})

	t.Run("original usage bucket and holds", func(t *testing.T) {
		id, err := store.reserve(ctx, senderID, "USD", 20*units, &quota{"withdrawal", 20 * units})
		if err != nil {
			t.Fatal(err)
		}
		check(t, wallet(senderID)[0].Available, "28.000000")
		check(t, wallet(senderID)[0].Reserved, "20.000000")
		if _, err := store.Confirm(ctx, senderID, preview(senderID, recipientID, "USD", "30").ID, "held-spend"); !errors.Is(err, ErrFunds) {
			t.Fatal(err)
		}
		if _, err = store.reserve(ctx, senderID, "EUR", units, &quota{"withdrawal", 181 * units}); !errors.Is(err, ErrLimit) {
			t.Fatal(err)
		}
		if _, err = store.reserve(ctx, senderID, "EUR", units, &quota{"issuance", 501 * units}); !errors.Is(err, ErrLimit) {
			t.Fatal(err)
		}
		if _, err = store.reserve(ctx, recipientID, "EUR", units, &quota{"withdrawal", 15001 * units}); !errors.Is(err, ErrLimit) {
			t.Fatal(err)
		}

		// Move the stored test reservation to a previous month before resolving it.
		exec(`INSERT INTO usage_buckets VALUES ('sandbox','fwd',$1,'withdrawal','2020-01-01',20000000,0)`, senderID)
		exec(`UPDATE financial_holds SET quota_month='2020-01-01' WHERE id=$1`, id)
		exec(`DELETE FROM usage_buckets WHERE month <> '2020-01-01' AND kind='withdrawal' AND user_id=$1`, senderID)
		var destination string
		if err = db.QueryRow(ctx, `SELECT id::text FROM ledger_accounts WHERE currency='USD' AND purpose='fee'`).Scan(&destination); err != nil {
			t.Fatal(err)
		}
		if _, err = store.capture(ctx, senderID, id, destination); err != nil {
			t.Fatal(err)
		}
		if _, err = store.capture(ctx, senderID, id, destination); !errors.Is(err, ErrConsumed) {
			t.Fatal(err)
		}
		if err = store.release(ctx, senderID, id); !errors.Is(err, ErrConsumed) {
			t.Fatal(err)
		}
		var reserved, consumed int64
		if err = db.QueryRow(ctx, `SELECT reserved,consumed FROM usage_buckets WHERE month='2020-01-01'`).Scan(&reserved, &consumed); err != nil {
			t.Fatal(err)
		}
		check(t, reserved, int64(0))
		check(t, consumed, int64(20*units))
		releaseID, err := store.reserve(ctx, senderID, "USD", 10*units, nil)
		if err != nil {
			t.Fatal(err)
		}
		if err = store.release(ctx, senderID, releaseID); err != nil {
			t.Fatal(err)
		}
		if err = store.release(ctx, senderID, releaseID); err != nil {
			t.Fatal(err)
		}
		check(t, wallet(senderID)[0].Available, "28.000000")
		check(t, wallet(senderID)[0].Reserved, "0.000000")
	})

	t.Run("policy and expired preview", func(t *testing.T) {
		fresh := preview(senderID, recipientID, "USD", "1")
		exec(`INSERT INTO financial_policies SELECT environment,brand_id,2,standard_bps,vip_bps,
            issuance_unverified,withdrawal_unverified,withdrawal_verified FROM financial_policies WHERE version=1`)
		exec(`UPDATE active_financial_policies SET version=2`)
		if _, err := store.Confirm(ctx, senderID, fresh.ID, "stale-policy"); !errors.Is(err, ErrStale) {
			t.Fatal(err)
		}
		var expired string
		err := db.QueryRow(ctx, `INSERT INTO transfer_previews
            (environment,brand_id,actor_id,recipient_id,currency,tier,principal,fee,total,net,policy_version,expires_at)
            VALUES ('sandbox','fwd',$1,$2,'USD','standard',1000000,10000,1010000,1000000,2,now()-interval '1 minute')
            RETURNING id::text`, senderID, recipientID).Scan(&expired)
		if err != nil {
			t.Fatal(err)
		}
		if _, err := store.Confirm(ctx, senderID, expired, "expired-key"); !errors.Is(err, ErrStale) {
			t.Fatal(err)
		}
	})
}
