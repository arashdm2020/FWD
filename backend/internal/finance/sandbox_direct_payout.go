package finance

import (
	"context"
	"crypto/ed25519"
	"crypto/sha256"
	"encoding/hex"
	"errors"
	"fmt"
	"io"
	"os"

	"github.com/jackc/pgx/v5"
)

const sandboxNetworkFeeEstimate int64 = 2000

// SandboxPayoutNode is the owner-configured node boundary. Only an in-process
// synthetic node is wired in this phase.
type SandboxPayoutNode interface {
	Broadcast(context.Context, string, []byte, []byte) error
	Receipt(context.Context, string) (confirmed bool, nativeFee int64, err error)
}

// SandboxPayoutRateSource is the quote boundary for a future owner-supplied rate API.
type SandboxPayoutRateSource interface {
	Rate(context.Context, string, string) (rate, source string, err error)
}

type sandboxFixedPayoutRate struct{}

func (sandboxFixedPayoutRate) Rate(_ context.Context, asset, currency string) (string, string, error) {
	if (asset != "SIM-USDT" && asset != "SIM-TRX") || currency != "USD" {
		return "", "", ErrPolicy
	}
	if asset == "SIM-TRX" {
		return "1:1", "sandbox-fixed-trx-usd", nil
	}
	return "1:1", "sandbox-fixed-usdt-usd", nil
}

type SandboxDirectPayout struct {
	wallet string
	key    ed25519.PrivateKey
	node   SandboxPayoutNode
	rates  SandboxPayoutRateSource
	tron   *sandboxTronSigner
}

func LoadSandboxDirectPayout(store Store, wallet, keyFile string) (*SandboxDirectPayout, error) {
	if store.Environment != "sandbox" {
		return nil, ErrPolicy
	}
	seed, err := loadSandboxSigningSeed(keyFile)
	if err != nil {
		return nil, err
	}
	key := ed25519.NewKeyFromSeed(seed[:])
	clear(seed[:])
	public := key.Public().(ed25519.PublicKey)
	expected := "SIM-TRON-" + hex.EncodeToString(public)
	if wallet != expected {
		return nil, ErrPolicy
	}
	return &SandboxDirectPayout{wallet: wallet, key: key, node: sandboxLocalPayoutNode{Store: store, public: public}, rates: sandboxFixedPayoutRate{}}, nil
}

func loadSandboxSigningSeed(keyFile string) (seed [32]byte, err error) {
	f, err := os.Open(keyFile)
	if err != nil {
		return seed, ErrPolicy
	}
	defer f.Close()
	info, err := f.Stat()
	if err != nil || !info.Mode().IsRegular() || info.Mode().Perm()&0077 != 0 {
		return seed, ErrPolicy
	}
	raw, err := io.ReadAll(io.LimitReader(f, int64(len(seed)+1)))
	if err != nil || len(raw) != len(seed) {
		return seed, ErrPolicy
	}

	copy(seed[:], raw)
	clear(raw)
	return seed, nil
}

func (d *SandboxDirectPayout) sign(id, destination string, net int64) (string, []byte, []byte, error) {
	if d.tron != nil {
		return d.tron.sign(id, destination, net)
	}
	message := []byte(fmt.Sprintf("TRON|SIM-USDT|%s|%s|%s|%d", d.wallet, id, destination, net))
	sig := ed25519.Sign(d.key, message)
	hash := sha256.Sum256(sig)
	return hex.EncodeToString(hash[:]), message, sig, nil
}

type sandboxLocalPayoutNode struct {
	Store
	public ed25519.PublicKey
}

func (n sandboxLocalPayoutNode) Broadcast(ctx context.Context, hash string, message, signature []byte) error {
	fingerprint := sha256.Sum256(signature)
	if n.Environment != "sandbox" || hash != hex.EncodeToString(fingerprint[:]) || !ed25519.Verify(n.public, message, signature) {
		return ErrPolicy
	}
	return n.recordReceipt(ctx, hash)
}

func (n sandboxLocalPayoutNode) recordReceipt(ctx context.Context, hash string) error {
	_, err := n.DB.Exec(ctx, `INSERT INTO sandbox_node_payout_receipts VALUES ($1,$2,$3,true,1000) ON CONFLICT DO NOTHING`, n.Environment, n.Brand, hash)
	return err
}

func (n sandboxLocalPayoutNode) Receipt(ctx context.Context, hash string) (bool, int64, error) {
	var ok bool
	var fee int64
	err := n.DB.QueryRow(ctx, `SELECT confirmed,native_fee FROM sandbox_node_payout_receipts WHERE (environment,brand_id,tx_hash)=($1,$2,$3)`, n.Environment, n.Brand, hash).Scan(&ok, &fee)
	if errors.Is(err, pgx.ErrNoRows) {
		err = ErrStale
	}
	return ok, fee, err
}

func (s VoucherStore) settleSandboxNetworkFee(ctx context.Context, tx pgx.Tx, estimate, actual int64) error {
	tag, err := tx.Exec(ctx, `UPDATE sandbox_payout_inventory SET held=held-$3,available=available+$3-$4,delivered=delivered+$4
 WHERE (environment,brand_id,asset,network)=($1,$2,'SIM-TRX','TRON') AND held >= $3`, s.Environment, s.Brand, estimate, actual)
	if err == nil && tag.RowsAffected() != 1 {
		return ErrStale
	}
	return err
}

func (s VoucherStore) reserveSandboxNetworkFee(ctx context.Context, tx pgx.Tx, estimate int64) (bool, error) {
	tag, err := tx.Exec(ctx, `UPDATE sandbox_payout_inventory SET held=held+$3,available=available-$3
 WHERE (environment,brand_id,asset,network)=($1,$2,'SIM-TRX','TRON') AND available >= $3`, s.Environment, s.Brand, estimate)
	return err == nil && tag.RowsAffected() == 1, err
}
