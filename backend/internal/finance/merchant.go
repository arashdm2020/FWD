package finance

import (
	"context"
	"crypto/rand"
	"crypto/sha256"
	"encoding/base64"
	"encoding/json"
	"errors"
	"slices"
	"strings"
	"time"

	"github.com/jackc/pgx/v5"
)

const MerchantDemoService = "181cb738-4408-4310-b3f9-01e748df61db"

var (
	ErrMerchantAuth     = errors.New("auth_required")
	ErrMerchantScope    = errors.New("scope_denied")
	ErrOrderSettled     = errors.New("order_settled")
	ErrRefundCapacity   = errors.New("refund_capacity")
	ErrOutflowBlocked   = errors.New("outflow_blocked")
	ErrCheckoutVoucher  = errors.New("voucher_unavailable")
	merchantPermissions = []string{"read", "orders", "redeem", "issue", "withdraw", "refund", "batch"}
)

type MerchantStore struct{ VoucherStore }

type MerchantPrincipal struct {
	Service     string
	Actor       string
	Role        string
	permissions []string
}

func (p MerchantPrincipal) permits(permission string) bool {
	switch p.Role {
	case "manager":
		return true
	case "operator":
		return permission != "manage" && permission != "fund"
	case "observer":
		return permission == "read"
	case "reviewer":
		return permission == "read" || permission == "review"
	default:
		return slices.Contains(p.permissions, permission)
	}
}

type MerchantService struct {
	ID              string `json:"id"`
	Name            string `json:"name"`
	Role            string `json:"role,omitempty"`
	PartialRefunds  bool   `json:"partialRefunds"`
	SettlementRoute string `json:"settlementRoute"`
}

type MerchantCommand struct {
	RefundID        string `json:"refundId,omitempty"`
	OperationID     string `json:"operationId"`
	OrderKey        string `json:"orderKey,omitempty"`
	OrderID         string `json:"orderId,omitempty"`
	AuthorizationID string `json:"authorizationId,omitempty"`
	QuoteID         string `json:"quoteId,omitempty"`
	SettlementID    string `json:"settlementId,omitempty"`
	Amount          string `json:"amount,omitempty"`
	Currency        string `json:"currency,omitempty"`
	Recipient       string `json:"recipient,omitempty"`
	Evidence        string `json:"evidence,omitempty"`
}

type MerchantResult struct {
	OperationID   string `json:"operationId"`
	Reference     string `json:"reference"`
	State         string `json:"state"`
	Version       int    `json:"version"`
	PolicyVersion int    `json:"policyVersion,omitempty"`
	OrderID       string `json:"orderId,omitempty"`
	SettlementID  string `json:"settlementId,omitempty"`
	RefundID      string `json:"refundId,omitempty"`
	Currency      string `json:"currency,omitempty"`
	Gross         string `json:"gross,omitempty"`
	Fee           string `json:"fee,omitempty"`
	Net           string `json:"net,omitempty"`
	Reserved      string `json:"reserved,omitempty"`
	Missing       string `json:"missing,omitempty"`
	NextAction    string `json:"nextAction,omitempty"`
}

type merchantPolicy struct{ version, checkout, exit, orders, small int }
type merchantEffect struct {
	result    MerchantResult
	journal   journal
	aggregate string
	event     string
}

func (s MerchantStore) BrowserPrincipal(ctx context.Context, actor, service string) (MerchantPrincipal, error) {
	if !uuidPattern.MatchString(service) {
		return MerchantPrincipal{}, ErrMerchantScope
	}
	p := MerchantPrincipal{Service: strings.ToLower(service), Actor: actor}
	err := s.DB.QueryRow(ctx, `SELECT r.role FROM merchant_roles r JOIN merchant_services m
        ON (r.environment,r.brand_id,r.service_id)=(m.environment,m.brand_id,m.id)
        WHERE (r.environment,r.brand_id,r.service_id,r.user_id)=($1,$2,$3,$4) AND m.enabled`,
		s.Environment, s.Brand, p.Service, actor).Scan(&p.Role)
	if errors.Is(err, pgx.ErrNoRows) {
		return p, ErrMerchantScope
	}
	return p, err
}

