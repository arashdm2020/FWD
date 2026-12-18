package finance

import (
	"context"
	"encoding/json"
	"errors"
	"os"
	"sync"
	"testing"
	"time"

	"github.com/arashdm2020/FWD/backend/internal/identity"
	"github.com/arashdm2020/FWD/db/migrations"
	"github.com/jackc/pgx/v5/pgxpool"
)

const testStudio = "181cb738-4408-4310-b3f9-01e748df61dc"
const testManager = "046a7ac5-3777-4d2d-8e58-1fc1cb0e03f6"
const testReviewer = "046a7ac5-3777-4d2d-8e58-1fc1cb0e03f7"

func TestMerchantSandbox(t *testing.T) {
	url := os.Getenv("FWD_TEST_DATABASE_URL")
	if url == "" {
		t.Skip("FWD_TEST_DATABASE_URL is required")
	}
	ctx, cancel := context.WithTimeout(context.Background(), 45*time.Second)
	defer cancel()
	admin, err := pgxpool.New(ctx, url)
	if err != nil {
		t.Fatal(err)
	}
	defer admin.Close()
	if _, err = admin.Exec(ctx, "CREATE SCHEMA merchant_test"); err != nil {
		t.Fatal(err)
	}
	defer admin.Exec(context.Background(), "DROP SCHEMA merchant_test CASCADE")
	cfg, err := pgxpool.ParseConfig(url)
	if err != nil {
		t.Fatal(err)
	}
	cfg.ConnConfig.RuntimeParams["search_path"] = "merchant_test"
	db, err := pgxpool.NewWithConfig(ctx, cfg)
	if err != nil {
		t.Fatal(err)
	}
	defer db.Close()
	if err = migrations.Apply(ctx, db); err != nil {
		t.Fatal(err)
	}
	now := time.Now().UTC().Truncate(time.Microsecond)
	scope := identity.Scope{Environment: "sandbox", Brand: "fwd"}
	s := MerchantStore{VoucherStore{Store: Store{DB: db, Scope: scope}, Keys: NewVoucherKeys(), Clock: func() time.Time { return now }}}
	identities := identity.Store{DB: db, Scope: scope}
	senderCookie, err := identities.SignInFixture(ctx, "sandbox-web")
	if err != nil {
		t.Fatal(err)
	}
	recipientCookie, err := identities.SignInFixture(ctx, "sandbox-recipient")
	if err != nil {
		t.Fatal(err)
	}
	principal := func(actor, service string) MerchantPrincipal {
		t.Helper()
		p, err := s.BrowserPrincipal(ctx, actor, service)
		if err != nil {
			t.Fatal(err)
		}
		return p
	}
	manager, studio := principal(testManager, MerchantDemoService), principal(testManager, testStudio)
	reviewer := principal(testReviewer, MerchantDemoService)
	observer := principal(testReviewer, testStudio)
	if _, err = s.BrowserPrincipal(ctx, recipientID, MerchantDemoService); !errors.Is(err, ErrMerchantScope) {
		t.Fatal(err)
	}
	credential, err := s.ChangeCredential(ctx, manager, "issue", "", "integration", []string{"read", "orders", "redeem", "withdraw", "batch", "refund"})
	if err != nil {
		t.Fatal(err)
	}
	integration, err := s.Authenticate(ctx, credential.Secret)
	if err != nil {
		t.Fatal(err)
	}
	check(t, integration.Service, MerchantDemoService)
	if _, err = s.ChangeCredential(ctx, studio, "rotate", credential.ID, "", nil); !errors.Is(err, ErrMissing) {
		t.Fatal(err)
	}
	if _, err = s.ChangeCredential(ctx, observer, "issue", "", "forbidden", []string{"read"}); !errors.Is(err, ErrMerchantScope) {
		t.Fatal(err)
	}

	voucher := func(actor, session, key string, c VoucherCommand) VoucherResult {
		t.Helper()
		result, err := s.Command(ctx, actor, session, key, c)
		if err != nil {
			t.Fatalf("voucher %s: %v", c.Action, err)
		}
		return result
	}
	secret := func(actor, session, id string) string {
		t.Helper()
		if err := s.StepUp(ctx, actor, session, true); err != nil {
			t.Fatal(err)
		}
		code, err := s.Reveal(ctx, actor, session, id)
		if err != nil {
			t.Fatal(err)
		}
		return code
	}
	command := func(p MerchantPrincipal, route, key string, c MerchantCommand) MerchantResult {
		t.Helper()
		if c.OperationID == "" {
			c.OperationID = key
		}
		result, err := s.CommandMerchant(ctx, p, route, key, c)
		if err != nil {
			t.Fatalf("merchant %s:%s: %v", route, key, err)
		}
		return result
	}
	order := func(p MerchantPrincipal, key, amount string) MerchantResult {
		t.Helper()
		return command(p, "orders", key, MerchantCommand{OrderKey: key, Amount: amount, Currency: "USD"})
	}
	checkout := func(actor, session, voucherID, orderID string) (CheckoutTerms, string) {
		t.Helper()
		q, err := s.CheckoutPreview(ctx, actor, orderID, secret(actor, session, voucherID))
		if err != nil {
			t.Fatal(err)
		}
		auth, err := s.ConfirmCheckout(ctx, actor, orderID, q.QuoteID)
		if err != nil {
			t.Fatal(err)
		}
		return q, auth.QuoteID
	}
	statement := func(p MerchantPrincipal) TreasuryStatement {
		t.Helper()
		rows, err := s.Treasury(ctx, p)
		if err != nil || len(rows) != 2 {
			t.Fatalf("treasury %v %+v", err, rows)
		}
		return rows[0]
	}
	wallet := func(actor string) string {
		t.Helper()
		balances, err := s.Wallet(ctx, actor)
		if err != nil || len(balances) != 2 {
			t.Fatalf("wallet: %v", err)
		}
		return balances[0].Available
	}

	original := voucher(senderID, senderCookie, "issue-100", VoucherCommand{Action: "issue", Amount: "100", Currency: "USD", Kind: "standard"})
	made := order(integration, "books-37", "37")
	if _, err = s.CommandMerchant(ctx, integration, "orders", "different-key", MerchantCommand{OperationID: "different-order", OrderKey: "books-37", Amount: "38", Currency: "USD"}); !errors.Is(err, ErrConflict) {
		t.Fatal(err)
	}
	q, auth := checkout(senderID, senderCookie, original.VoucherID, made.OrderID)
	check(t, q.Change, "63.000000")
	check(t, q.ChangeRoute, "voucher")
	if _, err = s.Authorization(ctx, studio, made.OrderID); !errors.Is(err, ErrMissing) {
		t.Fatal(err)
	}
	posted := command(integration, "redemptions", "capture-37", MerchantCommand{OrderID: made.OrderID, AuthorizationID: auth})
	check(t, posted.Net, "36.445000")
	check(t, posted.Fee, "0.555000")
	check(t, command(integration, "redemptions", "capture-37", MerchantCommand{OrderID: made.OrderID, AuthorizationID: auth}).Reference, posted.Reference)
	if _, err = s.CommandMerchant(ctx, integration, "redemptions", "capture-37", MerchantCommand{OperationID: "capture-37", OrderID: made.OrderID, AuthorizationID: "181cb738-4408-4310-b3f9-01e748df61dc"}); !errors.Is(err, ErrConflict) {
		t.Fatal(err)
	}
	if _, err = s.CommandMerchant(ctx, integration, "redemptions", "capture-again", MerchantCommand{OperationID: "capture-again", OrderID: made.OrderID, AuthorizationID: auth}); !errors.Is(err, ErrStale) {
		t.Fatal(err)
	}
	if _, err = s.Transaction(ctx, studio, posted.Reference); !errors.Is(err, ErrMissing) {
		t.Fatal(err)
	}

	private, err := s.Checkout(ctx, senderID, made.OrderID)
	if err != nil || private.ReplacementID == "" {
		t.Fatal(private, err)
	}
	foreign, err := s.Checkout(ctx, recipientID, made.OrderID)
	if err != nil || foreign.ReplacementID != "" || foreign.Change != "" {
		t.Fatal(foreign, err)
	}
	before := wallet(senderID)
	pending := command(integration, "refunds", "refund-37", MerchantCommand{OrderID: made.OrderID, Amount: "37", Currency: "USD"})
	check(t, pending.State, "pending_funds")
	check(t, pending.Reserved, "36.445000")
	check(t, pending.Missing, "0.555000")
	if _, err = s.PreviewExit(ctx, integration, "withdrawals", "USD", "1", ""); !errors.Is(err, ErrOutflowBlocked) {
		t.Fatal(err)
	}
	if _, err = s.CommandMerchant(ctx, integration, "refunds", "over-refund", MerchantCommand{OperationID: "over-refund", OrderID: made.OrderID, Amount: "37", Currency: "USD"}); !errors.Is(err, ErrRefundCapacity) {
		t.Fatal(err)
	}
	check(t, wallet(senderID), before)
	fund := MerchantCommand{Amount: "0.555", Currency: "USD", Evidence: "fund-books-37"}
	check(t, command(manager, "funding", "fund-37", fund).State, "funded")
	check(t, command(manager, "funding", "fund-37", fund).State, "funded")
	check(t, wallet(senderID), "187.000000")
	settled, err := s.Transaction(ctx, integration, pending.Reference)
	if err != nil {
		t.Fatal(err)
	}
	check(t, settled.State, "completed")
	check(t, settled.Net, "37.000000")
	books := statement(manager)
	check(t, books.Closing, "0.000000")
	check(t, books.SaleFees, "0.555000")
	check(t, books.Reconciled, true)
	check(t, statement(studio).Closing, "0.000000")

	var control, fee string
	err = db.QueryRow(ctx, `SELECT
        (SELECT balance::text FROM ledger_accounts WHERE purpose='voucher' AND currency='USD'),
        (SELECT balance::text FROM ledger_accounts WHERE purpose='fee' AND currency='USD')`).Scan(&control, &fee)
	if err != nil {
		t.Fatal(err)
	}
	check(t, control, "63000000")
	check(t, fee, "555000")

	reviewed := command(reviewer, "review-purchase", "review-37", MerchantCommand{OrderID: made.OrderID, Evidence: "reviewed-books-37"})
	check(t, reviewed.State, "reviewed")
	var reversed int64
	if err = db.QueryRow(ctx, `SELECT sum(usd_amount)::bigint FROM vip_turnover_reversals WHERE operation=$1`, "purchase-"+made.OrderID).Scan(&reversed); err != nil {
		t.Fatal(err)
	}
	check(t, reversed, int64(37*units))

	for _, v := range []struct{ name, face, price, change, route string }{
		{"zero", "5", "5", "0.000000", "none"},
		{"below", "9.999999", "5", "4.999999", "wallet"},
		{"boundary", "10", "5", "5.000000", "voucher"},
	} {
		issued := voucher(senderID, senderCookie, "issue-"+v.name, VoucherCommand{Action: "issue", Amount: v.face, Currency: "USD", Kind: "standard"})
		o := order(studio, v.name, v.price)
		q, auth := checkout(senderID, senderCookie, issued.VoucherID, o.OrderID)
		check(t, q.Change, v.change)
		check(t, q.ChangeRoute, v.route)
		command(studio, "redemptions", "capture-"+v.name, MerchantCommand{OrderID: o.OrderID, AuthorizationID: auth})
		receipt, err := s.Checkout(ctx, senderID, o.OrderID)
		if err != nil {
			t.Fatal(err)
		}
		check(t, receipt.ReplacementID != "", v.route == "voucher")
	}

	// Stale authorization cannot spend a subsequently frozen voucher.
	locked := voucher(senderID, senderCookie, "issue-lock", VoucherCommand{Action: "issue", Amount: "10", Currency: "USD", Kind: "standard"})
	stale := order(studio, "stale", "8")
	_, staleAuth := checkout(senderID, senderCookie, locked.VoucherID, stale.OrderID)
	voucher(senderID, senderCookie, "freeze-lock", VoucherCommand{Action: "freeze", VoucherID: locked.VoucherID})
	if _, err = s.CommandMerchant(ctx, studio, "redemptions", "capture-stale", MerchantCommand{OperationID: "capture-stale", OrderID: stale.OrderID, AuthorizationID: staleAuth}); !errors.Is(err, ErrStale) {
		t.Fatal(err)
	}

	// The §44 path uses the second user as both the buyer and refund beneficiary.
	if _, err = db.Exec(ctx, `UPDATE wallets SET verified=true WHERE user_id=$1`, senderID); err != nil {
		t.Fatal(err)
	}
	eighty := voucher(senderID, senderCookie, "issue-80", VoucherCommand{Action: "issue", Amount: "80", Currency: "USD", Kind: "standard"})
	children := voucher(senderID, senderCookie, "split-80", VoucherCommand{Action: "split", VoucherID: eighty.VoucherID, Weights: []int{1, 1}})
	offer, err := s.PreviewVoucher(ctx, senderID, VoucherPreviewInput{VoucherID: children.Children[0], Recipient: recipientID, Source: "wallet"})
	if err != nil {
		t.Fatal(err)
	}
	check(t, offer.Fee, "0.011880")
	sent := voucher(senderID, senderCookie, "send-80", VoucherCommand{Action: "send", RelatedID: offer.ID})
	o := order(manager, "sec44", "30")
	q, auth = checkout(recipientID, recipientCookie, sent.RelatedID, o.OrderID)
	check(t, q.Change, "9.600000")
	paid := command(manager, "redemptions", "cap-44", MerchantCommand{OrderID: o.OrderID, AuthorizationID: auth})
	check(t, paid.Net, "29.550000")
	before = wallet(recipientID)
	r := command(manager, "refunds", "refund-44", MerchantCommand{OrderID: o.OrderID, Amount: "30", Currency: "USD"})
	check(t, r.Missing, "0.450000")
	command(manager, "funding", "fund-44", MerchantCommand{Amount: "0.45", Currency: "USD", Evidence: "sec44-shortfall"})
	after := wallet(recipientID)
	check(t, before, "200.000000")
	check(t, after, "230.000000")
	check(t, statement(manager).Reconciled, true)

	// Two commands compete for the same voucher: one final disposition only.
	raced := voucher(senderID, senderCookie, "issue-race", VoucherCommand{Action: "issue", Amount: "10", Currency: "USD", Kind: "standard"})
	raceOrder := order(studio, "race", "9")
	_, raceAuth := checkout(senderID, senderCookie, raced.VoucherID, raceOrder.OrderID)
	var failures [2]error
	var wg sync.WaitGroup
	wg.Add(2)
	start := make(chan struct{})
	go func() {
		defer wg.Done()
		<-start
		_, failures[0] = s.CommandMerchant(ctx, studio, "redemptions", "capture-race", MerchantCommand{OperationID: "capture-race", OrderID: raceOrder.OrderID, AuthorizationID: raceAuth})
	}()
	go func() {
		defer wg.Done()
		<-start
		_, failures[1] = s.Command(ctx, senderID, senderCookie, "race-wallet", VoucherCommand{Action: "redeem", VoucherID: raced.VoucherID})
	}()
	close(start)
	wg.Wait()
	if (failures[0] == nil) == (failures[1] == nil) {
		t.Fatal(failures)
	}

	exit, err := s.PreviewExit(ctx, studio, "withdrawals", "USD", "1", "")
	if err != nil {
		t.Fatal(err)
	}
	check(t, exit.Fee, "0.037000")
	held := command(studio, "withdrawals", "hold", MerchantCommand{QuoteID: exit.ID})
	check(t, statement(studio).SettlementHeld, "1.000000")
	command(studio, "cancel-withdrawal", "cancel-hold", MerchantCommand{SettlementID: held.SettlementID})
	check(t, statement(studio).SettlementHeld, "0.000000")

	issueQuote, err := s.PreviewExit(ctx, studio, "vouchers", "USD", "6", recipientID)
	if err != nil {
		t.Fatal(err)
	}
	issued := command(studio, "vouchers", "treasury-issue", MerchantCommand{QuoteID: issueQuote.ID})
	check(t, issued.Net, "5.778000")
	check(t, statement(studio).IssuanceFees, "0.222000")

	good, err := s.PreviewExit(ctx, studio, "withdrawals", "USD", "1", "")
	if err != nil {
		t.Fatal(err)
	}
	batch := BatchInput{OperationID: "mixed-batch", Items: []BatchMember{
		{Route: "withdrawals", Key: "batch-good", Input: MerchantCommand{OperationID: "batch-good", QuoteID: good.ID}},
		{Route: "withdrawals", Key: "batch-bad", Input: MerchantCommand{OperationID: "batch-bad", QuoteID: good.ID}},
	}}
	br, err := s.Batch(ctx, studio, "mixed", batch, false)
	if err != nil {
		t.Fatal(err)
	}
	check(t, br.Failed, 1)
	check(t, br.Pending, 1)
	replay, err := s.Batch(ctx, studio, "mixed", batch, true)
	if err != nil {
		t.Fatal(err)
	}
	check(t, replay.Items[0].Reference, br.Items[0].Reference)
	check(t, statement(studio).SettlementHeld, "1.000000")
	batch.Items[1].Route = "service-transfer"
	if _, err = s.Batch(ctx, studio, "mixed", batch, false); !errors.Is(err, ErrInvalid) {
		t.Fatal(err)
	}

	lease, err := s.claimDelivery(ctx)
	if err != nil {
		t.Fatal(err)
	}
	raw, err := json.Marshal(lease.webhookEnvelope)
	if err != nil {
		t.Fatal(err)
	}
	timestamp := now.Unix()
	signature := s.webhookSignature(lease.Service, lease.destination, lease.KeyVersion, timestamp, lease.ID, raw)
	if err = s.receiveSandbox(ctx, lease.Service, lease.destination, lease.ID, lease.KeyVersion, timestamp-301, raw, signature); !errors.Is(err, ErrMerchantAuth) {
		t.Fatal(err)
	}
	if err = s.receiveSandbox(ctx, lease.Service, lease.destination, lease.ID, lease.KeyVersion, timestamp, raw, signature); err != nil {
		t.Fatal(err)
	}
	// Crash after receiver commit and before the worker acknowledgement.
	now = now.Add(31 * time.Second)
	if err = s.RunMerchantDelivery(ctx); err != nil {
		t.Fatal(err)
	}
	var arrivals, attempts int
	err = db.QueryRow(ctx, `SELECT (SELECT count(*) FROM merchant_consumer_events WHERE event_id=$1),
        (SELECT attempts FROM merchant_deliveries WHERE event_id=$1)`, lease.ID).Scan(&arrivals, &attempts)
	if err != nil {
		t.Fatal(err)
	}
	check(t, arrivals, 1)
	check(t, attempts, 2)
	check(t, statement(studio).Reconciled, true)
	rotated, err := s.ChangeCredential(ctx, manager, "rotate", credential.ID, "", nil)
	if err != nil {
		t.Fatal(err)
	}
	if _, err = s.Authenticate(ctx, credential.Secret); !errors.Is(err, ErrMerchantAuth) {
		t.Fatal(err)
	}
	if _, err = s.Authenticate(ctx, rotated.Secret); err != nil {
		t.Fatal(err)
	}
}

