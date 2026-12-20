package finance

import (
	"context"
	"encoding/json"
	"errors"

	"github.com/jackc/pgx/v5"
	"github.com/jackc/pgx/v5/pgconn"
)

// Issue funds a voucher through the operation-specific SQL executor. The session
// token is passed as a query parameter, and the database independently resolves
// the actor. Neither the raw code nor its plaintext is sent to PostgreSQL.
func (s *ProductionVoucherStore) Issue(ctx context.Context, token, key string, input VoucherCommand) (VoucherResult, error) {
	var result VoucherResult
	if s == nil || s.Environment != "production" || s.Brand != "fwd" || s.DB == nil ||
		s.Keyring == nil || input.Action != "issue" || !keyPattern.MatchString(key) ||
		input.VoucherID != "" || input.RelatedID != "" || input.Code != "" || len(input.Weights) != 0 {
		return result, ErrInvalid
	}
	amount, err := parseAmount(input.Amount)
	if err != nil || amount < 5*units || !supportedCurrency(input.Currency) ||
		(input.Kind != "standard" && input.Kind != "vip") {
		return result, ErrInvalid
	}
	if input.Days == 0 {
		input.Days = 30
	}
	if input.Days < 1 || input.Days > 184 || (input.Kind == "standard" && input.Days != 30) {
		return result, ErrInvalid
	}
	version, keys, err := s.Keyring.Active()
	if err != nil {
		return result, err
	}
	for range 4 {
		code := voucherCode(input.Kind)
		digest := keys.digest(s.Environment+"/"+s.Brand, code)
		envelope, err := keys.encrypt(code, digest)
		if err != nil {
			return result, err
		}
		masked := "FWD-••••-" + code[len(code)-4:]
		var raw []byte
		err = s.DB.QueryRow(ctx, `SELECT public.issue_wallet_voucher(
            $1::text,$2::text,$3::text,$4::bigint,$5::text,$6::integer,
            $7::integer,$8::bytea,$9::bytea,$10::text,$11::text)`,
			pgx.QueryExecModeExec, token, key, input.Currency, amount, input.Kind, input.Days,
			version, digest, envelope, masked, reference()).Scan(&raw)
		if err == nil {
			var receipt struct {
				VoucherResult
				NewlyIssued bool `json:"newlyIssued"`
			}
			if err := json.Unmarshal(raw, &receipt); err != nil {
				return VoucherResult{}, err
			}
			result = receipt.VoucherResult
			if !uuidPattern.MatchString(result.VoucherID) || !referencePattern.MatchString(result.Reference) ||
				result.Status != "active" || result.Net != decimal(amount) {
				return VoucherResult{}, errors.New("invalid voucher issuance receipt")
			}
			if receipt.NewlyIssued {
				result.Code = code
			}
			return result, nil
		}
		var dbErr *pgconn.PgError
		if errors.As(err, &dbErr) {
			if dbErr.Code == "23505" {
				// A generated identifier collision aborts the entire SQL transaction.
				continue
			}
			switch dbErr.Message {
			case "voucher_restricted":
				return result, ErrRestricted
			case "voucher_limit":
				return result, ErrLimit
			}
		}
		return result, productionTransferError(err)
	}
	return result, errors.New("voucher allocation failed")
}
