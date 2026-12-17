package finance

import (
	"context"
	"crypto/sha256"
	"encoding/json"
	"errors"

	"github.com/jackc/pgx/v5"
)

type BatchInput struct {
	OperationID string        `json:"operationId"`
	Items       []BatchMember `json:"items"`
}

type BatchMember struct {
	Route string          `json:"route"`
	Key   string          `json:"idempotencyKey"`
	Input MerchantCommand `json:"input"`
}

type BatchItemResult struct {
	Reference string          `json:"reference"`
	Status    string          `json:"status"`
	Result    *MerchantResult `json:"result,omitempty"`
	Error     string          `json:"error,omitempty"`
}

type BatchResult struct {
	Reference string            `json:"reference"`
	Pending   int               `json:"pending"`
	Completed int               `json:"completed"`
	Failed    int               `json:"failed"`
	Items     []BatchItemResult `json:"items"`
}

func batchRoute(route string) bool {
	switch route {
	case "redemptions", "vouchers", "withdrawals", "refunds":
		return true
	default:
		return false
	}
}

func validBatchMember(member BatchMember) bool {
	if !batchRoute(member.Route) || !keyPattern.MatchString(member.Key) || !keyPattern.MatchString(member.Input.OperationID) {
		return false
	}
	switch member.Route {
	case "redemptions":
		return uuidPattern.MatchString(member.Input.OrderID) && uuidPattern.MatchString(member.Input.AuthorizationID)
	case "vouchers", "withdrawals":
		return uuidPattern.MatchString(member.Input.QuoteID)
	case "refunds":
		_, err := parseAmount(member.Input.Amount)
		return uuidPattern.MatchString(member.Input.OrderID) && supportedCurrency(member.Input.Currency) && err == nil
	default:
		return false
	}
}

func (s MerchantStore) createBatch(ctx context.Context, p MerchantPrincipal, key string, input BatchInput) (string, error) {
	if !keyPattern.MatchString(key) || !keyPattern.MatchString(input.OperationID) || len(input.Items) < 1 || len(input.Items) > 20 {
		return "", ErrInvalid
	}
	input.Items = append([]BatchMember(nil), input.Items...)
	used := map[string]bool{}
	usedKeys := map[string]bool{}
	for i, member := range input.Items {
		input.Items[i].Input = canonicalMerchantInput(member.Input)
		if !validBatchMember(member) || used[member.Input.OperationID] || usedKeys[member.Route+"/"+member.Key] {
			return "", ErrInvalid
		}
		used[member.Input.OperationID] = true
		usedKeys[member.Route+"/"+member.Key] = true
	}
	body, err := json.Marshal(input)
	if err != nil {
		return "", err
	}
	fp := sha256.Sum256(body)
	tx, err := s.begin(ctx)
	if err != nil {
		return "", err
	}
	defer tx.Rollback(ctx)
	if err = s.authorize(ctx, tx, p, "batch"); err != nil {
		return "", err
	}
	for _, member := range input.Items {
		if err = s.authorize(ctx, tx, p, merchantPermission(member.Route)); err != nil {
			return "", err
		}
	}
	var ref string
	var saved []byte
	err = tx.QueryRow(ctx, `SELECT reference,fingerprint FROM merchant_batches
        WHERE (environment,brand_id,service_id)=($1,$2,$3) AND (id=$4 OR key=$5) ORDER BY (id=$4) DESC LIMIT 1`,
		s.Environment, s.Brand, p.Service, input.OperationID, key).Scan(&ref, &saved)
	if err == nil {
		if string(saved) != string(fp[:]) {
			return "", ErrConflict
		}
		return ref, tx.Commit(ctx)
	}
	if !errors.Is(err, pgx.ErrNoRows) {
		return "", err
	}
	ref, err = s.allocateReference(ctx, tx, "voucher_event")
	if err != nil {
		return "", err
	}
	if _, err = tx.Exec(ctx, `INSERT INTO merchant_batches VALUES ($1,$2,$3,$4,$5,$6,$7,$8)`, s.Environment, s.Brand, p.Service, input.OperationID, key, fp[:], ref, s.now()); err != nil {
		return "", err
	}
	for i, member := range input.Items {
		itemRef, err := s.allocateReference(ctx, tx, "voucher_event")
		if err != nil {
			return "", err
		}
		if _, err = tx.Exec(ctx, `INSERT INTO merchant_batch_items VALUES ($1,$2,$3,$4,$5,$6,$7,$8,$9,$10,'pending',NULL,NULL)`,
			s.Environment, s.Brand, p.Service, input.OperationID, i, member.Route, member.Key, member.Input.OperationID, itemRef, member.Input); err != nil {
			return "", err
		}
	}
	if err = s.audit(ctx, tx, p, "batch.create", ref); err != nil {
		return "", err
	}
	return ref, tx.Commit(ctx)
}

