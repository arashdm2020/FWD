package finance

import (
	"context"
	"crypto/sha256"
	"encoding/hex"
	"encoding/json"
	"math/big"
	"regexp"

	"github.com/jackc/pgx/v5"
)

var nativeIntegerPattern = regexp.MustCompile(`^[1-9][0-9]{0,29}$`)
var tronHashPattern = regexp.MustCompile(`^[0-9a-f]{64}$`)

// tronAddress converts a canonical 21-byte TRON address to Base58Check.
func tronAddress(s string) (string, error) {
	b, err := hex.DecodeString(s)
	if err != nil || len(b) != 21 || b[0] != 0x41 {
		return "", ErrInvalid
	}
	h := sha256.Sum256(b)
	h = sha256.Sum256(h[:])
	raw := append(b, h[:4]...)
	n := new(big.Int).SetBytes(raw)
	base := big.NewInt(58)
	rem := new(big.Int)
	const alphabet = "123456789ABCDEFGHJKLMNPQRSTUVWXYZabcdefghijkmnopqrstuvwxyz"
	var out []byte
	for n.Sign() > 0 {
		n.QuoRem(n, base, rem)
		out = append(out, alphabet[rem.Int64()])
	}
	for i, j := 0, len(out)-1; i < j; i, j = i+1, j-1 {
		out[i], out[j] = out[j], out[i]
	}
	return string(out), nil
}

func (s *ProductionVoucherStore) CreateCryptoOrder(ctx context.Context, token, key, native string) (json.RawMessage, error) {
	if s == nil || s.Environment != "production" || s.Brand != "fwd" || s.DB == nil {
		return nil, ErrPolicy
	}
	if !keyPattern.MatchString(key) || !nativeIntegerPattern.MatchString(native) {
		return nil, ErrInvalid
	}
	var raw []byte
	err := s.DB.QueryRow(ctx, `SELECT public.create_production_crypto_order($1::text,$2::text,$3::text::numeric)`, pgx.QueryExecModeExec, token, key, native).Scan(&raw)
	if err != nil {
		return nil, productionTransferError(err)
	}
	var result map[string]any
	if json.Unmarshal(raw, &result) != nil {
		return nil, ErrPolicy
	}
	for _, field := range []string{"destination", "contract"} {
		value, ok := result[field].(string)
		if !ok {
			return nil, ErrPolicy
		}
		address, err := tronAddress(value)
		if err != nil {
			return nil, ErrPolicy
		}
		result[field] = address
	}
	return json.Marshal(result)
}

func (s *ProductionVoucherStore) ClaimCryptoOrder(ctx context.Context, token, order, txid string) (json.RawMessage, error) {
	if s == nil || s.Environment != "production" || s.Brand != "fwd" || s.DB == nil {
		return nil, ErrPolicy
	}
	if !uuidPattern.MatchString(order) || !tronHashPattern.MatchString(txid) {
		return nil, ErrInvalid
	}
	var raw []byte
	err := s.DB.QueryRow(ctx, `SELECT public.claim_production_crypto_order($1::text,$2::uuid,$3::text)`, pgx.QueryExecModeExec, token, order, txid).Scan(&raw)
	return json.RawMessage(raw), productionTransferError(err)
}
