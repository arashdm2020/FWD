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
	"github.com/jackc/pgx/v5/pgxpool"
)

func TestManualRialDeposit(t *testing.T) {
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
	if _, err = admin.Exec(ctx, "CREATE SCHEMA manual_deposit_test"); err != nil {
		t.Fatal(err)
	}
	defer admin.Exec(ctx, "DROP SCHEMA manual_deposit_test CASCADE")
	cfg, err := pgxpool.ParseConfig(url)
	if err != nil {
		t.Fatal(err)
	}
	cfg.ConnConfig.RuntimeParams["search_path"] = "manual_deposit_test"
	db, err := pgxpool.NewWithConfig(ctx, cfg)
	if err != nil {
		t.Fatal(err)
	}
	defer db.Close()
	if err = migrations.Apply(ctx, db); err != nil {
		t.Fatal(err)
	}
	s := VoucherStore{Store: Store{DB: db, Scope: identity.Scope{Environment: "sandbox", Brand: "fwd"}}, Keys: NewVoucherKeys()}
	d, err := s.CreateManualDeposit(ctx, senderID, "test-order", "80000000")
	if err != nil {
		t.Fatal(err)
	}
	check(t, d.USD, "100.000000")
	if _, err = s.DecideManualDeposit(ctx, testManager, d.ID, "approve", "unauthorized approval"); !errors.Is(err, ErrRestricted) {
		t.Fatal(err)
	}
	if _, err = s.DecideManualDeposit(ctx, testReviewer, d.ID, "approve", "missing evidence"); !errors.Is(err, ErrStale) {
		t.Fatal(err)
	}
	if _, err = s.DecideManualDeposit(ctx, testManager, d.ID, "observe", "synthetic bank event"); err != nil {
		t.Fatal(err)
	}
	var approvals [2]ManualDeposit
	var approvalErrors [2]error
	var receipts sync.WaitGroup
	for i := range approvals {
		receipts.Go(func() {
			approvals[i], approvalErrors[i] = s.DecideManualDeposit(ctx, testReviewer, d.ID, "approve", "matched evidence")
		})
	}
	receipts.Wait()
	for i, settled := range approvals {
		if approvalErrors[i] != nil {
			t.Fatal(approvalErrors[i])
		}
		check(t, settled.State, "credited")
		check(t, *settled.Reference, *approvals[0].Reference)
	}
	p, err := s.ManualRialPosition(ctx, testReviewer)
	if err != nil {
		t.Fatal(err)
	}
	check(t, p.CreditedUSD, "100.000000")
	check(t, p.StressUSD, "80.000000")
	check(t, p.GapUSD, "20.000000")
	wallet, err := s.Wallet(ctx, senderID)
	if err != nil {
		t.Fatal(err)
	}
	check(t, wallet[0].Available, "350.000000")

	var candidates [2]SandboxPayout
	var reservations [2]SandboxPayout
	var reservationErrors [2]error
	var attempts sync.WaitGroup
	for i, key := range []string{"race-payout-one", "race-payout-two"} {
		candidates[i], err = s.PreviewPayout(ctx, senderID, key, "80", "SIM-RACE")
		if err != nil {
			t.Fatal(err)
		}
	}
	for i, candidate := range candidates {
		attempts.Go(func() {
			reservations[i], reservationErrors[i] = s.ProgressPayout(ctx, senderID, candidate.ID, "reserve")
		})
	}
	attempts.Wait()
	states := map[string]int{}
	for i, result := range reservations {
		if reservationErrors[i] != nil {
			t.Fatal(reservationErrors[i])
		}
		states[result.State]++
		var hasHold bool
		err = db.QueryRow(ctx, "SELECT hold_id IS NOT NULL FROM sandbox_payouts WHERE id=$1", result.ID).Scan(&hasHold)
		if err != nil {
			t.Fatal(err)
		}
		check(t, hasHold, result.State == "reserved")
		if _, err = s.ProgressPayout(ctx, senderID, result.ID, "cancel"); err != nil {
			t.Fatal(err)
		}
	}
	check(t, states["reserved"], 1)
	check(t, states["pending_liquidity"], 1)

	preview, err := s.PreviewPayout(ctx, senderID, "payout-1", "10", "SIM-BENEFICIARY")
	if err != nil {
		t.Fatal(err)
	}
	check(t, preview.Net, "9.825000")
	for _, step := range []struct{ actor, action, state string }{
		{senderID, "reserve", "reserved"}, {testManager, "dispatch", "submitting"}, {testManager, "unknown", "unknown"},
		{testReviewer, "evidence-confirmed", "confirmed"},
	} {
		result, err := s.ProgressPayout(ctx, step.actor, preview.ID, step.action)
		if err != nil {
			t.Fatal(step.action, err)
		}
		check(t, result.State, step.state)
	}
	wallet, err = s.Wallet(ctx, senderID)
	if err != nil {
		t.Fatal(err)
	}
	check(t, wallet[0].Available, "340.000000")
	var delivered int64
	if err = db.QueryRow(ctx, "SELECT delivered FROM sandbox_payout_inventory WHERE asset='SIM-USDT' AND network='TRON'").Scan(&delivered); err != nil {
		t.Fatal(err)
	}
	check(t, delivered, int64(9825000))

	draft, err := s.PreviewPayout(ctx, senderID, "pause-draft", "10", "SIM-PAUSE")
	if err != nil {
		t.Fatal(err)
	}
	stop, err := s.ChangePayoutPolicy(ctx, testManager, 1, true, "Liquidity incident")
	if err != nil {
		t.Fatal(err)
	}
	replayed, err := s.PreviewPayout(ctx, senderID, "pause-draft", "10", "SIM-PAUSE")
	if err != nil {
		t.Fatal(err)
	}
	check(t, replayed.ID, draft.ID)
	if _, err = s.PreviewPayout(ctx, senderID, "pause-draft", "11", "SIM-PAUSE"); !errors.Is(err, ErrConflict) {
		t.Fatal(err)
	}
	if _, err = s.PreviewPayout(ctx, senderID, "pause-new", "10", "SIM-PAUSE"); !errors.Is(err, ErrRestricted) {
		t.Fatal(err)
	}
	if _, err = s.ProgressPayout(ctx, senderID, draft.ID, "reserve"); !errors.Is(err, ErrRestricted) {
		t.Fatal(err)
	}
	if _, err = s.ChangePayoutPolicy(ctx, testManager, stop.Version, false, "Personal override"); !errors.Is(err, ErrRestricted) {
		t.Fatal(err)
	}
	if _, err = s.ChangePayoutPolicy(ctx, testReviewer, stop.Version, false, "Incident cleared"); err != nil {
		t.Fatal(err)
	}
	if _, err = s.ProgressPayout(ctx, senderID, draft.ID, "reserve"); !errors.Is(err, ErrStale) {
		t.Fatal(err)
	}

	if _, err = s.ReconcileSandbox(ctx, senderID); !errors.Is(err, ErrRestricted) {
		t.Fatal(err)
	}
	report, err := s.ReconcileSandbox(ctx, testReviewer)
	if err != nil {
		t.Fatal(err)
	}
	check(t, len(report.Findings), 0)
	if _, err = db.Exec(ctx, "UPDATE sandbox_payout_inventory SET delivered=delivered+1 WHERE asset='SIM-USDT' AND network='TRON'"); err != nil {
		t.Fatal(err)
	}
	for _, instant := range []string{"2026-03-31T20:59:00Z", "2026-03-31T20:59:30Z", "2026-03-31T21:00:00Z"} {
		now, err := time.Parse(time.RFC3339, instant)
		if err != nil {
			t.Fatal(err)
		}
		s.Clock = func() time.Time { return now }
		if err = s.RunDueReconciliation(ctx); err != nil {
			t.Fatal(err)
		}
	}
	var days []string
	err = db.QueryRow(ctx, `SELECT array_agg(scheduled_day::text ORDER BY scheduled_day)
 FROM sandbox_reconciliation_runs WHERE findings @> '[{"kind":"payout_inventory_drift"}]'`).Scan(&days)
	if err != nil {
		t.Fatal(err)
	}
	check(t, len(days), 2)
	check(t, days[0], "2026-03-31")
	check(t, days[1], "2026-04-01")

	now := s.now()
	s.Clock = func() time.Time { return now }
	expiring, err := s.PreviewPayout(ctx, senderID, "expiry-unstarted", "10", "SIM-EXPIRY")
	if err != nil {
		t.Fatal(err)
	}
	started, err := s.PreviewPayout(ctx, senderID, "expiry-started", "10", "SIM-DISPATCHED")
	if err != nil {
		t.Fatal(err)
	}
	for _, payout := range []SandboxPayout{expiring, started} {
		if _, err := s.ProgressPayout(ctx, senderID, payout.ID, "reserve"); err != nil {
			t.Fatal(err)
		}
	}
	if _, err = s.ProgressPayout(ctx, testManager, started.ID, "dispatch"); err != nil {
		t.Fatal(err)
	}
	now = now.Add(16 * time.Minute)
	if _, err = s.ProgressPayout(ctx, senderID, expiring.ID, "expire"); !errors.Is(err, ErrInvalid) {
		t.Fatal(err)
	}
	for range 2 {
		if err = s.RunDuePayouts(ctx); err != nil {
			t.Fatal(err)
		}
	}
	history, err := s.SandboxPayouts(ctx, senderID)
	if err != nil {
		t.Fatal(err)
	}
	statesByID := map[string]string{}
	for _, payout := range history {
		statesByID[payout.ID] = payout.State
	}
	check(t, statesByID[expiring.ID], "expired")
	check(t, statesByID[started.ID], "submitting")
	otherHistory, err := s.SandboxPayouts(ctx, recipientID)
	if err != nil {
		t.Fatal(err)
	}
	check(t, len(otherHistory), 0)
	wallet, err = s.Wallet(ctx, senderID)
	if err != nil {
		t.Fatal(err)
	}
	check(t, wallet[0].Available, "330.000000")

}
