package finance

import (
	"context"
	"errors"
	"os"
	"strings"
	"sync"
	"testing"
	"time"

	"github.com/arashdm2020/FWD/backend/internal/identity"
	"github.com/arashdm2020/FWD/db/migrations"
	"github.com/jackc/pgx/v5/pgxpool"
)

func TestSandboxCryptoDeposits(t *testing.T) {
	url := os.Getenv("FWD_TEST_DATABASE_URL")
	if url == "" {
		t.Skip("requires isolated PostgreSQL")
	}
	ctx := context.Background()
	admin, err := pgxpool.New(ctx, url)
	if err != nil {
		t.Fatal(err)
	}
	defer admin.Close()
	if _, err = admin.Exec(ctx, "CREATE SCHEMA sandbox_crypto_test"); err != nil {
		t.Fatal(err)
	}
	defer admin.Exec(ctx, "DROP SCHEMA sandbox_crypto_test CASCADE")
	cfg, err := pgxpool.ParseConfig(url)
	if err != nil {
		t.Fatal(err)
	}
	cfg.ConnConfig.RuntimeParams["search_path"] = "sandbox_crypto_test"
	db, err := pgxpool.NewWithConfig(ctx, cfg)
	if err != nil {
		t.Fatal(err)
	}
	defer db.Close()
	if err = migrations.Apply(ctx, db); err != nil {
		t.Fatal(err)
	}
	s := VoucherStore{Store: Store{DB: db, Scope: identity.Scope{Environment: "sandbox", Brand: "fwd"}}, Keys: NewVoucherKeys()}
	txid := strings.Repeat("a", 64)
	actors := []string{senderID, recipientID, senderID}
	var orders []SandboxCryptoOrder
	for i, key := range []string{"crypto-one", "crypto-two", "crypto-copy"} {
		order, err := s.CreateCryptoOrder(ctx, actors[i], key, "12")
		if err != nil {
			t.Fatal(err)
		}
		if _, err = s.ClaimCryptoOrder(ctx, actors[i], order.ID, txid); err != nil {
			t.Fatal(err)
		}
		orders = append(orders, order)
	}
	if _, err = s.ClaimCryptoOrder(ctx, recipientID, orders[0].ID, txid); !errors.Is(err, ErrMissing) {
		t.Fatal(err)
	}
	if _, err = s.ReviewCryptoOrder(ctx, testManager, orders[0].ID); !errors.Is(err, ErrRestricted) {
		t.Fatal(err)
	}
	if _, err = s.ReviewCryptoOrder(ctx, testReviewer, orders[0].ID); !errors.Is(err, ErrStale) {
		t.Fatal(err)
	}
	for i, order := range orders[:2] {
		event := SandboxChainEvent{TXID: txid, Index: int32(i), Contract: order.Contract, Beneficiary: order.Destination, Amount: order.Amount, Executed: true, Finalized: true}
		if err = s.ObserveCryptoEvent(ctx, senderID, event); !errors.Is(err, ErrRestricted) {
			t.Fatal(err)
		}
		if i == 0 {
			event.Finalized = false
			if err = s.ObserveCryptoEvent(ctx, testManager, event); err != nil {
				t.Fatal(err)
			}
			if _, err = s.ReviewCryptoOrder(ctx, testReviewer, order.ID); !errors.Is(err, ErrStale) {
				t.Fatal(err)
			}
			event.Finalized = true
		}

		for range 2 {
			if err = s.ObserveCryptoEvent(ctx, testManager, event); err != nil {
				t.Fatal(err)
			}
		}
	}
	var wg sync.WaitGroup
	results := make([]SandboxCryptoOrder, 4)
	reviewErrors := make([]error, len(results))
	for i, index := range []int{0, 0, 1, 2} {
		wg.Go(func() { results[i], reviewErrors[i] = s.ReviewCryptoOrder(ctx, testReviewer, orders[index].ID) })
	}
	wg.Wait()
	for _, err := range reviewErrors {
		if err != nil {
			t.Fatal(err)
		}
	}
	check(t, results[0].State, "credited")
	check(t, results[1].State, "credited")
	check(t, *results[0].Reference, *results[1].Reference)
	check(t, results[2].State, "credited")
	check(t, results[3].State, "exception")
	check(t, *results[3].Reason, "unmatched_attribution")
	var credits, events int
	err = db.QueryRow(ctx, `SELECT (SELECT count(*) FROM sandbox_crypto_reviews WHERE journal_id IS NOT NULL),
 (SELECT count(*) FROM financial_outbox WHERE event_type='deposit.credited')`).Scan(&credits, &events)
	if err != nil {
		t.Fatal(err)
	}
	check(t, credits, 2)
	check(t, events, 2)
	wallet, err := s.Wallet(ctx, senderID)
	if err != nil {
		t.Fatal(err)
	}
	check(t, wallet[0].Available, "262.000000")
	now := s.now()
	s.Clock = func() time.Time { return now }
	for _, scenario := range []struct {
		key, amount, reason string
		receiptDelay        time.Duration
		eventCount          int32
	}{
		{"short", "11", "amount_mismatch", 0, 1},
		{"excess", "13", "amount_mismatch", 0, 1},
		{"late", "12", "late_receipt", 16 * time.Minute, 1},
		{"ambiguous", "12", "ambiguous_receipt", 0, 2},
	} {
		order, err := s.CreateCryptoOrder(ctx, senderID, scenario.key, "12")
		if err != nil {
			t.Fatal(err)
		}
		ref := strings.Repeat(map[string]string{"short": "b", "excess": "c", "late": "d", "ambiguous": "e"}[scenario.key], 64)
		if _, err = s.ClaimCryptoOrder(ctx, senderID, order.ID, ref); err != nil {
			t.Fatal(err)
		}
		now = now.Add(scenario.receiptDelay)
		for index := range scenario.eventCount {
			err = s.ObserveCryptoEvent(ctx, testManager, SandboxChainEvent{TXID: ref, Index: index, Contract: order.Contract, Beneficiary: order.Destination, Amount: scenario.amount, Executed: true, Finalized: true})
			if err != nil {
				t.Fatal(err)
			}
		}
		review, err := s.ReviewCryptoOrder(ctx, testReviewer, order.ID)
		if err != nil {
			t.Fatal(err)
		}
		check(t, review.State, "exception")
		check(t, *review.Reason, scenario.reason)
	}

}
