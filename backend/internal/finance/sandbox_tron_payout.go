package finance

import (
	"context"
	"crypto/sha256"
	"encoding/binary"
	"encoding/hex"
	"strings"

	"github.com/arashdm2020/FWD/backend/internal/finance/tronoffline"
	"github.com/decred/dcrd/dcrec/secp256k1/v4"
)

type sandboxTronSigner struct {
	seed         [32]byte
	owner, token tronoffline.Address
}

func parseSandboxTronAddress(value string) (tronoffline.Address, error) {
	var address tronoffline.Address
	raw, err := hex.DecodeString(value)
	if err != nil || len(raw) != len(address) || raw[0] != 0x41 {
		return address, ErrInvalid
	}
	copy(address[:], raw)
	return address, nil
}

func LoadSandboxTronPayout(store Store, wallet, contract, keyFile string) (*SandboxDirectPayout, error) {
	return loadSandboxTronPayout(store, wallet, contract, keyFile, false)
}

func LoadSandboxNativeTronPayout(store Store, wallet, keyFile string) (*SandboxDirectPayout, error) {
	return loadSandboxTronPayout(store, wallet, "", keyFile, true)
}

func loadSandboxTronPayout(store Store, wallet, contract, keyFile string, native bool) (*SandboxDirectPayout, error) {

	if store.Environment != "sandbox" || !strings.HasPrefix(wallet, "SIM-TRON-") || (!native && !strings.HasPrefix(contract, "SIM-")) {
		return nil, ErrPolicy
	}
	owner, err := parseSandboxTronAddress(strings.TrimPrefix(wallet, "SIM-TRON-"))
	if err != nil {
		return nil, ErrPolicy
	}
	var token tronoffline.Address
	if !native {
		token, err = parseSandboxTronAddress(strings.TrimPrefix(contract, "SIM-"))
		if err != nil {
			return nil, ErrPolicy
		}
	}

	seed, err := loadSandboxSigningSeed(keyFile)
	if err != nil {
		return nil, err
	}
	var scalar secp256k1.ModNScalar
	defer clear(seed[:])
	if scalar.SetBytes(&seed) != 0 || scalar.IsZero() {
		return nil, ErrPolicy
	}
	key := secp256k1.NewPrivateKey(&scalar)
	scalar.Zero()
	defer key.Zero()
	if tronoffline.AddressOf(key.PubKey()) != owner {
		return nil, ErrPolicy
	}
	return &SandboxDirectPayout{
		wallet: wallet, tron: &sandboxTronSigner{seed: seed, owner: owner, token: token},
		rates: sandboxFixedPayoutRate{},
		node:  sandboxOfflineTronNode{sandboxLocalPayoutNode: sandboxLocalPayoutNode{Store: store}, owner: owner},
	}, nil
}

func (s *sandboxTronSigner) sign(id, destination string, net int64) (string, []byte, []byte, error) {
	recipient, err := parseSandboxTronAddress(strings.TrimPrefix(destination, "SIM-"))
	if err != nil || net <= 0 {
		return "", nil, nil, ErrInvalid
	}
	var amount [32]byte
	binary.BigEndian.PutUint64(amount[24:], uint64(net))
	// Fixture-only TAPOS and expired timestamps, deterministically bound to the
	// durable intent. Real node data must replace these before live broadcast.
	block := sha256.Sum256([]byte("FWD-SANDBOX-TAPOS|" + id))
	ref := tronoffline.Reference{Height: binary.BigEndian.Uint64(block[:8]), BlockID: block, Timestamp: 1700000000000, Expiration: 1700000060000}
	var tx tronoffline.SignedTransaction
	if s.token == (tronoffline.Address{}) {
		tx, err = tronoffline.SignTRX(s.seed, s.owner, recipient, net, ref)
	} else {
		tx, err = tronoffline.SignTRC20(s.seed, s.owner, recipient, s.token, amount, ref, sandboxNetworkFeeEstimate)
	}

	if err != nil {
		return "", nil, nil, ErrPolicy
	}
	return hex.EncodeToString(tx.ID[:]), tx.RawData, tx.Signature[:], nil
}

type sandboxOfflineTronNode struct {
	sandboxLocalPayoutNode
	owner tronoffline.Address
}

func (n sandboxOfflineTronNode) Broadcast(ctx context.Context, hash string, raw, signature []byte) error {
	tx := tronoffline.SignedTransaction{RawData: raw, ID: sha256.Sum256(raw)}
	if n.Environment != "sandbox" || len(signature) != len(tx.Signature) || hash != hex.EncodeToString(tx.ID[:]) {
		return ErrPolicy
	}
	copy(tx.Signature[:], signature)
	if !tx.VerifySigner(n.owner) {
		return ErrPolicy
	}
	return n.recordReceipt(ctx, hash)
}

func (d *SandboxDirectPayout) contract() string {
	if d.tron == nil || d.asset() == "SIM-TRX" {
		return ""
	}
	return "SIM-" + hex.EncodeToString(d.tron.token[:])
}

func (d *SandboxDirectPayout) matches(p SandboxPayout) bool {
	if p.SourceWallet == nil || *p.SourceWallet != d.wallet || p.Asset != d.asset() {
		return false
	}
	if p.PayoutContract == nil {
		return d.contract() == ""
	}
	return *p.PayoutContract == d.contract()
}

func (d *SandboxDirectPayout) asset() string {
	if d.tron != nil && d.tron.token == (tronoffline.Address{}) {
		return "SIM-TRX"
	}
	return "SIM-USDT"
}
