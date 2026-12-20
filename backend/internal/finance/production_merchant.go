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

func productionMerchantError(err error) error {
	var dbErr *pgconn.PgError
	if errors.As(err, &dbErr) {
		switch dbErr.Message {
		case "merchant_auth_required":
			return ErrMerchantAuth
		case "merchant_scope_denied":
			return ErrMerchantScope
		case "voucher_unavailable":
			return ErrCheckoutVoucher
		case "order_settled":
			return ErrOrderSettled
		case "voucher_limit":
			return ErrLimit
		}
	}
	return productionTransferError(err)
}

func (s *ProductionVoucherStore) MerchantCommand(ctx context.Context, token, route, key string, input MerchantCommand) (MerchantResult, error) {
	var result MerchantResult
	if s == nil || s.Environment != "production" || s.Brand != "fwd" || s.DB == nil || s.Keyring == nil ||
		!keyPattern.MatchString(key) || !keyPattern.MatchString(input.OperationID) || (route != "refunds" && input.RefundID != "") {
		return result, ErrInvalid
	}
	for range 4 {
		var raw []byte
		var err error
		switch route {
		case "orders":
			amount, parseErr := parseAmount(input.Amount)
			if parseErr != nil || !supportedCurrency(input.Currency) || !keyPattern.MatchString(input.OrderKey) ||
				input.OrderID != "" || input.AuthorizationID != "" || input.QuoteID != "" || input.SettlementID != "" ||
				input.Recipient != "" || input.Evidence != "" {
				return result, ErrInvalid
			}
			err = s.DB.QueryRow(ctx, `SELECT public.create_production_merchant_order($1::text,$2::text,$3::text,$4::text,$5::text,$6::bigint,$7::text)`,
				pgx.QueryExecModeExec, token, key, input.OperationID, input.OrderKey, input.Currency, amount, reference()).Scan(&raw)
		case "redemptions":
			if !uuidPattern.MatchString(input.OrderID) || !uuidPattern.MatchString(input.AuthorizationID) ||
				input.OrderKey != "" || input.Amount != "" || input.Currency != "" || input.QuoteID != "" ||
				input.SettlementID != "" || input.Recipient != "" || input.Evidence != "" {
				return result, ErrInvalid
			}
			version, keys, keyErr := s.Keyring.Active()
			if keyErr != nil {
				return result, keyErr
			}
			material := make(map[string]productionVoucherMaterial, 2)
			for _, kind := range []string{"standard", "vip"} {
				code := voucherCode(kind)
				digest := keys.digest(s.Environment+"/"+s.Brand, code)
				envelope, encryptErr := keys.encrypt(code, digest)
				if encryptErr != nil {
					return result, encryptErr
				}
				material[kind] = productionVoucherMaterial{Version: version, Digest: digest, Envelope: envelope,
					Masked: "FWD-••••-" + code[len(code)-4:]}
			}
			body, marshalErr := json.Marshal(material)
			if marshalErr != nil {
				return result, marshalErr
			}
			err = s.DB.QueryRow(ctx, `SELECT public.redeem_production_merchant_order($1::text,$2::text,$3::text,$4::uuid,$5::uuid,$6::jsonb,$7::text)`,
				pgx.QueryExecModeExec, token, key, input.OperationID, input.OrderID, input.AuthorizationID, string(body), reference()).Scan(&raw)
		case "refunds":
			amount, parseErr := parseAmount(input.Amount)
			if parseErr != nil || !supportedCurrency(input.Currency) || !uuidPattern.MatchString(input.OrderID) ||
				(input.RefundID != "" && !uuidPattern.MatchString(input.RefundID)) || input.OrderKey != "" ||
				input.AuthorizationID != "" || input.QuoteID != "" || input.SettlementID != "" ||
				input.Recipient != "" || input.Evidence != "" {
				return result, ErrInvalid
			}
			var refund any
			if input.RefundID != "" {
				refund = input.RefundID
			}
			err = s.DB.QueryRow(ctx, `SELECT public.refund_production_merchant_order($1::text,$2::text,$3::text,$4::uuid,$5::bigint,$6::text,$7::uuid,$8::text)`,
				pgx.QueryExecModeExec, token, key, input.OperationID, input.OrderID, amount, input.Currency, refund, reference()).Scan(&raw)
		case "withdrawals", "withdrawal-cancel":
			if input.OrderKey != "" || input.OrderID != "" || input.AuthorizationID != "" || input.QuoteID != "" || input.Recipient != "" || input.Evidence != "" || input.RefundID != "" {
				return result, ErrInvalid
			}
			var currency, amount, cancel any
			if route == "withdrawals" {
				n, e := parseAmount(input.Amount)
				if e != nil || !supportedCurrency(input.Currency) || input.SettlementID != "" {
					return result, ErrInvalid
				}
				currency, amount = input.Currency, n
			} else {
				if !uuidPattern.MatchString(input.SettlementID) || input.Amount != "" || input.Currency != "" {
					return result, ErrInvalid
				}
				cancel = input.SettlementID
			}
			err = s.DB.QueryRow(ctx, `SELECT public.request_production_merchant_settlement($1::text,$2::text,$3::text,$4::text,$5::bigint,$6::uuid,$7::text)`,
				pgx.QueryExecModeExec, token, key, input.OperationID, currency, amount, cancel, reference()).Scan(&raw)
			if err == nil {
				var receipt struct {
					ID        string `json:"settlementId"`
					Reference string `json:"reference"`
					State     string `json:"state"`
					Currency  string `json:"currency"`
					Gross     string `json:"grossUnits"`
					Fee       string `json:"feeUnits"`
					Net       string `json:"netUnits"`
					Policy    int    `json:"policyVersion"`
				}
				if json.Unmarshal(raw, &receipt) != nil || !uuidPattern.MatchString(receipt.ID) || !referencePattern.MatchString(receipt.Reference) {
					return result, errors.New("invalid settlement receipt")
				}
				gross, e1 := strconv.ParseInt(receipt.Gross, 10, 64)
				fee, e2 := strconv.ParseInt(receipt.Fee, 10, 64)
				net, e3 := strconv.ParseInt(receipt.Net, 10, 64)
				if e1 != nil || e2 != nil || e3 != nil || gross <= 0 || fee < 0 || net != gross-fee {
					return result, errors.New("invalid settlement amounts")
				}
				return MerchantResult{OperationID: input.OperationID, Reference: receipt.Reference, SettlementID: receipt.ID, State: receipt.State,
					Currency: receipt.Currency, Gross: decimal(gross), Fee: decimal(fee), Net: decimal(net), PolicyVersion: receipt.Policy, Version: 1}, nil
			}
		default:
			return result, ErrPolicy
		}
		if err == nil {
			var response struct {
				MerchantResult
				Error string `json:"error"`
			}
			if err := json.Unmarshal(raw, &response); err != nil {
				return result, err
			}
			if response.Error == "merchant_rate_limited" {
				return result, ErrRate
			}
			if response.Error != "" || !referencePattern.MatchString(response.Reference) || !uuidPattern.MatchString(response.OrderID) {
				return result, errors.New("invalid merchant receipt")
			}
			return response.MerchantResult, nil
		}
		var dbErr *pgconn.PgError
		if errors.As(err, &dbErr) && dbErr.Code == "23505" {
			continue
		}
		return result, productionMerchantError(err)
	}
	return result, errors.New("merchant reference allocation failed")
}

