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
	correctedTXID := strings.Repeat("f", 64)
	if _, err = s.CorrectCryptoClaim(ctx, recipientID, orders[2].ID, correctedTXID, 1); !errors.Is(err, ErrMissing) {
		t.Fatal(err)
	}
	if _, err = s.CorrectCryptoClaim(ctx, senderID, orders[0].ID, correctedTXID, 1); !errors.Is(err, ErrStale) {
		t.Fatal(err)
	}
	for i := range 3 {
		wg.Go(func() {
			ref := correctedTXID
			if i == 2 {
				ref = strings.Repeat("9", 64)
			}
			results[i], reviewErrors[i] = s.CorrectCryptoClaim(ctx, senderID, orders[2].ID, ref, 1)
		})
	}
	wg.Wait()
	winningTXID := correctedTXID
	if reviewErrors[2] == nil {
		winningTXID = strings.Repeat("9", 64)
	}
	for i, err := range reviewErrors[:3] {
		if (i == 2) == (winningTXID == correctedTXID) {
			if !errors.Is(err, ErrStale) {
				t.Fatal(err)
			}
			continue
		}
		if err != nil {
			t.Fatal(err)
		}
		check(t, results[i].Attempt, 2)
	}
	err = s.ObserveCryptoEvent(ctx, testManager, SandboxChainEvent{TXID: winningTXID, Index: 0, Contract: orders[2].Contract, Beneficiary: orders[2].Destination, Amount: "12", Executed: true, Finalized: true})
	if err != nil {
		t.Fatal(err)
	}
	if _, err = s.ReviewCryptoOrder(ctx, testReviewer, orders[2].ID); !errors.Is(err, ErrStale) {
		t.Fatal(err)
	}
	for range 2 {
		res, err := s.ReviewCryptoAttempt(ctx, testReviewer, orders[2].ID, 2)
		if err != nil {
			t.Fatal(err)
		}
		check(t, res.State, "credited")
	}
	var originalReason string
	err = db.QueryRow(ctx, "SELECT reason FROM sandbox_crypto_reviews WHERE order_id=$1 AND attempt=1", orders[2].ID).Scan(&originalReason)
	if err != nil {
		t.Fatal(err)
	}
	check(t, originalReason, "unmatched_attribution")

	orphan := SandboxCryptoEventKey{TXID: txid, Index: 0}
	if err = s.OrphanCryptoEvent(ctx, testReviewer, orphan); !errors.Is(err, ErrRestricted) {
		t.Fatal(err)
	}
	for range 2 {
		if err = s.OrphanCryptoEvent(ctx, testManager, orphan); err != nil {
			t.Fatal(err)
		}
	}
	wallet, err = s.Wallet(ctx, senderID)
	if err != nil {
		t.Fatal(err)
	}
	check(t, wallet[0].Available, "262.000000")
	disputed, err := s.ReviewCryptoOrder(ctx, testReviewer, orders[0].ID)
	if err != nil {
		t.Fatal(err)
	}
	check(t, disputed.State, "disputed")
	var refs [2]string
	var reversalErrors [2]error
	for i := range refs {
		wg.Go(func() { refs[i], reversalErrors[i] = s.ReverseOrphanedCryptoCredit(ctx, testReviewer, orphan) })
	}
	wg.Wait()
	for _, err := range reversalErrors {
		if err != nil {
			t.Fatal(err)
		}
	}
	check(t, refs[0], refs[1])
	var original string
	err = db.QueryRow(ctx, `SELECT prior.reference FROM journals j JOIN journals prior ON prior.id=j.corrects
 WHERE j.reference=$1 AND j.kind='correction'`, refs[0]).Scan(&original)
	if err != nil {
		t.Fatal(err)
	}
	check(t, original, *disputed.Reference)
	reversed, err := s.ReviewCryptoOrder(ctx, testReviewer, orders[0].ID)
	if err != nil {
		t.Fatal(err)
	}
	check(t, reversed.State, "reversed")
	unrelated, err := s.ReviewCryptoOrder(ctx, testReviewer, orders[1].ID)
	if err != nil {
		t.Fatal(err)
	}
	check(t, unrelated.State, "credited")

	pre, err := s.CreateCryptoOrder(ctx, senderID, "pre-credit-reorg", "12")
	if err != nil {
		t.Fatal(err)
	}
	preTXID := strings.Repeat("3", 64)
	if _, err = s.ClaimCryptoOrder(ctx, senderID, pre.ID, preTXID); err != nil {
		t.Fatal(err)
	}
	if err = s.ObserveCryptoEvent(ctx, testManager, SandboxChainEvent{TXID: preTXID, Contract: pre.Contract, Beneficiary: pre.Destination, Amount: "12", Executed: true, Finalized: true}); err != nil {
		t.Fatal(err)
	}
	if err = s.OrphanCryptoEvent(ctx, testManager, SandboxCryptoEventKey{TXID: preTXID}); err != nil {
		t.Fatal(err)
	}
	pre, err = s.ReviewCryptoOrder(ctx, testReviewer, pre.ID)
	if err != nil {
		t.Fatal(err)
	}
	check(t, *pre.Reason, "orphaned_receipt")
	check(t, pre.Reference == nil, true)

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