func (s MerchantStore) Authenticate(ctx context.Context, token string) (MerchantPrincipal, error) {
	if s.Environment != "sandbox" || s.Keys == nil || !strings.HasPrefix(token, "fwd_sbx_") || len(token) != 51 {
		return MerchantPrincipal{}, ErrMerchantAuth
	}
	var p MerchantPrincipal
	digest := s.Keys.hmac("merchant-credential:v1", s.Environment+"/"+s.Brand, token)
	err := s.DB.QueryRow(ctx, `SELECT k.service_id::text,k.id::text,k.permissions
        FROM merchant_credentials k JOIN merchant_services m
        ON (k.environment,k.brand_id,k.service_id)=(m.environment,m.brand_id,m.id)
        WHERE (k.environment,k.brand_id,k.lookup)=($1,$2,$3) AND k.revoked_at IS NULL AND m.enabled`,
		s.Environment, s.Brand, digest).Scan(&p.Service, &p.Actor, &p.permissions)
	if errors.Is(err, pgx.ErrNoRows) {
		return p, ErrMerchantAuth
	}
	return p, err
}

func (s MerchantStore) authorize(ctx context.Context, tx pgx.Tx, p MerchantPrincipal, permission string) error {
	if !p.permits(permission) {
		return ErrMerchantScope
	}
	var allowed bool
	var err error
	if p.Role != "" {
		err = tx.QueryRow(ctx, `SELECT EXISTS (SELECT 1 FROM merchant_roles r JOIN merchant_services m
            ON (r.environment,r.brand_id,r.service_id)=(m.environment,m.brand_id,m.id)
            WHERE (r.environment,r.brand_id,r.service_id,r.user_id,r.role)=($1,$2,$3,$4,$5) AND m.enabled)`,
			s.Environment, s.Brand, p.Service, p.Actor, p.Role).Scan(&allowed)
	} else {
		err = tx.QueryRow(ctx, `SELECT EXISTS (SELECT 1 FROM merchant_credentials k JOIN merchant_services m
            ON (k.environment,k.brand_id,k.service_id)=(m.environment,m.brand_id,m.id)
            WHERE (k.environment,k.brand_id,k.service_id,k.id)=($1,$2,$3,$4)
            AND $5=ANY(k.permissions) AND k.revoked_at IS NULL AND m.enabled)`,
			s.Environment, s.Brand, p.Service, p.Actor, permission).Scan(&allowed)
	}
	if err == nil && !allowed {
		return ErrMerchantScope
	}
	return err
}

func (s MerchantStore) Services(ctx context.Context, actor string) ([]MerchantService, error) {
	rows, err := s.DB.Query(ctx, `SELECT m.id::text,m.name,r.role,m.partial_refunds,m.settlement_route
        FROM merchant_roles r JOIN merchant_services m ON (r.environment,r.brand_id,r.service_id)=(m.environment,m.brand_id,m.id)
        WHERE (r.environment,r.brand_id,r.user_id)=($1,$2,$3) AND m.enabled ORDER BY m.name,m.id`, s.Environment, s.Brand, actor)
	if err != nil {
		return nil, err
	}
	return pgx.CollectRows(rows, func(row pgx.CollectableRow) (MerchantService, error) {
		var item MerchantService
		err := row.Scan(&item.ID, &item.Name, &item.Role, &item.PartialRefunds, &item.SettlementRoute)
		return item, err
	})
}

func (s MerchantStore) policy(ctx context.Context, tx pgx.Tx) (merchantPolicy, error) {
	var p merchantPolicy
	err := tx.QueryRow(ctx, `SELECT version,checkout_bps,exit_bps,daily_orders,daily_small_change FROM merchant_policy
        WHERE (environment,brand_id)=($1,$2) ORDER BY version DESC LIMIT 1`, s.Environment, s.Brand).
		Scan(&p.version, &p.checkout, &p.exit, &p.orders, &p.small)
	if errors.Is(err, pgx.ErrNoRows) {
		return p, ErrPolicy
	}
	return p, err
}

