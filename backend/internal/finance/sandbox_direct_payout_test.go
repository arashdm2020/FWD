package finance

import (
	"context"
	"crypto/ed25519"
	"encoding/hex"
	"errors"
	"os"
	"path/filepath"
	"testing"

	"github.com/arashdm2020/FWD/backend/internal/identity"
	"github.com/arashdm2020/FWD/db/migrations"
	"github.com/jackc/pgx/v5/pgxpool"
)

func TestSandboxDirectPayout(t *testing.T) {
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
	if _, err = admin.Exec(ctx, "CREATE SCHEMA sandbox_direct_payout_test"); err != nil {
		t.Fatal(err)
	}
	defer admin.Exec(ctx, "DROP SCHEMA sandbox_direct_payout_test CASCADE")
	cfg, err := pgxpool.ParseConfig(url)
	if err != nil {
		t.Fatal(err)
	}
	cfg.ConnConfig.RuntimeParams["search_path"] = "sandbox_direct_payout_test"
	db, err := pgxpool.NewWithConfig(ctx, cfg)
	if err != nil {
		t.Fatal(err)
	}
	defer db.Close()
	if err = migrations.Apply(ctx, db); err != nil {
		t.Fatal(err)
	}
	s := VoucherStore{Store: Store{DB: db, Scope: identity.Scope{Environment: "sandbox", Brand: "fwd"}}, Keys: NewVoucherKeys()}
	seed := make([]byte, ed25519.SeedSize)
	file := filepath.Join(t.TempDir(), "synthetic-key")
	if err = os.WriteFile(file, seed, 0600); err != nil {
		t.Fatal(err)
	}
	public := ed25519.NewKeyFromSeed(seed).Public().(ed25519.PublicKey)
	wallet := "SIM-TRON-" + hex.EncodeToString(public)
	direct, err := LoadSandboxDirectPayout(s.Store, wallet, file)
	if err != nil {
		t.Fatal(err)
	}
	node := &timeoutSandboxNode{SandboxPayoutNode: direct.node}
	direct.node = node
	s.DirectPayout = direct
	preview := func(key, amount string) SandboxPayout {
		t.Helper()
		p, err := s.PreviewPayout(ctx, senderID, key, amount, "SIM-DESTINATION")
		if err != nil {
			t.Fatal(err)
		}
		return p
	}
	step := func(actor, id, action string) SandboxPayout {
		t.Helper()
		p, err := s.ProgressPayout(ctx, actor, id, action)
		if err != nil {
			t.Fatal(err)
		}
		return p
	}
	tooLarge := preview("direct-asset", "110")
	unfunded := step(senderID, tooLarge.ID, "reserve")
	check(t, *unfunded.LiquidityReason, "payout_asset")
	noFee := preview("direct-fee", "10")
	check(t, *noFee.NetworkFeeEstimate, "0.002000")
	check(t, *noFee.SourceWallet, wallet)
	check(t, noFee.RateSource, "sandbox-fixed-usdt-usd")
	gasShort := step(senderID, noFee.ID, "reserve")
	check(t, *gasShort.LiquidityReason, "network_fee")
	var available, held int64
	if err = db.QueryRow(ctx, `SELECT available,held FROM sandbox_payout_inventory WHERE asset='SIM-USDT' AND network='TRON'`).Scan(&available, &held); err != nil {
		t.Fatal(err)
	}
	check(t, available, int64(100000000))
	check(t, held, int64(0))
	if _, err = db.Exec(ctx, `UPDATE sandbox_payout_inventory SET available=5000 WHERE asset='SIM-TRX' AND network='TRON'`); err != nil {
		t.Fatal(err)
	}
	p := preview("direct-unknown", "10")
	step(senderID, p.ID, "reserve")
	node.before = func(hash string) {
		var stored, state string
		err := db.QueryRow(ctx, `SELECT tx_hash,status FROM sandbox_payouts WHERE id=$1`, p.ID).Scan(&stored, &state)
		if err != nil {
			t.Fatal(err)
		}
		check(t, stored, hash)
		check(t, state, "submitting")
	}
	unknown := step(testManager, p.ID, "dispatch")
	check(t, unknown.State, "unknown")
	if unknown.TxHash == nil {
		t.Fatal("missing transaction hash")
	}
	if _, err = s.ProgressPayout(ctx, testManager, p.ID, "dispatch"); !errors.Is(err, ErrStale) {
		t.Fatal(err)
	}
	check(t, node.broadcasts, 1)
	confirmed := step(testReviewer, p.ID, "evidence-confirmed")
	check(t, confirmed.State, "confirmed")
	check(t, *confirmed.NetworkFeeActual, "0.001000")
	check(t, *confirmed.TxHash, *unknown.TxHash)
	replay := step(testReviewer, p.ID, "evidence-confirmed")
	check(t, *replay.Reference, *confirmed.Reference)
	var spent int64
	if err = db.QueryRow(ctx, `SELECT available,held,delivered FROM sandbox_payout_inventory WHERE asset='SIM-TRX' AND network='TRON'`).Scan(&available, &held, &spent); err != nil {
		t.Fatal(err)
	}
	check(t, available, int64(4000))
	check(t, held, int64(0))
	check(t, spent, int64(1000))
	seed[31] = 1
	if err = os.WriteFile(file, seed, 0600); err != nil {
		t.Fatal(err)
	}
	tronWallet := "SIM-TRON-417e5f4552091a69125d5dfcb7b8c2659029395bdf"
	token := "SIM-413333333333333333333333333333333333333333"
	s.DirectPayout, err = LoadSandboxTronPayout(s.Store, tronWallet, token, file)
	if err != nil {
		t.Fatal(err)
	}
	tron, err := s.PreviewPayout(ctx, senderID, "direct-tron-wire", "10", "SIM-412222222222222222222222222222222222222222")
	if err != nil {
		t.Fatal(err)
	}
	check(t, *tron.PayoutContract, token)
	step(senderID, tron.ID, "reserve")
	offlineNode := &timeoutSandboxNode{SandboxPayoutNode: s.DirectPayout.node, before: func(hash string) {
		var stored string
		if err := db.QueryRow(ctx, `SELECT tx_hash FROM sandbox_payouts WHERE id=$1 AND status='submitting'`, tron.ID).Scan(&stored); err != nil {
			t.Fatal(err)
		}
		check(t, stored, hash)
	}}
	s.DirectPayout.node = offlineNode
	submitted := step(testManager, tron.ID, "dispatch")
	check(t, submitted.State, "unknown")
	if submitted.TxHash == nil {
		t.Fatal("missing offline TRON hash")
	}
	if _, err = s.ProgressPayout(ctx, testManager, tron.ID, "dispatch"); !errors.Is(err, ErrStale) {
		t.Fatal(err)
	}
	check(t, offlineNode.broadcasts, 1)
	tronConfirmed := step(testReviewer, tron.ID, "evidence-confirmed")
	check(t, tronConfirmed.State, "confirmed")
	check(t, *tronConfirmed.TxHash, *submitted.TxHash)

	s.DirectPayout, err = LoadSandboxNativeTronPayout(s.Store, tronWallet, file)
	if err != nil {
		t.Fatal(err)
	}
	previewNative := func(key string) SandboxPayout {
		t.Helper()
		w, err := s.PreviewPayout(ctx, senderID, key, "10", "SIM-412222222222222222222222222222222222222222")
		if err != nil {
			t.Fatal(err)
		}
		check(t, w.Asset, "SIM-TRX")
		if w.PayoutContract != nil {
			t.Fatal("native payout has a token contract")
		}
		return w
	}
	if _, err = db.Exec(ctx, `UPDATE sandbox_payout_inventory SET available=9825000 WHERE asset='SIM-TRX' AND network='TRON'`); err != nil {
		t.Fatal(err)
	}
	short := step(senderID, previewNative("native-gas-short").ID, "reserve")
	check(t, *short.LiquidityReason, "network_fee")
	if err = db.QueryRow(ctx, `SELECT available,held FROM sandbox_payout_inventory WHERE asset='SIM-TRX' AND network='TRON'`).Scan(&available, &held); err != nil {
		t.Fatal(err)
	}
	check(t, available, int64(9825000))
	check(t, held, int64(0))
	if _, err = db.Exec(ctx, `UPDATE sandbox_payout_inventory SET available=9830000 WHERE asset='SIM-TRX' AND network='TRON'`); err != nil {
		t.Fatal(err)
	}
	native := previewNative("native-wire")
	step(senderID, native.ID, "reserve")
	if _, err = s.PayoutQueue(ctx, senderID); !errors.Is(err, ErrRestricted) {
		t.Fatal(err)
	}
	queue, err := s.PayoutQueue(ctx, testManager)
	if err != nil {
		t.Fatal(err)
	}
	check(t, queue.CanDispatch, true)
	check(t, len(queue.Payouts), 1)
	s.DispatchDisabled = true
	if _, err = s.ProgressPayout(ctx, testManager, native.ID, "dispatch"); !errors.Is(err, ErrRestricted) {
		t.Fatal(err)
	}
	s.DispatchDisabled = false
	check(t, step(testManager, native.ID, "dispatch").State, "submitted")
	check(t, step(testReviewer, native.ID, "evidence-confirmed").State, "confirmed")
	if err = db.QueryRow(ctx, `SELECT available,held FROM sandbox_payout_inventory WHERE asset='SIM-TRX' AND network='TRON'`).Scan(&available, &held); err != nil {
		t.Fatal(err)
	}
	check(t, available, int64(4000))
	check(t, held, int64(0))

}

type timeoutSandboxNode struct {
	SandboxPayoutNode
	broadcasts int
	before     func(string)
}

func (n *timeoutSandboxNode) Broadcast(ctx context.Context, hash string, message, signature []byte) error {
	n.broadcasts++
	n.before(hash)
	if err := n.SandboxPayoutNode.Broadcast(ctx, hash, message, signature); err != nil {
		return err
	}
	return context.DeadlineExceeded
}
