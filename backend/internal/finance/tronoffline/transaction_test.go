package tronoffline

import (
	"encoding/binary"
	"encoding/hex"
	"strings"
	"testing"

	"github.com/decred/dcrd/dcrec/secp256k1/v4"
	"google.golang.org/protobuf/encoding/protowire"
)

func TestTronWebTransferVectors(t *testing.T) {
	var seed [32]byte
	seed[31] = 1
	owner := AddressOf(secp256k1.PrivKeyFromBytes(seed[:]).PubKey())
	if hex.EncodeToString(owner[:]) != "417e5f4552091a69125d5dfcb7b8c2659029395bdf" {
		t.Fatal("owner address differs from TronWeb")
	}
	var recipient, token Address
	recipient[0], token[0] = 0x41, 0x41
	for i := 1; i < len(recipient); i++ {
		recipient[i], token[i] = 0x22, 0x33
	}
	ref := Reference{Height: 0x12345, Timestamp: 1700000000000, Expiration: 1700000060000}
	binary.BigEndian.PutUint64(ref.BlockID[:8], ref.Height)
	copy(ref.BlockID[8:], []byte{9, 8, 7, 6, 5, 4, 3, 2})
	var amount [32]byte
	binary.BigEndian.PutUint64(amount[24:], 1234567)
	// TronWeb 6.2.0 generated the reference raw data, transaction IDs and
	// signatures offline. The SDK's trailing 27/28 is normalized to 0/1 here.
	for _, c := range []struct {
		name, raw, id, signature string
		sign                     func() (SignedTransaction, error)
	}{
		{"TRX", "0A0223452208090807060504030240E0A499FFBC315A67080112630A2D747970652E676F6F676C65617069732E636F6D2F70726F746F636F6C2E5472616E73666572436F6E747261637412320A15417E5F4552091A69125D5DFCB7B8C2659029395BDF12154122222222222222222222222222222222222222221887AD4B7080D095FFBC31", "85248046c58e31b551edf591d0c67c243bd3cb24e08b0136ff6a51221a3e2bb8", "ba2ed24fda76b8ed2025b14c29f6e8b20cea1664d0696b9803ce17dc6c16fcce350748bf0a910aecf922a836c1fb15a8e933bdb41d943c441f4c6464f21fc48e01", func() (SignedTransaction, error) { return SignTRX(seed, owner, recipient, 1234567, ref) }},
		{"TRC20", "0A0223452208090807060504030240E0A499FFBC315AAE01081F12A9010A31747970652E676F6F676C65617069732E636F6D2F70726F746F636F6C2E54726967676572536D617274436F6E747261637412740A15417E5F4552091A69125D5DFCB7B8C2659029395BDF12154133333333333333333333333333333333333333332244A9059CBB0000000000000000000000002222222222222222222222222222222222222222000000000000000000000000000000000000000000000000000000000012D6877080D095FFBC319001C0C39307", "6fb38260d86db236ff6699443619900f50e6615aa7ca4ef78c96ae84953f278e", "c171094c10aa59aa5f351db41f2bba97d2de30b39194972aef580fa3cc70de270a49b6f5da551c3666ee798f028118261103f5be3f53534276bb1b924233735000", func() (SignedTransaction, error) {
			return SignTRC20(seed, owner, recipient, token, amount, ref, 15000000)
		}},
	} {
		t.Run(c.name, func(t *testing.T) {
			tx, err := c.sign()
			if err != nil {
				t.Fatal(err)
			}
			if hex.EncodeToString(tx.RawData) != strings.ToLower(c.raw) || hex.EncodeToString(tx.ID[:]) != c.id || hex.EncodeToString(tx.Signature[:]) != c.signature {
				t.Fatalf("vector differs: %x %x %x", tx.RawData, tx.ID, tx.Signature)
			}
			if !tx.VerifySigner(owner) || tx.VerifySigner(recipient) {
				t.Fatal("incorrect signer recovered")
			}
			field, typ, n := protowire.ConsumeTag(tx.Wire())
			if field != 1 || typ != protowire.BytesType || n < 1 {
				t.Fatal("invalid protobuf envelope")
			}
			tx.RawData[len(tx.RawData)-1] ^= 1
			if tx.VerifySigner(owner) {
				t.Fatal("tampered raw data passed verification")
			}
		})
	}
	if _, err := SignTRX([32]byte{}, owner, recipient, 1234567, ref); err == nil {
		t.Fatal("zero private key accepted")
	}
	if _, err := SignTRX(seed, recipient, owner, 1234567, ref); err == nil {
		t.Fatal("wrong owner accepted")
	}
}