func merchantPermission(route string) string {
	switch route {
	case "orders":
		return "orders"
	case "redemptions":
		return "redeem"
	case "vouchers":
		return "issue"
	case "withdrawals", "cancel-withdrawal":
		return "withdraw"
	case "refunds":
		return "refund"
	case "funding":
		return "fund"
	case "review-purchase":
		return "review"
	default:
		return ""
	}
}

func canonicalMerchantInput(input MerchantCommand) MerchantCommand {
	if amount, err := parseAmount(input.Amount); err == nil {
		input.Amount = decimal(amount)
	}
	input.OrderID = strings.ToLower(input.OrderID)
	input.AuthorizationID = strings.ToLower(input.AuthorizationID)
	input.QuoteID = strings.ToLower(input.QuoteID)
	input.SettlementID = strings.ToLower(input.SettlementID)
	return input
}

func (s MerchantStore) CommandMerchant(ctx context.Context, p MerchantPrincipal, route, key string, input MerchantCommand) (MerchantResult, error) {
	var out MerchantResult
	permission := merchantPermission(route)
	if permission == "" || !keyPattern.MatchString(key) || !keyPattern.MatchString(input.OperationID) {
		return out, ErrInvalid
	}
	input = canonicalMerchantInput(input)
	body, err := json.Marshal(input)
	if err != nil {
		return out, err
	}
	fp := sha256.Sum256(body)
	tx, err := s.begin(ctx)
	if err != nil {
		return out, err
	}
	defer tx.Rollback(ctx)
	if err = s.authorize(ctx, tx, p, permission); err != nil {
		return out, err
	}
	var savedRoute string
	var savedHash, savedResult []byte
	err = tx.QueryRow(ctx, `SELECT route,fingerprint,result FROM merchant_operations
        WHERE (environment,brand_id,service_id)=($1,$2,$3) AND (operation=$4 OR (route=$5 AND key=$6))
        ORDER BY (operation=$4) DESC LIMIT 1`, s.Environment, s.Brand, p.Service, input.OperationID, route, key).
		Scan(&savedRoute, &savedHash, &savedResult)
	if err == nil {
		if savedRoute != route || string(savedHash) != string(fp[:]) {
			return out, ErrConflict
		}
		err = json.Unmarshal(savedResult, &out)
		return out, err
	}
	if !errors.Is(err, pgx.ErrNoRows) {
		return out, err
	}
	policy, err := s.policy(ctx, tx)
	if err != nil {
		return out, err
	}
	now := s.now()
	effect, err := s.merchantAction(ctx, tx, p, route, input, policy, now)
	if err != nil {
		return out, err
	}
	out = effect.result
	out.OperationID = input.OperationID
	if out.PolicyVersion == 0 {
		out.PolicyVersion = policy.version
	}
	if out.Reference == "" {
		out.Reference = effect.journal.reference
		if out.Reference == "" {
			out.Reference, err = s.allocateReference(ctx, tx, "voucher_event")
			if err != nil {
				return out, err
			}
		}
	}
	if out.Version == 0 {
		out.Version = 1
	}
	if _, err = tx.Exec(ctx, `INSERT INTO merchant_operations VALUES ($1,$2,$3,$4,$5,$6,$7,$8,$9,$10)`,
		s.Environment, s.Brand, p.Service, input.OperationID, route, key, fp[:], out.Reference, out, now); err != nil {
		return out, err
	}
	if err = s.audit(ctx, tx, p, route, out.Reference); err != nil {
		return out, err
	}
	aggreg := effect.aggregate
	if aggreg == "" {
		aggreg = out.Reference
	}
	event := effect.event
	if event == "" {
		event = "merchant." + route
	}
	if err = s.merchantEvent(ctx, tx, p.Service, aggreg, event, out, effect.journal, now); err != nil {
		return out, err
	}
	return out, tx.Commit(ctx)
}

func (s MerchantStore) audit(ctx context.Context, tx pgx.Tx, p MerchantPrincipal, action, subject string) error {
	_, err := tx.Exec(ctx, `INSERT INTO merchant_audit (environment,brand_id,service_id,actor,action,subject) VALUES ($1,$2,$3,$4,$5,$6)`,
		s.Environment, s.Brand, p.Service, p.Actor, action, subject)
	return err
}

