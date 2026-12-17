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

func TestVoucherVectors(t *testing.T) {
	policy := voucherPolicy{Promo: true, SplitBPS: 100, EURNum: 9, EURDen: 10}
	fee, _ := transferFee(100010000, "standard", "USD", policy, true)
	check(t, fee, int64(30100))
	fee, _ = transferFee(100*units, "vip", "USD", policy, true)
	check(t, fee, int64(3000))
	fee, _ = transferFee(90*units, "standard", "EUR", policy, true)
	check(t, fee, int64(27000))
	fee, _ = transferFee(5*units, "vip", "USD", policy, false)
	check(t, fee, int64(50000))
	fee, _ = transferFee(5*units, "vip", "EUR", policy, false)
	check(t, fee, int64(45000))
	parts, fee, err := splitAmounts(100*units, 0, 100, []int{70, 30})
	if err != nil {
		t.Fatal(err)
	}
	check(t, fee, int64(units))
	check(t, parts[0], int64(69300000))
	check(t, parts[1], int64(29700000))
	for _, kind := range []string{"standard", "vip"} {
		if !codePattern.MatchString(voucherCode(kind)) {
			t.Fatal("voucher shape")
		}
	}
}

func TestVoucherLifecycle(t *testing.T) {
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
	if _, err = admin.Exec(ctx, "CREATE SCHEMA voucher_test"); err != nil {
		t.Fatal(err)
	}
	defer admin.Exec(context.Background(), "DROP SCHEMA voucher_test CASCADE")
	cfg, err := pgxpool.ParseConfig(url)
	if err != nil {
		t.Fatal(err)
	}
	cfg.ConnConfig.RuntimeParams["search_path"] = "voucher_test"
	db, err := pgxpool.NewWithConfig(ctx, cfg)
	if err != nil {
		t.Fatal(err)
	}
	defer db.Close()
	if err = migrations.Apply(ctx, db); err != nil {
		t.Fatal(err)
	}
	now := time.Now().UTC()
	scope := identity.Scope{Environment: "sandbox", Brand: "fwd"}
	keysPath := t.TempDir() + "/sandbox.key"
	keys, err := LoadSandboxVoucherKeys(keysPath)
	if err != nil {
		t.Fatal(err)
	}
	s := VoucherStore{Store: Store{DB: db, Scope: scope}, Keys: keys, Clock: func() time.Time { return now }}
	sessions := identity.Store{DB: db, Scope: scope}
	senderSession, err := sessions.SignInFixture(ctx, "sandbox-web")
	if err != nil {
		t.Fatal(err)
	}
	recipientSession, err := sessions.SignInFixture(ctx, "sandbox-recipient")
	if err != nil {
		t.Fatal(err)
	}
	command := func(actor, session, key string, c VoucherCommand) VoucherResult {
		t.Helper()
		r, err := s.Command(ctx, actor, session, key, c)
		if err != nil {
			t.Fatalf("%s: %v", c.Action, err)
		}
		return r
	}
	exec := func(sql string, args ...any) {
		t.Helper()
		if _, err := db.Exec(ctx, sql, args...); err != nil {
			t.Fatal(err)
		}
	}
	exec("UPDATE wallets SET verified=true WHERE user_id=$1", senderID)
	issue := func(key, amount string) VoucherResult {
		t.Helper()
		return command(senderID, senderSession, key, VoucherCommand{Action: "issue", Kind: "standard", Amount: amount, Currency: "USD"})
	}
	issueInput := VoucherCommand{Action: "issue", Kind: "standard", Amount: "100", Currency: "USD"}
	initial := issue("root", "100")
	check(t, command(senderID, senderSession, "root", issueInput).VoucherID, initial.VoucherID)
	if _, err = s.Reveal(ctx, senderID, senderSession, initial.VoucherID); !errors.Is(err, ErrStepUp) {
		t.Fatal(err)
	}
	if err = s.StepUp(ctx, senderID, senderSession, true); err != nil {
		t.Fatal(err)
	}
	code, err := s.Reveal(ctx, senderID, senderSession, initial.VoucherID)
	if err != nil || !codePattern.MatchString(code) {
		t.Fatal("reveal failed", err)
	}
	s.Keys, err = LoadSandboxVoucherKeys(keysPath)
	if err != nil {
		t.Fatal(err)
	}
	same, err := s.Reveal(ctx, senderID, senderSession, initial.VoucherID)
	if err != nil || same != code {
		t.Fatal("reveal after key reload failed", err)
	}
	if _, err = s.Command(ctx, senderID, senderSession, "fail-split", VoucherCommand{Action: "split", VoucherID: initial.VoucherID, Weights: []int{99, 1}}); !errors.Is(err, ErrInvalid) {
		t.Fatal(err)
	}
	split := command(senderID, senderSession, "split", VoucherCommand{Action: "split", VoucherID: initial.VoucherID, Weights: []int{70, 30}})
	check(t, split.Fee, "1.000000")
	check(t, len(split.Children), 2)
	if _, err = s.Reveal(ctx, senderID, senderSession, initial.VoucherID); !errors.Is(err, ErrMissing) {
		t.Fatal(err)
	}

	claimCode, err := s.Reveal(ctx, senderID, senderSession, split.Children[0])
	if err != nil {
		t.Fatal(err)
	}
	claim := command(recipientID, recipientSession, "claim", VoucherCommand{Action: "claim", Code: claimCode})
	if _, err = s.Command(ctx, recipientID, recipientSession, "claim-self", VoucherCommand{Action: "redeem", VoucherID: split.Children[0]}); !errors.Is(err, ErrMissing) {
		t.Fatal(err)
	}

	sibling := issue("race-root", "50")
	claimPreview, err := s.PreviewVoucher(ctx, senderID, VoucherPreviewInput{VoucherID: split.Children[0], ClaimID: claim.RelatedID})
	if err != nil {
		t.Fatal(err)
	}
	otherPreview, err := s.PreviewVoucher(ctx, senderID, VoucherPreviewInput{VoucherID: sibling.VoucherID, Recipient: recipientID})
	if err != nil {
		t.Fatal(err)
	}
	check(t, claimPreview.First, true)
	check(t, otherPreview.First, true)

	var wg sync.WaitGroup
	start := make(chan struct{})
	quotes := []VoucherPreview{claimPreview, otherPreview}
	results := make([]VoucherResult, 2)
	failures := make([]error, 2)
	for i, quote := range quotes {
		wg.Add(1)
		go func() {
			defer wg.Done()
			<-start
			results[i], failures[i] = s.Command(ctx, senderID, senderSession, "first-"+quote.ID, VoucherCommand{Action: "send", RelatedID: quote.ID})
		}()
	}
	close(start)
	wg.Wait()
	winner := 0
	if failures[0] != nil {
		winner = 1
	}
	if failures[winner] != nil || !errors.Is(failures[1-winner], ErrStale) {
		t.Fatal(failures)
	}
	replay := command(senderID, senderSession, "first-"+quotes[winner].ID, VoucherCommand{Action: "send", RelatedID: quotes[winner].ID})
	check(t, replay.Reference, results[winner].Reference)
	if _, err = s.Reveal(ctx, senderID, senderSession, replay.VoucherID); !errors.Is(err, ErrMissing) {
		t.Fatal(err)
	}
	if err = s.StepUp(ctx, recipientID, recipientSession, true); err != nil {
		t.Fatal(err)
	}
	if _, err = s.Reveal(ctx, recipientID, recipientSession, replay.RelatedID); err != nil {
		t.Fatal(err)
	}
	if _, err = s.Command(ctx, recipientID, recipientSession, "cancel-incoming", VoucherCommand{Action: "cancel", VoucherID: replay.RelatedID}); !errors.Is(err, ErrRestricted) {
		t.Fatal(err)
	}

	held := issue("offer-root", "10")
	q, err := s.PreviewVoucher(ctx, senderID, VoucherPreviewInput{VoucherID: held.VoucherID, Recipient: recipientID, Source: "wallet"})
	if err != nil {
		t.Fatal(err)
	}
	offer := command(senderID, senderSession, "offer", VoucherCommand{Action: "offer", RelatedID: q.ID})
	if _, err = s.Command(ctx, senderID, senderSession, "held-redeem", VoucherCommand{Action: "redeem", VoucherID: held.VoucherID}); !errors.Is(err, ErrRestricted) {
		t.Fatal(err)
	}
	out := command(recipientID, recipientSession, "accept", VoucherCommand{Action: "accept", RelatedID: offer.RelatedID})
	check(t, out.Net, "10.000000")
	redeemed := command(recipientID, recipientSession, "convert", VoucherCommand{Action: "redeem", VoucherID: out.RelatedID})
	check(t, redeemed.Fee, "0.010000")

	competed := issue("competed", "12")
	start = make(chan struct{})
	for i, action := range []string{"redeem", "cancel"} {
		wg.Add(1)
		go func() {
			defer wg.Done()
			<-start
			_, failures[i] = s.Command(ctx, senderID, senderSession, "race-"+action, VoucherCommand{Action: action, VoucherID: competed.VoucherID})
		}()
	}
	close(start)
	wg.Wait()
	if failures[0] == nil && !errors.Is(failures[1], ErrConsumed) ||
		failures[1] == nil && !errors.Is(failures[0], ErrConsumed) ||
		failures[0] != nil && failures[1] != nil {
		t.Fatal(failures)
	}

	expires := issue("expires", "20")
	secondExpiry := issue("unclaimed", "20")
	thirdExpiry := issue("boundary", "20")
	exec("INSERT INTO sandbox_finance_reviewers VALUES ('sandbox','fwd',$1)", recipientID)
	if err = s.ReviewVoucher(ctx, recipientID, expires.VoucherID, "review1", "Synthetic dispute", true); err != nil {
		t.Fatal(err)
	}
	now = now.AddDate(0, 0, 30)
	if _, err = s.Command(ctx, senderID, senderSession, "late-redeem", VoucherCommand{Action: "redeem", VoucherID: expires.VoucherID}); !errors.Is(err, ErrConsumed) {
		t.Fatal(err)
	}
	refund := command(senderID, senderSession, "request-refund", VoucherCommand{Action: "refund", VoucherID: expires.VoucherID})
	check(t, refund.Status, "pending_review")
	now = now.Add(168*time.Hour - time.Second)
	check(t, command(senderID, senderSession, "last-second", VoucherCommand{Action: "refund", VoucherID: thirdExpiry.VoucherID}).Status, "refunded")
	now = now.Add(time.Second)
	if _, err = s.Command(ctx, senderID, senderSession, "past-deadline", VoucherCommand{Action: "refund", VoucherID: secondExpiry.VoucherID}); !errors.Is(err, ErrWindow) {
		t.Fatal(err)
	}
	if err = s.ReviewVoucher(ctx, recipientID, expires.VoucherID, "review2", "Synthetic dispute cleared", false); err != nil {
		t.Fatal(err)
	}
	if err = s.RunDue(ctx); err != nil {
		t.Fatal(err)
	}
	if err = s.RunDue(ctx); err != nil {
		t.Fatal(err)
	}
	var expiredState string
	if err = db.QueryRow(ctx, "SELECT state FROM vouchers WHERE id=$1", expires.VoucherID).Scan(&expiredState); err != nil {
		t.Fatal(err)
	}
	check(t, expiredState, "refunded")
	rows, err := s.History(ctx, senderID, refund.Reference)
	if err != nil || len(rows) != 1 {
		t.Fatal(err)
	}
	foreign := s
	foreign.Brand = "foreign"
	rows, err = foreign.History(ctx, senderID, refund.Reference)
	if err != nil || len(rows) != 0 {
		t.Fatal(err)
	}
	var balanced bool
	err = db.QueryRow(ctx, `SELECT NOT EXISTS (SELECT 1 FROM ledger_accounts a WHERE a.purpose='voucher' AND a.balance<>
        (SELECT coalesce(sum(amount),0) FROM vouchers v WHERE (v.environment,v.brand_id,v.currency)=(a.environment,a.brand_id,a.currency)
        AND v.state IN ('active','expired','unclaimed')))`).Scan(&balanced)
	if err != nil || !balanced {
		t.Fatal("liability reconciliation failed", err)
	}

	evidence := TurnoverEvidence{Operation: "qualified-event", Actor: senderID, Lineage: "reviewed-lineage", USD: 10000 * units, SettledAt: now, IndependentlyVerified: true}
	if err = s.RecordTurnover(ctx, evidence); err != nil {
		t.Fatal(err)
	}
	if err = s.RecordTurnover(ctx, evidence); err != nil {
		t.Fatal(err)
	}
	membership, err := s.VIP(ctx, senderID)
	if err != nil {
		t.Fatal(err)
	}
	check(t, membership.Tier, "vip")
	if err = s.GrantVIP(ctx, recipientID, senderID, "admin-grant", "Approved synthetic grant", now.Add(time.Hour)); err != nil {
		t.Fatal(err)
	}
	if err = s.ReverseTurnover(ctx, evidence.Operation, "linked-reversal", 100*units); err != nil {
		t.Fatal(err)
	}
	membership, err = s.VIP(ctx, senderID)
	if err != nil {
		t.Fatal(err)
	}
	check(t, membership.Tier, "vip")
	now = now.Add(time.Hour)
	membership, err = s.VIP(ctx, senderID)
	if err != nil {
		t.Fatal(err)
	}
	check(t, membership.Tier, "standard")
}