func TestSection44(t *testing.T) {
	url := os.Getenv("FWD_TEST_DATABASE_URL")
	if url == "" {
		t.Skip("FWD_TEST_DATABASE_URL is required")
	}
	ctx, cancel := context.WithTimeout(context.Background(), 45*time.Second)
	defer cancel()
	admin, err := pgxpool.New(ctx, url)
	if err != nil {
		t.Fatal(err)
	}
	defer admin.Close()
	if _, err = admin.Exec(ctx, "CREATE SCHEMA section44_test"); err != nil {
		t.Fatal(err)
	}
	defer admin.Exec(context.Background(), "DROP SCHEMA section44_test CASCADE")
	cfg, err := pgxpool.ParseConfig(url)
	if err != nil {
		t.Fatal(err)
	}
	cfg.ConnConfig.RuntimeParams["search_path"] = "section44_test"
	db, err := pgxpool.NewWithConfig(ctx, cfg)
	if err != nil {
		t.Fatal(err)
	}
	defer db.Close()
	if err = migrations.Apply(ctx, db); err != nil {
		t.Fatal(err)
	}
	now := time.Now().UTC().Truncate(time.Microsecond)
	scope := identity.Scope{Environment: "sandbox", Brand: "fwd"}
	s := MerchantStore{VoucherStore{Store: Store{DB: db, Scope: scope}, Keys: NewVoucherKeys(), Clock: func() time.Time { return now }}}
	identities := identity.Store{DB: db, Scope: scope}
	senderCookie, err := identities.SignInFixture(ctx, "sandbox-web")
	if err != nil {
		t.Fatal(err)
	}
	recipientCookie, err := identities.SignInFixture(ctx, "sandbox-recipient")
	if err != nil {
		t.Fatal(err)
	}
	principal := func(actor, service string) MerchantPrincipal {
		t.Helper()
		p, err := s.BrowserPrincipal(ctx, actor, service)
		if err != nil {
			t.Fatal(err)
		}
		return p
	}
	manager := principal(testManager, MerchantDemoService)

	voucher := func(actor, session, key string, c VoucherCommand) VoucherResult {
		t.Helper()
		result, err := s.Command(ctx, actor, session, key, c)
		if err != nil {
			t.Fatalf("voucher %s: %v", c.Action, err)
		}
		return result
	}
	secret := func(actor, session, id string) string {
		t.Helper()
		if err := s.StepUp(ctx, actor, session, true); err != nil {
			t.Fatal(err)
		}
		code, err := s.Reveal(ctx, actor, session, id)
		if err != nil {
			t.Fatal(err)
		}
		return code
	}
	command := func(p MerchantPrincipal, route, key string, c MerchantCommand) MerchantResult {
		t.Helper()
		if c.OperationID == "" {
			c.OperationID = key
		}
		result, err := s.CommandMerchant(ctx, p, route, key, c)
		if err != nil {
			t.Fatalf("merchant %s:%s: %v", route, key, err)
		}
		return result
	}
	order := func(p MerchantPrincipal, key, amount string) MerchantResult {
		t.Helper()
		return command(p, "orders", key, MerchantCommand{OrderKey: key, Amount: amount, Currency: "USD"})
	}
	checkout := func(actor, session, voucherID, orderID string) (CheckoutTerms, string) {
		t.Helper()
		q, err := s.CheckoutPreview(ctx, actor, orderID, secret(actor, session, voucherID))
		if err != nil {
			t.Fatal(err)
		}
		auth, err := s.ConfirmCheckout(ctx, actor, orderID, q.QuoteID)
		if err != nil {
			t.Fatal(err)
		}
		return q, auth.QuoteID
	}
	statement := func(p MerchantPrincipal) TreasuryStatement {
		t.Helper()
		rows, err := s.Treasury(ctx, p)
		if err != nil || len(rows) != 2 {
			t.Fatalf("treasury %v %+v", err, rows)
		}
		return rows[0]
	}
	wallet := func(actor string) string {
		t.Helper()
		balances, err := s.Wallet(ctx, actor)
		if err != nil || len(balances) != 2 {
			t.Fatalf("wallet: %v", err)
		}
		return balances[0].Available
	}

	// Reverse opening fixture credits through balanced journals in this isolated schema.
	tx, err := s.begin(ctx)
	if err != nil {
		t.Fatal(err)
	}
	defer tx.Rollback(ctx)
	for _, actor := range []string{senderID, recipientID} {
		for _, currency := range []string{"USD", "EUR"} {
			var from, to string
			var value int64
			err = tx.QueryRow(ctx, `SELECT w.id::text,f.id::text,w.balance FROM ledger_accounts w JOIN ledger_accounts f USING(environment,brand_id,currency)
   WHERE w.owner_id=$1 AND w.currency=$2 AND f.purpose='funding'`, actor, currency).Scan(&from, &to, &value)
			if err != nil {
				t.Fatal(err)
			}
			if _, err = s.post(ctx, tx, "voucher", nil, []posting{{from, currency, "debit", value}, {to, currency, "credit", value}}); err != nil {
				t.Fatal(err)
			}
		}
	}
	if err = tx.Commit(ctx); err != nil {
		t.Fatal(err)
	}
	for _, actor := range []string{senderID, recipientID} {
		id, err := s.RequestIdentityReview(ctx, actor, "IR", "identity_card")
		if err != nil {
			t.Fatal(err)
		}
		if err = s.DecideIdentityReview(ctx, testReviewer, id, "approved", "Synthetic credential fixture"); err != nil {
			t.Fatal(err)
		}
	}

	web, err := identities.SignInFixture(ctx, "sandbox-telegram")
	if err != nil {
		t.Fatal(err)
	}
	profile, err := identities.Profile(ctx, web)
	if err != nil {
		t.Fatal(err)
	}
	check(t, profile.ID, senderID)
	d, err := s.CreateManualDeposit(ctx, senderID, "section44", "80000000")
	if err != nil {
		t.Fatal(err)
	}
	if _, err = s.DecideManualDeposit(ctx, testManager, d.ID, "observe", "Synthetic statement"); err != nil {
		t.Fatal(err)
	}
	if _, err = s.DecideManualDeposit(ctx, testReviewer, d.ID, "approve", "Matched statement"); err != nil {
		t.Fatal(err)
	}
	check(t, wallet(senderID), "100.000000")

	eighty := voucher(senderID, senderCookie, "issue-80", VoucherCommand{Action: "issue", Amount: "80", Currency: "USD", Kind: "standard"})
	children := voucher(senderID, senderCookie, "split-80", VoucherCommand{Action: "split", VoucherID: eighty.VoucherID, Weights: []int{1, 1}})
	offer, err := s.PreviewVoucher(ctx, senderID, VoucherPreviewInput{VoucherID: children.Children[0], Recipient: recipientID, Source: "wallet"})
	if err != nil {
		t.Fatal(err)
	}
	check(t, offer.Fee, "0.011880")
	sent := voucher(senderID, senderCookie, "send-80", VoucherCommand{Action: "send", RelatedID: offer.ID})
	o := order(manager, "sec44", "30")
	q, auth := checkout(recipientID, recipientCookie, sent.RelatedID, o.OrderID)
	check(t, q.Change, "9.600000")
	paid := command(manager, "redemptions", "cap-44", MerchantCommand{OrderID: o.OrderID, AuthorizationID: auth})
	check(t, paid.Net, "29.550000")
	before := wallet(recipientID)
	r := command(manager, "refunds", "refund-44", MerchantCommand{OrderID: o.OrderID, Amount: "30", Currency: "USD"})
	check(t, r.Missing, "0.450000")
	command(manager, "funding", "fund-44", MerchantCommand{Amount: "0.45", Currency: "USD", Evidence: "sec44-shortfall"})
	after := wallet(recipientID)
	check(t, before, "0.000000")
	check(t, after, "30.000000")
	check(t, statement(manager).Reconciled, true)

	check(t, voucher(senderID, senderCookie, "issue-80", VoucherCommand{Action: "issue", Amount: "80", Currency: "USD", Kind: "standard"}).Reference, eighty.Reference)
	payout, err := s.PreviewPayout(ctx, recipientID, "section44", "10", "SIM-SECTION44")
	if err != nil {
		t.Fatal(err)
	}
	for _, step := range []struct{ actor, action string }{
		{recipientID, "reserve"}, {testManager, "dispatch"}, {testManager, "submitted"}, {testReviewer, "evidence-confirmed"},
	} {
		if _, err = s.ProgressPayout(ctx, step.actor, payout.ID, step.action); err != nil {
			t.Fatal(step.action, err)
		}
	}
	check(t, wallet(senderID), "19.988120")
	check(t, wallet(recipientID), "20.000000")
	check(t, statement(manager).Closing, "0.000000")
	var codes, fees, paidOut int64
	err = db.QueryRow(ctx, `SELECT
 (SELECT balance FROM ledger_accounts WHERE purpose='voucher' AND currency='USD'),
 (SELECT balance FROM ledger_accounts WHERE purpose='fee' AND currency='USD'),
 (SELECT delivered FROM sandbox_payout_inventory WHERE asset='SIM-USDT' AND network='TRON')`).Scan(&codes, &fees, &paidOut)
	if err != nil {
		t.Fatal(err)
	}
	check(t, codes, int64(49200000))
	check(t, fees, int64(1436880))
	check(t, paidOut, int64(9825000))
	var available, held int64
	if err = db.QueryRow(ctx, `SELECT available,held FROM sandbox_payout_inventory
 WHERE asset='SIM-USDT' AND network='TRON'`).Scan(&available, &held); err != nil {
		t.Fatal(err)
	}
	check(t, held, int64(0))
	check(t, available+held+paidOut, int64(100000000))
	check(t, int64(39988120)+codes+fees+paidOut, int64(100450000))
}