type MerchantCredential struct {
	ID          string     `json:"id"`
	Label       string     `json:"label"`
	Permissions []string   `json:"permissions"`
	Created     time.Time  `json:"createdAt"`
	Revoked     *time.Time `json:"revokedAt,omitempty"`
	Secret      string     `json:"secret,omitempty"`
}

func (s MerchantStore) Credentials(ctx context.Context, p MerchantPrincipal) ([]MerchantCredential, error) {
	if !p.permits("manage") {
		return nil, ErrMerchantScope
	}
	rows, err := s.DB.Query(ctx, `SELECT id::text,label,permissions,created_at,revoked_at FROM merchant_credentials
        WHERE (environment,brand_id,service_id)=($1,$2,$3) ORDER BY created_at DESC,id LIMIT 100`, s.Environment, s.Brand, p.Service)
	if err != nil {
		return nil, err
	}
	return pgx.CollectRows(rows, func(row pgx.CollectableRow) (MerchantCredential, error) {
		var item MerchantCredential
		err := row.Scan(&item.ID, &item.Label, &item.Permissions, &item.Created, &item.Revoked)
		return item, err
	})
}

func (s MerchantStore) ChangeCredential(ctx context.Context, p MerchantPrincipal, action, id, label string, permissions []string) (MerchantCredential, error) {
	var result MerchantCredential
	if action != "issue" && action != "rotate" && action != "revoke" || action != "issue" && !uuidPattern.MatchString(id) {
		return result, ErrInvalid
	}
	tx, err := s.begin(ctx)
	if err != nil {
		return result, err
	}
	defer tx.Rollback(ctx)
	if err = s.authorize(ctx, tx, p, "manage"); err != nil {
		return result, err
	}
	var previous *string
	if action != "issue" {
		previous = &id
		err = tx.QueryRow(ctx, `UPDATE merchant_credentials SET revoked_at=$5
            WHERE (environment,brand_id,service_id,id)=($1,$2,$3,$4) AND revoked_at IS NULL
            RETURNING id::text,label,permissions,created_at,revoked_at`, s.Environment, s.Brand, p.Service, id, s.now()).
			Scan(&result.ID, &result.Label, &result.Permissions, &result.Created, &result.Revoked)
		if errors.Is(err, pgx.ErrNoRows) {
			return result, ErrMissing
		}
		if err != nil {
			return result, err
		}
		if action == "rotate" {
			label, permissions = result.Label, result.Permissions
		}
	}
	if action != "revoke" {
		label = strings.TrimSpace(label)
		if len(label) == 0 || len(label) > 80 || len(permissions) == 0 || len(permissions) > len(merchantPermissions) {
			return result, ErrInvalid
		}
		unique := make(map[string]bool, len(permissions))
		for _, perm := range permissions {
			if unique[perm] || !slices.Contains(merchantPermissions, perm) {
				return result, ErrInvalid
			}
			unique[perm] = true
		}
		var entropy [32]byte
		rand.Read(entropy[:])
		result = MerchantCredential{Label: label, Permissions: permissions, Secret: "fwd_sbx_" + base64.RawURLEncoding.EncodeToString(entropy[:])}
		digest := s.Keys.hmac("merchant-credential:v1", s.Environment+"/"+s.Brand, result.Secret)
		err = tx.QueryRow(ctx, `INSERT INTO merchant_credentials (environment,brand_id,service_id,lookup,label,permissions,created_by,rotated_from)
            VALUES ($1,$2,$3,$4,$5,$6,$7,$8) RETURNING id::text,created_at`, s.Environment, s.Brand, p.Service, digest, label, permissions, p.Actor, previous).
			Scan(&result.ID, &result.Created)
		if err != nil {
			return result, err
		}
	}
	if err = s.audit(ctx, tx, p, "credential."+action, result.ID); err != nil {
		return result, err
	}
	if err = tx.Commit(ctx); err != nil {
		return MerchantCredential{}, err
	}
	return result, nil
}