func (s MerchantStore) Batch(ctx context.Context, p MerchantPrincipal, key string, input BatchInput, retryFailed bool) (BatchResult, error) {
	var result BatchResult
	ref, err := s.createBatch(ctx, p, key, input)
	if err != nil {
		return result, err
	}
	result.Reference = ref
	for i, member := range input.Items {
		var state string
		err = s.DB.QueryRow(ctx, `SELECT status FROM merchant_batch_items WHERE (environment,brand_id,service_id,batch_id,ordinal)=($1,$2,$3,$4,$5)`,
			s.Environment, s.Brand, p.Service, input.OperationID, i).Scan(&state)
		if err != nil {
			return result, err
		}
		if state == "completed" || state == "failed" && !retryFailed {
			continue
		}
		receipt, err := s.CommandMerchant(ctx, p, member.Route, member.Key, member.Input)
		if ctx.Err() != nil {
			return result, ctx.Err()
		}
		next := "completed"
		var resultBody *MerchantResult = &receipt
		var failure *string
		if err != nil {
			code := MerchantError(err)
			next = "failed"
			if code == "unavailable" {
				next = "pending"
			}
			resultBody, failure = nil, &code
		} else if receipt.State == "pending_funds" || receipt.State == "pending_review" || receipt.State == "held" {
			// The item command committed. Settlement status advances independently.
			next = "completed"
		}
		if _, err = s.DB.Exec(ctx, `UPDATE merchant_batch_items SET status=$6,result=$7,error_code=$8
            WHERE (environment,brand_id,service_id,batch_id,ordinal)=($1,$2,$3,$4,$5) AND status<>'completed'`,
			s.Environment, s.Brand, p.Service, input.OperationID, i, next, resultBody, failure); err != nil {
			return result, err
		}
	}
	rows, err := s.DB.Query(ctx, `SELECT reference,status,result,coalesce(error_code,'') FROM merchant_batch_items
        WHERE (environment,brand_id,service_id,batch_id)=($1,$2,$3,$4) ORDER BY ordinal`, s.Environment, s.Brand, p.Service, input.OperationID)
	if err != nil {
		return result, err
	}
	result.Items, err = pgx.CollectRows(rows, func(row pgx.CollectableRow) (BatchItemResult, error) {
		var item BatchItemResult
		var body []byte
		err := row.Scan(&item.Reference, &item.Status, &body, &item.Error)
		if err == nil && body != nil {
			item.Result = new(MerchantResult)
			err = json.Unmarshal(body, item.Result)
		}
		return item, err
	})
	for i := range result.Items {
		item := &result.Items[i]
		switch item.Status {
		case "completed":
			if item.Result != nil && (item.Result.State == "held" || item.Result.State == "pending_funds" || item.Result.State == "pending_review") {
				current, err := s.transactionForService(ctx, p.Service, item.Result.Reference)
				if err == nil {
					item.Result = &current
				}
				if item.Result.State == "completed" || item.Result.State == "cancelled" {
					result.Completed++
					continue
				}
				item.Status = "pending"
				result.Pending++
			} else {
				result.Completed++
			}
		case "failed":
			result.Failed++
		default:
			result.Pending++
		}
	}
	return result, err
}

func MerchantError(err error) string {
	switch {
	case errors.Is(err, ErrMerchantAuth):
		return "auth_required"
	case errors.Is(err, ErrMerchantScope), errors.Is(err, ErrRestricted):
		return "scope_denied"
	case errors.Is(err, ErrMissing):
		return "not_found"
	case errors.Is(err, ErrConflict):
		return "idempotency_conflict"
	case errors.Is(err, ErrOrderSettled):
		return "order_settled"
	case errors.Is(err, ErrStale), errors.Is(err, ErrConsumed):
		return "stale_preview"
	case errors.Is(err, ErrCheckoutVoucher):
		return "voucher_unavailable"
	case errors.Is(err, ErrFunds):
		return "insufficient_funds"
	case errors.Is(err, ErrRefundCapacity):
		return "refund_capacity"
	case errors.Is(err, ErrOutflowBlocked):
		return "outflow_blocked"
	case errors.Is(err, ErrLimit), errors.Is(err, ErrRate):
		return "limited"
	case errors.Is(err, ErrInvalid):
		return "amount_mismatch"
	default:
		return "unavailable"
	}
}
