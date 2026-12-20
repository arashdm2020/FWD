package finance

import (
	"context"
	"crypto/sha256"
	"encoding/hex"
	"encoding/json"
	"math/big"
	"strings"

	"github.com/jackc/pgx/v5"
)

func decodeTronAddress(address string) (string, error) {
	const alphabet = "123456789ABCDEFGHJKLMNPQRSTUVWXYZabcdefghijkmnopqrstuvwxyz"
	if len(address) != 34 {
		return "", ErrInvalid
	}
	n := new(big.Int)
	base := big.NewInt(58)
	for _, r := range address {
		digit := strings.IndexRune(alphabet, r)
		if digit < 0 {
			return "", ErrInvalid
		}
		n.Mul(n, base)
		n.Add(n, big.NewInt(int64(digit)))
	}
	raw := n.Bytes()
	if len(raw) != 25 || raw[0] != 0x41 {
		return "", ErrInvalid
	}
	hash := sha256.Sum256(raw[:21])
	hash = sha256.Sum256(hash[:])
	if !strings.EqualFold(hex.EncodeToString(raw[21:]), hex.EncodeToString(hash[:4])) {
		return "", ErrInvalid
	}
	return hex.EncodeToString(raw[:21]), nil
}
func (s *ProductionVoucherStore) PreviewWalletPayout(ctx context.Context, token, key, amount, destination string) (json.RawMessage, error) {
	if s == nil || s.Environment != "production" || s.Brand != "fwd" || s.DB == nil {
		return nil, ErrPolicy
	}
	gross, err := parseAmount(amount)
	if err != nil || !keyPattern.MatchString(key) {
		return nil, ErrInvalid
	}
	address, err := decodeTronAddress(destination)
	if err != nil {
		return nil, err
	}
	var raw []byte
	err = s.DB.QueryRow(ctx, `SELECT public.preview_production_wallet_payout($1::text,$2::text,$3::bigint,$4::text)`,
		pgx.QueryExecModeExec, token, key, gross, address).Scan(&raw)
	if err != nil {
		return nil, treasuryReviewError(err)
	}
	var result map[string]any
	if json.Unmarshal(raw, &result) != nil {
		return nil, ErrPolicy
	}
	for _, field := range []string{"destination", "contract"} {
		v, ok := result[field].(string)
		if !ok {
			return nil, ErrPolicy
		}
		encoded, err := tronAddress(v)
		if err != nil {
			return nil, ErrPolicy
		}
		result[field] = encoded
	}
	return json.Marshal(result)
}
func (s *ProductionVoucherStore) ProgressWalletPayout(ctx context.Context, token, id string, confirm bool) (json.RawMessage, error) {
	if s == nil || s.Environment != "production" || s.Brand != "fwd" || s.DB == nil {
		return nil, ErrPolicy
	}
	if !uuidPattern.MatchString(id) {
		return nil, ErrInvalid
	}
	var raw []byte
	err := s.DB.QueryRow(ctx, `SELECT public.progress_production_wallet_payout($1::text,$2::uuid,$3::boolean)`,
		pgx.QueryExecModeExec, token, id, confirm).Scan(&raw)
	return json.RawMessage(raw), treasuryReviewError(err)
}
