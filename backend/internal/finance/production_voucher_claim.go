package finance

import (
	"context"
	"encoding/hex"
	"encoding/json"
	"errors"
	"strconv"
	"strings"

	"github.com/jackc/pgx/v5"
	"github.com/jackc/pgx/v5/pgconn"
)

// Claim registers an authenticated claimant against versioned HMAC digests.
// The plaintext code is never sent to the database. Ownership remains unchanged
// until an authorized transfer is committed.
func (s *ProductionVoucherStore) Claim(ctx context.Context, token, key string, input VoucherCommand) (VoucherResult, error) {
	var result VoucherResult
	if s == nil || s.Environment != "production" || s.Brand != "fwd" || s.DB == nil || s.Keyring == nil ||
		!keyPattern.MatchString(key) || input.Action != "claim" || input.VoucherID != "" || input.RelatedID != "" ||
		input.Amount != "" || input.Currency != "" || input.Kind != "" || input.Days != 0 || len(input.Weights) != 0 {
		return result, ErrInvalid
	}
	code := strings.ToUpper(strings.TrimSpace(input.Code))
	if !codePattern.MatchString(code) {
		return result, ErrMissing
	}
	digests := make(map[string]string, len(s.Keyring.versions))
	for version, keys := range s.Keyring.versions {
		digests[strconv.Itoa(version)] = hex.EncodeToString(keys.digest(s.Environment+"/"+s.Brand, code))
	}
	encoded, err := json.Marshal(digests)
	if err != nil {
		return result, err
	}
	for range 4 {
		var raw []byte
		err = s.DB.QueryRow(ctx, `SELECT public.claim_received_voucher($1::text,$2::text,$3::jsonb,$4::text)`,
			pgx.QueryExecModeExec, token, key, string(encoded), reference()).Scan(&raw)
		if err == nil {
			var response struct {
				VoucherResult
				Error string `json:"error"`
			}
			if err := json.Unmarshal(raw, &response); err != nil {
				return result, err
			}
			switch response.Error {
			case "not_found":
				return result, ErrMissing
			case "voucher_disposed":
				return result, ErrConsumed
			case "voucher_rate_limited":
				return result, ErrRate
			case "":
				if response.Status == "pending_owner" && uuidPattern.MatchString(response.VoucherID) &&
					uuidPattern.MatchString(response.RelatedID) && referencePattern.MatchString(response.Reference) {
					return response.VoucherResult, nil
				}
			}
			return result, errors.New("invalid voucher claim receipt")
		}
		var dbErr *pgconn.PgError
		if errors.As(err, &dbErr) {
			if dbErr.Code == "23505" {
				continue
			}
			if dbErr.Message == "voucher_restricted" {
				return result, ErrRestricted
			}
		}
		return result, productionTransferError(err)
	}
	return result, errors.New("voucher claim reference allocation failed")
}
