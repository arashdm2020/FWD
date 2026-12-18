// Package tronoffline builds and signs TRON transfer transactions without node access.
package tronoffline

import (
	"crypto/sha256"
	"encoding/binary"
	"errors"

	"github.com/decred/dcrd/dcrec/secp256k1/v4"
	"github.com/decred/dcrd/dcrec/secp256k1/v4/ecdsa"
	"golang.org/x/crypto/sha3"
	"google.golang.org/protobuf/encoding/protowire"
)

type Address [21]byte

// Reference contains the node-supplied TAPOS block data and UTC Unix milliseconds.
type Reference struct {
	Height                uint64
	BlockID               [32]byte
	Timestamp, Expiration int64
}

type SignedTransaction struct {
	RawData   []byte
	ID        [32]byte
	Signature [65]byte
}

func (t SignedTransaction) Wire() []byte {
	wire := appendBytes(nil, 1, t.RawData)
	return appendBytes(wire, 2, t.Signature[:])
}

func AddressOf(public *secp256k1.PublicKey) (address Address) {
	hash := sha3.NewLegacyKeccak256()
	_, _ = hash.Write(public.SerializeUncompressed()[1:])
	sum := hash.Sum(nil)
	address[0] = 0x41
	copy(address[1:], sum[12:])
	return
}

func SignTRX(seed [32]byte, owner, recipient Address, amount int64, ref Reference) (SignedTransaction, error) {
	if recipient[0] != 0x41 || amount <= 0 {
		return SignedTransaction{}, errors.New("invalid native transfer")
	}
	payload := appendBytes(nil, 1, owner[:])
	payload = appendBytes(payload, 2, recipient[:])
	payload = appendNumber(payload, 3, uint64(amount))
	return sign(seed, owner, ref, 1, "TransferContract", payload, 0)
}

func SignTRC20(seed [32]byte, owner, recipient, token Address, amount [32]byte, ref Reference, feeLimit int64) (SignedTransaction, error) {
	if recipient[0] != 0x41 || token[0] != 0x41 || amount == ([32]byte{}) || feeLimit <= 0 {
		return SignedTransaction{}, errors.New("invalid token transfer")
	}
	// transfer(address,uint256). TRON's ABI address excludes the network prefix.
	var data [68]byte
	copy(data[:4], []byte{0xa9, 0x05, 0x9c, 0xbb})
	copy(data[16:36], recipient[1:])
	copy(data[36:], amount[:])
	payload := appendBytes(nil, 1, owner[:])
	payload = appendBytes(payload, 2, token[:])
	payload = appendBytes(payload, 4, data[:])
	return sign(seed, owner, ref, 31, "TriggerSmartContract", payload, feeLimit)
}

func sign(seed [32]byte, owner Address, ref Reference, contractType uint64, name string, payload []byte, feeLimit int64) (SignedTransaction, error) {
	var scalar secp256k1.ModNScalar
	if scalar.SetBytes(&seed) != 0 || scalar.IsZero() {
		return SignedTransaction{}, errors.New("invalid signing key")
	}
	key := secp256k1.NewPrivateKey(&scalar)
	defer key.Zero()
	scalar.Zero()
	if owner != AddressOf(key.PubKey()) {
		return SignedTransaction{}, errors.New("signing key does not match the owner")
	}
	if ref.BlockID == ([32]byte{}) || binary.BigEndian.Uint64(ref.BlockID[:8]) != ref.Height || ref.Timestamp <= 0 || ref.Expiration <= ref.Timestamp {
		return SignedTransaction{}, errors.New("invalid transaction reference")
	}
	parameter := appendBytes(nil, 1, []byte("type.googleapis.com/protocol."+name))
	parameter = appendBytes(parameter, 2, payload)
	contract := appendNumber(nil, 1, contractType)
	contract = appendBytes(contract, 2, parameter)
	var height [2]byte
	binary.BigEndian.PutUint16(height[:], uint16(ref.Height))
	raw := appendBytes(nil, 1, height[:])
	raw = appendBytes(raw, 4, ref.BlockID[8:16])
	raw = appendNumber(raw, 8, uint64(ref.Expiration))
	raw = appendBytes(raw, 11, contract)
	raw = appendNumber(raw, 14, uint64(ref.Timestamp))
	if feeLimit > 0 {
		raw = appendNumber(raw, 18, uint64(feeLimit))
	}
	id := sha256.Sum256(raw)
	compact := ecdsa.SignCompact(key, id[:], false)
	if compact[0] < 27 || compact[0] > 28 {
		return SignedTransaction{}, errors.New("unsupported signature recovery byte")
	}
	result := SignedTransaction{RawData: raw, ID: id}
	copy(result.Signature[:64], compact[1:])
	result.Signature[64] = compact[0] - 27
	return result, nil
}

// VerifySigner validates the transaction hash and recovers its authorized signer.
func (t SignedTransaction) VerifySigner(owner Address) bool {
	if len(t.RawData) == 0 || t.ID != sha256.Sum256(t.RawData) || t.Signature[64] > 1 {
		return false
	}
	var compact [65]byte
	compact[0] = 27 + t.Signature[64]
	copy(compact[1:], t.Signature[:64])
	public, _, err := ecdsa.RecoverCompact(compact[:], t.ID[:])
	return err == nil && AddressOf(public) == owner
}

func appendBytes(b []byte, field protowire.Number, v []byte) []byte {
	return protowire.AppendBytes(protowire.AppendTag(b, field, protowire.BytesType), v)
}

func appendNumber(b []byte, field protowire.Number, v uint64) []byte {
	return protowire.AppendVarint(protowire.AppendTag(b, field, protowire.VarintType), v)
}