func (s *ProductionVoucherStore) MerchantRead(ctx context.Context, token, view, value string) (json.RawMessage, error) {
	if s == nil || s.Environment != "production" || s.Brand != "fwd" || s.DB == nil {
		return nil, ErrPolicy
	}
	var result []byte
	err := s.DB.QueryRow(ctx, `SELECT public.read_production_merchant($1::text,$2::text,$3::text)`,
		pgx.QueryExecModeExec, token, view, value).Scan(&result)
	return json.RawMessage(result), productionMerchantError(err)
}

func (s *ProductionVoucherStore) Checkout(ctx context.Context, token, order, action, related string) (CheckoutTerms, error) {
	var result CheckoutTerms
	if s == nil || s.Environment != "production" || s.Brand != "fwd" || s.DB == nil ||
		!uuidPattern.MatchString(order) || (action != "read" && !uuidPattern.MatchString(related)) {
		return result, ErrInvalid
	}
	var raw []byte
	var err error
	switch action {
	case "read":
		err = s.DB.QueryRow(ctx, `SELECT public.read_production_checkout($1::text,$2::uuid)`, pgx.QueryExecModeExec, token, order).Scan(&raw)
	case "preview":
		err = s.DB.QueryRow(ctx, `SELECT public.preview_production_merchant_checkout($1::text,$2::uuid,$3::uuid)`, pgx.QueryExecModeExec, token, order, related).Scan(&raw)
	case "confirm":
		err = s.DB.QueryRow(ctx, `SELECT public.confirm_production_merchant_checkout($1::text,$2::uuid,$3::uuid)`, pgx.QueryExecModeExec, token, order, related).Scan(&raw)
	default:
		return result, ErrInvalid
	}
	if err != nil {
		return result, productionMerchantError(err)
	}
	err = json.Unmarshal(raw, &result)
	return result, err
}

// CheckoutCode resolves an owner's code using the same versioned HMAC
// keyring as claim. The subsequent preview revalidates ownership and state.
func (s *ProductionVoucherStore) CheckoutCode(ctx context.Context, token, code string) (string, error) {
	if s == nil || s.Environment != "production" || s.Brand != "fwd" || s.DB == nil || s.Keyring == nil {
		return "", ErrPolicy
	}
	code = strings.ToUpper(strings.TrimSpace(code))
	if !codePattern.MatchString(code) {
		return "", ErrCheckoutVoucher
	}
	digests := make(map[string]string, len(s.Keyring.versions))
	for version, keys := range s.Keyring.versions {
		digests[strconv.Itoa(version)] = hex.EncodeToString(keys.digest(s.Environment+"/"+s.Brand, code))
	}
	body, err := json.Marshal(digests)
	if err != nil {
		return "", err
	}
	var raw []byte
	err = s.DB.QueryRow(ctx, `SELECT public.resolve_production_checkout_code($1::text,$2::jsonb)`, pgx.QueryExecModeExec, token, string(body)).Scan(&raw)
	if err != nil {
		return "", productionMerchantError(err)
	}
	var result struct {
		VoucherID string `json:"voucherId"`
		Error     string `json:"error"`
	}
	if err := json.Unmarshal(raw, &result); err != nil {
		return "", err
	}
	if result.Error == "merchant_rate_limited" {
		return "", ErrRate
	}
	if result.Error != "" || !uuidPattern.MatchString(result.VoucherID) {
		return "", ErrCheckoutVoucher
	}
	return result.VoucherID, nil
}
