package finance

import (
	"context"
	"encoding/json"
	"errors"
	"strings"

	"github.com/jackc/pgx/v5"
	"github.com/jackc/pgx/v5/pgconn"
)

func productionVoucherTransferError(err error) error {
	var dbErr *pgconn.PgError
	if errors.As(err, &dbErr) {
		switch dbErr.Message {
		case "voucher_disposed":
			return ErrConsumed
		case "voucher_window_closed":
			return ErrWindow
		case "voucher_restricted":
			return ErrRestricted
		}
	}
	return productionTransferError(err)
}

func (s *ProductionVoucherStore) PreviewVoucher(ctx context.Context, token string, in VoucherPreviewInput) (VoucherPreview, error) {
	var result VoucherPreview
	if s == nil || s.Environment != "production" || s.Brand != "fwd" || s.DB == nil ||
		!uuidPattern.MatchString(in.VoucherID) {
		return result, ErrInvalid
	}
	if in.Source == "" {
		in.Source = "code"
	}
	in.Recipient = strings.TrimPrefix(strings.TrimSpace(in.Recipient), "@")
	if in.Source != "code" && in.Source != "wallet" {
		return result, ErrInvalid
	}
	var claim any
	if in.ClaimID != "" {
		if in.Recipient != "" || !uuidPattern.MatchString(in.ClaimID) {
			return result, ErrInvalid
		}
		claim = in.ClaimID
	} else if !uuidPattern.MatchString(in.Recipient) && !usernamePattern.MatchString(in.Recipient) {
		return result, ErrInvalid
	}
	var body []byte
	err := s.DB.QueryRow(ctx, `SELECT public.preview_wallet_voucher_transfer($1::text,$2::uuid,$3::text,$4::uuid,$5::text)`,
		pgx.QueryExecModeExec, token, in.VoucherID, in.Recipient, claim, in.Source).Scan(&body)
	if err != nil {
		return result, productionVoucherTransferError(err)
	}
	var failure struct {
		Error string `json:"error"`
	}
	if err := json.Unmarshal(body, &failure); err != nil {
		return result, err
	}
	if failure.Error == "voucher_rate_limited" {
		return result, ErrRate
	}
	if err := json.Unmarshal(body, &result); err != nil {
		return VoucherPreview{}, err
	}
	if !uuidPattern.MatchString(result.ID) || result.VoucherID != in.VoucherID {
		return VoucherPreview{}, errors.New("invalid voucher transfer preview")
	}
	return result, nil
}

func (s *ProductionVoucherStore) Transfer(ctx context.Context, token, key string, in VoucherCommand) (VoucherResult, error) {
	var result VoucherResult
	if s == nil || s.Environment != "production" || s.Brand != "fwd" || s.DB == nil || s.Keyring == nil ||
		!keyPattern.MatchString(key) || !uuidPattern.MatchString(in.RelatedID) ||
		in.VoucherID != "" || in.Code != "" || in.Currency != "" || in.Amount != "" || in.Kind != "" || in.Days != 0 || len(in.Weights) != 0 {
		return result, ErrInvalid
	}
	expected := map[string]string{"send": "transferred", "offer": "offered", "accept": "transferred", "decline": "declined", "cancel_offer": "cancelled"}[in.Action]
	if expected == "" {
		return result, ErrInvalid
	}
	version, keys, err := s.Keyring.Active()
	if err != nil {
		return result, err
	}
	for range 4 {
		material := make(map[string]productionVoucherMaterial, 2)
		if in.Action == "send" || in.Action == "accept" {
			for _, kind := range []string{"standard", "vip"} {
				code := voucherCode(kind)
				digest := keys.digest(s.Environment+"/"+s.Brand, code)
				envelope, err := keys.encrypt(code, digest)
				if err != nil {
					return result, err
				}
				material[kind] = productionVoucherMaterial{
					Version: version, Digest: digest, Envelope: envelope, Masked: "FWD-••••-" + code[len(code)-4:],
				}
			}
		}
		body, err := json.Marshal(material)
		if err != nil {
			return result, err
		}
		var raw []byte
		err = s.DB.QueryRow(ctx, `SELECT public.execute_wallet_voucher_transfer($1::text,$2::text,$3::text,$4::uuid,$5::jsonb,$6::text)`,
			pgx.QueryExecModeExec, token, key, in.Action, in.RelatedID, string(body), reference()).Scan(&raw)
		if err == nil {
			if err := json.Unmarshal(raw, &result); err != nil {
				return VoucherResult{}, err
			}
			if result.Status != expected || !uuidPattern.MatchString(result.VoucherID) ||
				!uuidPattern.MatchString(result.RelatedID) || !referencePattern.MatchString(result.Reference) {
				return VoucherResult{}, errors.New("invalid voucher transfer receipt")
			}
			return result, nil
		}
		var dbErr *pgconn.PgError
		if errors.As(err, &dbErr) && dbErr.Code == "23505" {
			continue
		}
		return result, productionVoucherTransferError(err)
	}
	return result, errors.New("voucher transfer allocation failed")
}
