package finance

import (
	"context"
	"errors"
	"os"
	"testing"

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
	for range 2 {
		settled, err := s.DecideManualDeposit(ctx, testReviewer, d.ID, "approve", "matched evidence")
		if err != nil {
			t.Fatal(err)
		}
		check(t, settled.State, "credited")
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
}
