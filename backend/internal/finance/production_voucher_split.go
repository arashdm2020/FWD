package finance

import (
	"context"
	"encoding/json"
	"errors"

	"github.com/jackc/pgx/v5"
	"github.com/jackc/pgx/v5/pgconn"
)

type productionVoucherMaterial struct {
	Version  int    `json:"version"`
	Digest   []byte `json:"digest"`
	Envelope []byte `json:"envelope"`
	Masked   string `json:"masked"`
}

// Split supplies encrypted replacement material for both code formats. The
// executor alone selects the format based on the locked parent record and
// independently calculates the exact split allocation.
func (s *ProductionVoucherStore) Split(ctx context.Context, token, key string, input VoucherCommand) (VoucherResult, error) {
	var result VoucherResult
	if s == nil || s.Environment != "production" || s.Brand != "fwd" || s.DB == nil || s.Keyring == nil ||
		!keyPattern.MatchString(key) || !uuidPattern.MatchString(input.VoucherID) || input.Action != "split" ||
		input.RelatedID != "" || input.Code != "" || input.Amount != "" || input.Currency != "" ||
		input.Kind != "" || input.Days != 0 || len(input.Weights) < 2 || len(input.Weights) > 10 {
		return result, ErrInvalid
	}
	weights := make([]int32, len(input.Weights))
	for i, weight := range input.Weights {
		if weight < 1 || weight > 1_000_000 {
			return result, ErrInvalid
		}
		weights[i] = int32(weight)
	}
	version, keys, err := s.Keyring.Active()
	if err != nil {
		return result, err
	}
	for range 4 {
		material := make([]map[string]productionVoucherMaterial, len(weights))
		codes := make([]map[string]string, len(weights))
		for i := range material {
			material[i] = make(map[string]productionVoucherMaterial, 2)
			codes[i] = make(map[string]string, 2)
			for _, kind := range []string{"standard", "vip"} {
				code := voucherCode(kind)
				codes[i][kind] = code
				digest := keys.digest(s.Environment+"/"+s.Brand, code)
				envelope, err := keys.encrypt(code, digest)
				if err != nil {
					return result, err
				}
				material[i][kind] = productionVoucherMaterial{
					Version: version, Digest: digest, Envelope: envelope, Masked: "FWD-••••-" + code[len(code)-4:],
				}
			}
		}
		encoded, err := json.Marshal(material)
		if err != nil {
			return result, err
		}
		var raw []byte
		err = s.DB.QueryRow(ctx, `SELECT public.split_wallet_voucher($1::text,$2::text,$3::uuid,$4::integer[],$5::jsonb,$6::text)`,
			pgx.QueryExecModeExec, token, key, input.VoucherID, weights, string(encoded), reference()).Scan(&raw)
		if err == nil {
			var receipt struct {
				VoucherResult
				NewlyIssued bool   `json:"newlyIssued"`
				ChildKind   string `json:"childKind"`
			}
			if err := json.Unmarshal(raw, &receipt); err != nil {
				return VoucherResult{}, err
			}
			result = receipt.VoucherResult
			if result.Status != "split" || len(result.Children) != len(weights) || !referencePattern.MatchString(result.Reference) {
				return VoucherResult{}, errors.New("invalid voucher split receipt")
			}
			if receipt.NewlyIssued {
				if receipt.ChildKind != "standard" && receipt.ChildKind != "vip" {
					return VoucherResult{}, errors.New("invalid voucher kind")
				}
				for _, child := range codes {
					result.Codes = append(result.Codes, child[receipt.ChildKind])
				}
			}
			return result, nil
		}
		var dbErr *pgconn.PgError
		if errors.As(err, &dbErr) {
			if dbErr.Code == "23505" {
				continue
			}
			switch dbErr.Message {
			case "voucher_disposed":
				return result, ErrConsumed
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
