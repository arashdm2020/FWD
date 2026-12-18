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

	// A competing hold leaves only USD 5 of the USD 12 exposure available.
	recipientWallet, err := s.Wallet(ctx, recipientID)
	if err != nil {
		t.Fatal(err)
	}
	available, err := parseAmount(recipientWallet[0].Available)
	if err != nil {
		t.Fatal(err)
	}
	tx, err := s.begin(ctx)
	if err != nil {
		t.Fatal(err)
	}
	competing, err := s.reserveInTx(ctx, tx, recipientID, "USD", available-5*units, nil)
	if err != nil {
		t.Fatal(err)
	}
	if err = tx.Commit(ctx); err != nil {
		t.Fatal(err)
	}
	partial := SandboxCryptoEventKey{TXID: txid, Index: 1}
	if err = s.OrphanCryptoEvent(ctx, testManager, partial); err != nil {
		t.Fatal(err)
	}
	disputed, err = s.ReviewCryptoOrder(ctx, testReviewer, orders[1].ID)
	if err != nil {
		t.Fatal(err)
	}
	check(t, *disputed.RecoveryShortfall, "7.000000")
	if _, err = s.ReverseOrphanedCryptoCredit(ctx, testReviewer, partial); !errors.Is(err, ErrFunds) {
		t.Fatal(err)
	}
	if err = s.FundCryptoRecovery(ctx, senderID, partial, "7"); !errors.Is(err, ErrMissing) {
		t.Fatal(err)
	}
	if err = s.FundCryptoRecovery(ctx, recipientID, partial, "7"); !errors.Is(err, ErrFunds) {
		t.Fatal(err)
	}
	if _, err = s.resolveHold(ctx, recipientID, competing, ""); err != nil {
		t.Fatal(err)
	}
	if err = s.FundCryptoRecovery(ctx, recipientID, partial, "6"); !errors.Is(err, ErrConflict) {
		t.Fatal(err)
	}
	for range 2 {
		if err = s.FundCryptoRecovery(ctx, recipientID, partial, "7"); err != nil {
			t.Fatal(err)
		}
	}
	if _, err = s.ReverseOrphanedCryptoCredit(ctx, testReviewer, partial); err != nil {
		t.Fatal(err)
	}

	// Reinstatement after reversal compensates that reversal once.
	for range 2 {
		if err = s.ObserveCryptoReinclusion(ctx, testManager, partial, "SIM-REINCLUDED-1"); err != nil {
			t.Fatal(err)
		}
	}
	refs = [2]string{}
	for i := range refs {
		wg.Go(func() {
			ref, err := s.ReviewCryptoReinclusion(ctx, testReviewer, partial)
			reversalErrors[i] = err
			if ref != nil {
				refs[i] = *ref
			}
		})
	}
	wg.Wait()
	for _, err := range reversalErrors {
		if err != nil {
			t.Fatal(err)
		}
	}
	check(t, refs[0], refs[1])
	check(t, refs[0] != "", true)
	restored, err := s.ReviewCryptoOrder(ctx, testReviewer, orders[1].ID)
	if err != nil {
		t.Fatal(err)
	}
	check(t, restored.State, "credited")
	check(t, *restored.Reference, refs[0])
	recipientWallet, err = s.Wallet(ctx, recipientID)
	if err != nil {
		t.Fatal(err)
	}
	check(t, recipientWallet[0].Available, decimal(available))

	// Cycle 1 is closed. Delayed retries must resolve to cycle 1 while
	// concurrent observations for cycle 2 open exactly one new exposure.
	second := partial
	second.Cycle = 2
	firstRestoration := refs[0]
	var orphanErrors [2]error
	for i := range orphanErrors {
		wg.Go(func() { orphanErrors[i] = s.OrphanCryptoEvent(ctx, testManager, second) })
	}
	wg.Wait()
	for _, err := range orphanErrors {
		if err != nil {
			t.Fatal(err)
		}
	}
	if err = s.OrphanCryptoEvent(ctx, testManager, partial); err != nil {
		t.Fatal(err)
	}
	oldRef, err := s.ReviewCryptoReinclusion(ctx, testReviewer, partial)
	if err != nil {
		t.Fatal(err)
	}
	check(t, *oldRef, firstRestoration)
	recipientWallet, err = s.Wallet(ctx, recipientID)
	if err != nil {
		t.Fatal(err)
	}
	check(t, recipientWallet[0].Available, decimal(available-12*units))
	secondReversal, err := s.ReverseOrphanedCryptoCredit(ctx, testReviewer, second)
	if err != nil {
		t.Fatal(err)
	}
	if again, err := s.ReverseOrphanedCryptoCredit(ctx, testReviewer, second); err != nil || again != secondReversal {
		t.Fatalf("second reversal replay: %s %v", again, err)
	}
	for range 2 {
		if err = s.ObserveCryptoReinclusion(ctx, testManager, second, "SIM-REINCLUDED-SECOND-CYCLE"); err != nil {
			t.Fatal(err)
		}
	}
	secondRestoration, err := s.ReviewCryptoReinclusion(ctx, testReviewer, second)
	if err != nil {
		t.Fatal(err)
	}
	if again, err := s.ReviewCryptoReinclusion(ctx, testReviewer, second); err != nil || *again != *secondRestoration {
		t.Fatalf("second reinstatement replay: %v %v", again, err)
	}
	for child, parent := range map[string]string{secondReversal: firstRestoration, *secondRestoration: secondReversal} {
		var actual string
		err = db.QueryRow(ctx, `SELECT p.reference FROM journals j JOIN journals p ON p.id=j.corrects WHERE j.reference=$1`, child).Scan(&actual)
		if err != nil {
			t.Fatal(err)
		}
		check(t, actual, parent)
	}
	var cycles, reversals, reinstatements, notices int
	err = db.QueryRow(ctx, `SELECT
 (SELECT count(*) FROM sandbox_chain_orphans WHERE txid=$1 AND event_index=1),
 (SELECT count(*) FROM sandbox_chain_reversals WHERE txid=$1 AND event_index=1),
 (SELECT count(*) FROM sandbox_chain_reinstatements WHERE txid=$1 AND event_index=1),
 (SELECT count(*) FROM financial_outbox f JOIN journals j ON j.id=f.journal_id WHERE j.reference IN ($2,$3) AND event_type IN ('deposit.reinstated','deposit.reversed'))`, txid, secondReversal, *secondRestoration).Scan(&cycles, &reversals, &reinstatements, &notices)
	if err != nil {
		t.Fatal(err)
	}
	check(t, cycles, 2)
	check(t, reversals, 2)
	check(t, reinstatements, 2)
	check(t, notices, 2)
	recipientWallet, err = s.Wallet(ctx, recipientID)
	if err != nil {
		t.Fatal(err)
	}
	check(t, recipientWallet[0].Available, decimal(available))
	restored, err = s.ReviewCryptoOrder(ctx, testReviewer, orders[1].ID)
	if err != nil {
		t.Fatal(err)
	}
	check(t, *restored.Reference, *secondRestoration)

	// Competing reservations cannot spend the same exposure. Whichever
	// transaction wins, re-inclusion only releases this cycle's hold.
	third := second
	third.Cycle++
	var payoutHold string
	var payoutErr, orphanErr error
	wg.Go(func() {
		tx, err := s.begin(ctx)
		if err != nil {
			payoutErr = err
			return
		}
		defer tx.Rollback(ctx)
		payoutHold, payoutErr = s.reserveInTx(ctx, tx, recipientID, "USD", available-5*units, nil)
		if payoutErr == nil {
			payoutErr = tx.Commit(ctx)
		}
	})
	wg.Go(func() { orphanErr = s.OrphanCryptoEvent(ctx, testManager, third) })
	wg.Wait()
	if orphanErr != nil {
		t.Fatal(orphanErr)
	}
	if payoutErr != nil && !errors.Is(payoutErr, ErrFunds) {
		t.Fatal(payoutErr)
	}
	disputed, err = s.ReviewCryptoOrder(ctx, testReviewer, orders[1].ID)
	if err != nil {
		t.Fatal(err)
	}
	check(t, *disputed.RecoveryCycle, int32(3))
	expectedShortfall := "0.000000"
	if payoutErr == nil {
		expectedShortfall = "7.000000"
	}
	check(t, *disputed.RecoveryShortfall, expectedShortfall)
	if err = s.ObserveCryptoReinclusion(ctx, testManager, third, "SIM-REINCLUDED-THIRD-CYCLE"); err != nil {
		t.Fatal(err)
	}
	if ref, err := s.ReviewCryptoReinclusion(ctx, testReviewer, third); err != nil || ref != nil {
		t.Fatalf("expected release without posting, got %v %v", ref, err)
	}
	if payoutErr == nil {
		if _, err = s.resolveHold(ctx, recipientID, payoutHold, ""); err != nil {
			t.Fatal(err)
		}
	}
	recipientWallet, err = s.Wallet(ctx, recipientID)
	if err != nil {
		t.Fatal(err)
	}
	check(t, recipientWallet[0].Available, decimal(available))
	restored, err = s.ReviewCryptoOrder(ctx, testReviewer, orders[1].ID)
	if err != nil {
		t.Fatal(err)
	}
	check(t, *restored.Reference, *secondRestoration)

	// Re-inclusion before reversal releases the receipt hold without posting a second credit.
	beforeReversal := SandboxCryptoEventKey{TXID: winningTXID}
	if err = s.OrphanCryptoEvent(ctx, testManager, beforeReversal); err != nil {
		t.Fatal(err)
	}
	if err = s.ObserveCryptoReinclusion(ctx, testManager, beforeReversal, "SIM-REINCLUDED-2"); err != nil {
		t.Fatal(err)
	}
	if _, err = s.ReverseOrphanedCryptoCredit(ctx, testReviewer, beforeReversal); !errors.Is(err, ErrConflict) {
		t.Fatal(err)
	}
	ref, err := s.ReviewCryptoReinclusion(ctx, testReviewer, beforeReversal)
	if err != nil || ref != nil {
		t.Fatalf("expected release without posting, got %v %v", ref, err)
	}

	// A pre-credit claim may be corrected to the same TXID after the reinstatement is reviewed.
	preKey := SandboxCryptoEventKey{TXID: preTXID}
	if err = s.ObserveCryptoReinclusion(ctx, testManager, preKey, "SIM-REINCLUDED-3"); err != nil {
		t.Fatal(err)
	}
	if _, err = s.ReviewCryptoReinclusion(ctx, testReviewer, preKey); err != nil {
		t.Fatal(err)
	}
	if _, err = s.CorrectCryptoClaim(ctx, senderID, pre.ID, preTXID, 1); err != nil {
		t.Fatal(err)
	}
	pre, err = s.ReviewCryptoAttempt(ctx, testReviewer, pre.ID, 2)
	if err != nil {
		t.Fatal(err)
	}
	check(t, pre.State, "credited")

	// Capture a separate spend so the reorganization cannot recover funds
	// already removed from the wallet.
	spentOrder, err := s.CreateCryptoOrder(ctx, senderID, "spent-reorg", "12")
	if err != nil {
		t.Fatal(err)
	}
	spentKey := SandboxCryptoEventKey{TXID: strings.Repeat("4", 64)}
	if _, err = s.ClaimCryptoOrder(ctx, senderID, spentOrder.ID, spentKey.TXID); err != nil {
		t.Fatal(err)
	}
	if err = s.ObserveCryptoEvent(ctx, testManager, SandboxChainEvent{TXID: spentKey.TXID, Contract: spentOrder.Contract, Beneficiary: spentOrder.Destination, Amount: "12", Executed: true, Finalized: true}); err != nil {
		t.Fatal(err)
	}
	if _, err = s.ReviewCryptoOrder(ctx, testReviewer, spentOrder.ID); err != nil {
		t.Fatal(err)
	}
	wallet, err = s.Wallet(ctx, senderID)
	if err != nil {
		t.Fatal(err)
	}
	spendable, err := parseAmount(wallet[0].Available)
	if err != nil {
		t.Fatal(err)
	}
	tx, err = s.begin(ctx)
	if err != nil {
		t.Fatal(err)
	}
	spend, err := s.reserveInTx(ctx, tx, senderID, "USD", spendable-3*units, nil)
	if err != nil {
		t.Fatal(err)
	}
	var funding string
	err = tx.QueryRow(ctx, `SELECT id::text FROM ledger_accounts WHERE (environment,brand_id,purpose,currency)=($1,$2,'funding','USD')`, s.Environment, s.Brand).Scan(&funding)
	if err != nil {
		t.Fatal(err)
	}
	if _, err = s.resolveHoldInTx(ctx, tx, senderID, spend, funding); err != nil {
		t.Fatal(err)
	}
	if err = tx.Commit(ctx); err != nil {
		t.Fatal(err)
	}
	if err = s.OrphanCryptoEvent(ctx, testManager, spentKey); err != nil {
		t.Fatal(err)
	}
	disputed, err = s.ReviewCryptoOrder(ctx, testReviewer, spentOrder.ID)
	if err != nil {
		t.Fatal(err)
	}
	check(t, *disputed.RecoveryShortfall, "9.000000")
	if _, err = s.ReverseOrphanedCryptoCredit(ctx, testReviewer, spentKey); !errors.Is(err, ErrFunds) {
		t.Fatal(err)
	}
	wallet, err = s.Wallet(ctx, senderID)
	if err != nil {
		t.Fatal(err)
	}
	check(t, wallet[0].Available, "0.000000")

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
