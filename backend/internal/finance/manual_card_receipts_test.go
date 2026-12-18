package finance

import (
	"context"
	"errors"
	"os"
	"sync"
	"testing"

	"github.com/arashdm2020/FWD/backend/internal/identity"
	"github.com/arashdm2020/FWD/db/migrations"
	"github.com/jackc/pgx/v5/pgxpool"
)

func TestManualCardReceipt(t *testing.T) {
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
	if _, err = admin.Exec(ctx, "CREATE SCHEMA manual_card_test"); err != nil {
		t.Fatal(err)
	}
	defer admin.Exec(ctx, "DROP SCHEMA manual_card_test CASCADE")
	cfg, err := pgxpool.ParseConfig(url)
	if err != nil {
		t.Fatal(err)
	}
	cfg.ConnConfig.RuntimeParams["search_path"] = "manual_card_test"
	db, err := pgxpool.NewWithConfig(ctx, cfg)
	if err != nil {
		t.Fatal(err)
	}
	defer db.Close()
	if err = migrations.Apply(ctx, db); err != nil {
		t.Fatal(err)
	}
	s := VoucherStore{Store: Store{DB: db, Scope: identity.Scope{Environment: "sandbox", Brand: "fwd"}}, Keys: NewVoucherKeys()}
	const card = "0000000000000000"
	order, err := s.CreateManualCardDeposit(ctx, senderID, "manual-card-first", "80000000", card)
	if err != nil {
		t.Fatal(err)
	}
	check(t, order.Toman, "8000000.0")
	check(t, *order.Destination, card)
	retry, err := s.CreateManualCardDeposit(ctx, senderID, "manual-card-first", "80000000", "0000000000000001")
	if err != nil {
		t.Fatal(err)
	}
	check(t, retry.ID, order.ID)
	check(t, *retry.Destination, card)
	receipt := []byte{1, 2, 3} // The HTTP boundary validates the image.
	if _, err = s.DecideManualDeposit(ctx, testManager, order.ID, "observe", "Independent evidence"); !errors.Is(err, ErrInvalid) {
		t.Fatal(err)
	}
	for range 2 {
		if err = s.SubmitManualCardReceipt(ctx, senderID, order.ID, "BANK-42", "image/png", receipt); err != nil {
			t.Fatal(err)
		}
	}
	if _, _, err = s.ManualCardReceipt(ctx, recipientID, order.ID); !errors.Is(err, ErrMissing) {
		t.Fatal(err)
	}
	if _, _, err = s.ManualCardReceipt(ctx, testReviewer, order.ID); err != nil {
		t.Fatal(err)
	}
	if _, err = s.DecideManualDeposit(ctx, testReviewer, order.ID, "approve", "No bank evidence"); !errors.Is(err, ErrStale) {
		t.Fatal(err)
	}
	if err = s.MatchManualCardReceipt(ctx, testManager, order.ID, "BANK-42", "80000001", card, "Bank statement"); !errors.Is(err, ErrConflict) {
		t.Fatal(err)
	}
	other, err := s.CreateManualCardDeposit(ctx, recipientID, "manual-card-copy", "80000000", card)
	if err != nil {
		t.Fatal(err)
	}
	if err = s.SubmitManualCardReceipt(ctx, recipientID, other.ID, "bank-42", "image/png", receipt); err != nil {
		t.Fatal(err)
	}
	var matches [2]error
	var wg sync.WaitGroup
	for i, id := range []string{order.ID, other.ID} {
		wg.Go(func() {
			matches[i] = s.MatchManualCardReceipt(ctx, testManager, id, "BANK-42", "80000000", card, "Independent bank statement")
		})
	}
	wg.Wait()
	winner, loser := order.ID, other.ID
	if matches[1] == nil {
		winner, loser = other.ID, order.ID
	}
	if (matches[0] == nil) == (matches[1] == nil) {
		t.Fatalf("expected one allocation: %v", matches)
	}
	for _, err := range matches {
		if err != nil && !errors.Is(err, ErrConflict) {
			t.Fatal(err)
		}
	}
	if err = s.MatchManualCardReceipt(ctx, testManager, winner, "BANK-42", "80000000", card, "Replay"); err != nil {
		t.Fatal(err)
	}
	var decisions [2]ManualDeposit
	var approvalErrors [2]error
	for i := range decisions {
		wg.Go(func() {
			decisions[i], approvalErrors[i] = s.DecideManualDeposit(ctx, testReviewer, winner, "approve", "Compared receipt to bank statement")
		})
	}
	wg.Wait()
	for _, err := range approvalErrors {
		if err != nil {
			t.Fatal(err)
		}
	}
	check(t, decisions[0].State, "credited")
	check(t, *decisions[0].Reference, *decisions[1].Reference)
	rejected, err := s.DecideManualDeposit(ctx, testReviewer, loser, "reject", "Receipt already allocated")
	if err != nil {
		t.Fatal(err)
	}
	check(t, rejected.State, "rejected")
	var credits int
	err = db.QueryRow(ctx, `SELECT count(*) FROM financial_outbox WHERE event_type='deposit.credited'`).Scan(&credits)
	if err != nil {
		t.Fatal(err)
	}
	check(t, credits, 1)
}
