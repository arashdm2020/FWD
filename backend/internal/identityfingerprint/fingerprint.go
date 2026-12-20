// Package identityfingerprint derives stable, brand-scoped KYC identifiers.
// The input must be the canonical person identifier from a trusted evidence
// authority, never an unverified document number supplied by a customer.
package identityfingerprint

import (
	"crypto/hmac"
	"crypto/sha256"
	"encoding/hex"
	"errors"
)

var ErrInvalid = errors.New("invalid fingerprint input")

func Derive(key, canonical []byte) (string, error) {
	if len(key) != 32 || len(canonical) < 1 || len(canonical) > 256 {
		return "", ErrInvalid
	}
	var nonzero byte
	for _, b := range key {
		nonzero |= b
	}
	if nonzero == 0 {
		return "", ErrInvalid
	}
	mac := hmac.New(sha256.New, key)
	_, _ = mac.Write([]byte("FWD\x00production\x00fwd\x00verified-person\x00v1\x00"))
	_, _ = mac.Write(canonical)
	return hex.EncodeToString(mac.Sum(nil)), nil
}
