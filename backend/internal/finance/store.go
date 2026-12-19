package finance

import (
	"context"
	"crypto/sha256"
	"encoding/json"
	"errors"
	"regexp"
	"strings"
	"time"

	"github.com/arashdm2020/FWD/backend/internal/identity"
	"github.com/jackc/pgx/v5"
	"github.com/jackc/pgx/v5/pgxpool"
)

var (
	ErrInvalid       = errors.New("invalid_transfer")
	ErrMissing       = errors.New("not_found")
	ErrFunds         = errors.New("insufficient_funds")
	ErrStale         = errors.New("stale_preview")
	ErrConsumed      = errors.New("preview_consumed")
	ErrConflict      = errors.New("idempotency_conflict")
	ErrPolicy        = errors.New("policy_unavailable")
	ErrLimit         = errors.New("usage_limit")
	uuidPattern      = regexp.MustCompile(`(?i)^[a-f0-9]{8}-[a-f0-9]{4}-[a-f0-9]{4}-[a-f0-9]{4}-[a-f0-9]{12}$`)
	usernamePattern  = regexp.MustCompile(`^[A-Za-z][A-Za-z0-9_]{2,31}$`)
	keyPattern       = regexp.MustCompile(`^[a-zA-Z0-9._-]{1,100}$`)
	referencePattern = regexp.MustCompile(`^TR-[0-9A-HJKMNP-TV-Z]{8}-[0-9A-HJKMNP-TV-Z]{3}-[0-9A-HJKMNP-TV-Z]{2}-[0-9A-HJKMNP-TV-Z]{5}$`)
)

type Store struct {
	DB *pgxpool.Pool
	identity.Scope
}

type Balance struct {
	Currency  string `json:"currency"`
	Available string `json:"available"`
	Reserved  string `json:"reserved"`
}

type Party struct {
	ID          string `json:"id"`
	Username    string `json:"username"`
	DisplayName string `json:"displayName"`
}

type Quote struct {
	ID            string    `json:"id"`
	Recipient     Party     `json:"recipient"`
	Currency      string    `json:"currency"`
	Tier          string    `json:"tier"`
	Principal     string    `json:"principal"`
	Fee           string    `json:"fee"`
	Total         string    `json:"total"`
	Net           string    `json:"net"`
	PolicyVersion int       `json:"policyVersion"`
	ExpiresAt     time.Time `json:"expiresAt"`
}

type Receipt struct {
	Reference     string    `json:"reference"`
	Sender        Party     `json:"sender"`
	Recipient     Party     `json:"recipient"`
	Currency      string    `json:"currency"`
	Tier          string    `json:"tier"`
	Principal     string    `json:"principal"`
	Fee           string    `json:"fee"`
	Total         string    `json:"total"`
	Net           string    `json:"net"`
	PolicyVersion int       `json:"policyVersion"`
	OccurredAt    time.Time `json:"occurredAt"`
}

type policy struct {
	version, standard, vip                   int
	issuance, withdrawal, verifiedWithdrawal int64
}

func (s Store) activePolicy(ctx context.Context, tx pgx.Tx) (policy, error) {
	var p policy
	err := tx.QueryRow(ctx, `SELECT p.version,p.standard_bps,p.vip_bps,p.issuance_unverified,p.withdrawal_unverified,p.withdrawal_verified
        FROM active_financial_policies a JOIN financial_policies p USING (environment,brand_id,version)
        WHERE (a.environment,a.brand_id)=($1,$2) FOR SHARE OF a`, s.Environment, s.Brand).
		Scan(&p.version, &p.standard, &p.vip, &p.issuance, &p.withdrawal, &p.verifiedWithdrawal)
	if errors.Is(err, pgx.ErrNoRows) {
		return p, ErrPolicy
	}
	return p, err
}

func (p policy) rate(tier string) int {
	if tier == "vip" {
		return p.vip
	}
	return p.standard
}

func (s Store) Wallet(ctx context.Context, actor string) ([]Balance, error) {
	rows, err := s.DB.Query(ctx, `SELECT a.currency,a.balance-a.reserved,a.reserved FROM ledger_accounts a
        JOIN wallets w ON (a.environment,a.brand_id,a.owner_id)=(w.environment,w.brand_id,w.user_id)
        WHERE (a.environment,a.brand_id,a.owner_id)=($1,$2,$3) AND w.enabled
        AND a.purpose='wallet'
        AND a.service_id IS NULL
        ORDER BY a.currency DESC`, s.Environment, s.Brand, actor)
	if err != nil {
		return nil, err
	}
	defer rows.Close()
	result := make([]Balance, 0, 2)
	for rows.Next() {
		var row Balance
		var available, reserved int64
		if err := rows.Scan(&row.Currency, &available, &reserved); err != nil {
			return nil, err
		}
		row.Available, row.Reserved = decimal(available), decimal(reserved)
		result = append(result, row)
	}
	return result, rows.Err()
}

type queryer interface {
	QueryRow(context.Context, string, ...any) pgx.Row
}

func (s Store) resolve(ctx context.Context, db queryer, actor, recipient string) (Party, error) {
	recipient = strings.TrimSpace(recipient)
	if strings.HasPrefix(recipient, "@") {
		recipient = strings.TrimPrefix(recipient, "@")
	}
	if !uuidPattern.MatchString(recipient) && !usernamePattern.MatchString(recipient) {
		return Party{}, ErrInvalid
	}
	var party Party
	err := db.QueryRow(ctx, `SELECT u.id::text,u.username,u.display_name FROM users u
        JOIN wallets w ON (u.environment,u.brand_id,u.id)=(w.environment,w.brand_id,w.user_id)
        WHERE (u.environment,u.brand_id)=($1,$2) AND w.enabled
        AND (u.username_key=$3 OR u.id::text=$3)`, s.Environment, s.Brand, strings.ToLower(recipient)).
		Scan(&party.ID, &party.Username, &party.DisplayName)
	if errors.Is(err, pgx.ErrNoRows) {
		return party, ErrMissing
	}
	if err == nil && party.ID == actor {
		return party, ErrInvalid
	}
	return party, err
}

func (s Store) Resolve(ctx context.Context, actor, recipient string) (Party, error) {
	return s.resolve(ctx, s.DB, actor, recipient)
}

func supportedCurrency(currency string) bool { return currency == "USD" || currency == "EUR" }

func (s Store) Preview(ctx context.Context, actor, recipientID, currency, value string) (Quote, error) {
	if s.Environment == "production" {
		return Quote{}, ErrInvalid
	}
	amount, err := parseAmount(value)
	if err != nil || !supportedCurrency(currency) || !uuidPattern.MatchString(recipientID) {
		return Quote{}, ErrInvalid
	}
	tx, err := s.DB.Begin(ctx)
	if err != nil {
		return Quote{}, err
	}
	defer tx.Rollback(ctx)
	recipient, err := s.resolve(ctx, tx, actor, recipientID)
	if err != nil {
		return Quote{}, err
	}
	var tier string
	err = tx.QueryRow(ctx, `SELECT fwd_tier(environment,brand_id,user_id,clock_timestamp()) FROM wallets WHERE (environment,brand_id,user_id)=($1,$2,$3) AND enabled`,
		s.Environment, s.Brand, actor).Scan(&tier)
	if errors.Is(err, pgx.ErrNoRows) {
		return Quote{}, ErrMissing
	}
	if err != nil {
		return Quote{}, err
	}
	p, err := s.activePolicy(ctx, tx)
	if err != nil {
		return Quote{}, err
	}
	fee, total, err := charge(amount, p.rate(tier))
	if err != nil {
		return Quote{}, err
	}
	quote := Quote{Recipient: recipient, Currency: currency, Tier: tier, Principal: decimal(amount), Fee: decimal(fee), Total: decimal(total), Net: decimal(amount), PolicyVersion: p.version}
	err = tx.QueryRow(ctx, `INSERT INTO transfer_previews (environment,brand_id,actor_id,recipient_id,currency,tier,principal,fee,total,net,policy_version,expires_at)
        VALUES ($1,$2,$3,$4,$5,$6,$7,$8,$9,$7,$10,clock_timestamp()+interval '5 minutes')
        RETURNING id::text,expires_at`, s.Environment, s.Brand, actor, recipient.ID, currency, tier, amount, fee, total, p.version).
		Scan(&quote.ID, &quote.ExpiresAt)
	if err != nil {
		return Quote{}, err
	}
	quote.ExpiresAt = quote.ExpiresAt.UTC()
	return quote, tx.Commit(ctx)
}

func (s Store) Confirm(ctx context.Context, actor, preview, key string) (Receipt, error) {
	if s.Environment == "production" {
		return Receipt{}, ErrInvalid
	}
	if !uuidPattern.MatchString(preview) || !keyPattern.MatchString(key) {
		return Receipt{}, ErrInvalid
	}
	preview = strings.ToLower(preview)
	fingerprint := sha256.Sum256([]byte(preview))
	tx, err := s.DB.Begin(ctx)
	if err != nil {
		return Receipt{}, err
	}
	defer tx.Rollback(ctx)
	// Serialize this actor's confirmations before looking up durable results.
	var actorID string
	err = tx.QueryRow(ctx, `SELECT id::text FROM users WHERE (environment,brand_id,id)=($1,$2,$3) FOR UPDATE`,
		s.Environment, s.Brand, actor).Scan(&actorID)
	if err != nil {
		return Receipt{}, err
	}
	var savedFingerprint, saved []byte
	err = tx.QueryRow(ctx, `SELECT fingerprint,result FROM operation_results
        WHERE (environment,brand_id,actor_id,command,key)=($1,$2,$3,'transfer',$4)`,
		s.Environment, s.Brand, actor, key).Scan(&savedFingerprint, &saved)
	if err == nil {
		if string(savedFingerprint) != string(fingerprint[:]) {
			return Receipt{}, ErrConflict
		}
		var receipt Receipt
		err := json.Unmarshal(saved, &receipt)
		return receipt, err
	}
	if !errors.Is(err, pgx.ErrNoRows) {
		return Receipt{}, err
	}

	receipt, journalID, err := s.confirmNew(ctx, tx, actor, preview)
	if err != nil {
		return Receipt{}, err
	}
	result, err := json.Marshal(receipt)
	if err != nil {
		return Receipt{}, err
	}
	if _, err = tx.Exec(ctx, `INSERT INTO operation_results VALUES ($1,$2,$3,'transfer',$4,$5,$6,$7)`,
		s.Environment, s.Brand, actor, key, fingerprint[:], journalID, result); err != nil {
		return Receipt{}, err
	}
	if _, err = tx.Exec(ctx, `INSERT INTO financial_outbox (environment,brand_id,journal_id,event_type,payload)
        VALUES ($1,$2,$3,'balance_transfer.posted',jsonb_build_object('reference',$4::text,'version',1))`,
		s.Environment, s.Brand, journalID, receipt.Reference); err != nil {
		return Receipt{}, err
	}
	return receipt, tx.Commit(ctx)
}

func (s Store) confirmNew(ctx context.Context, tx pgx.Tx, actor, preview string) (Receipt, string, error) {
	var recipient, currency, tier string
	var principal, fee, total, net int64
	var version int
	var expires time.Time
	var consumed bool
	err := tx.QueryRow(ctx, `SELECT p.recipient_id::text,p.currency,p.tier,p.principal,p.fee,p.total,p.net,p.policy_version,p.expires_at,t.journal_id IS NOT NULL
        FROM transfer_previews p LEFT JOIN transfers t ON (p.environment,p.brand_id,p.id)=(t.environment,t.brand_id,t.preview_id)
        WHERE (p.environment,p.brand_id,p.actor_id,p.id)=($1,$2,$3,$4)`,
		s.Environment, s.Brand, actor, preview).Scan(&recipient, &currency, &tier, &principal, &fee, &total, &net, &version, &expires, &consumed)
	if errors.Is(err, pgx.ErrNoRows) {
		return Receipt{}, "", ErrMissing
	}
	if err != nil {
		return Receipt{}, "", err
	}
	if consumed {
		return Receipt{}, "", ErrConsumed
	}
	p, err := s.activePolicy(ctx, tx)
	if errors.Is(err, ErrPolicy) {
		return Receipt{}, "", ErrStale
	}
	if err != nil {
		return Receipt{}, "", err
	}
	var lockedTier string
	err = tx.QueryRow(ctx, `SELECT fwd_tier(sender.environment,sender.brand_id,sender.user_id,clock_timestamp()) FROM wallets sender JOIN wallets recipient USING (environment,brand_id)
        WHERE (sender.environment,sender.brand_id,sender.user_id,recipient.user_id)=($1,$2,$3,$4)
        AND sender.enabled AND recipient.enabled FOR SHARE OF sender,recipient`,
		s.Environment, s.Brand, actor, recipient).Scan(&lockedTier)
	if errors.Is(err, pgx.ErrNoRows) {
		return Receipt{}, "", ErrStale
	}
	if err != nil {
		return Receipt{}, "", err
	}
	currentFee, currentTotal, err := charge(principal, p.rate(lockedTier))
	if err != nil || p.version != version || tier != lockedTier || fee != currentFee || total != currentTotal || net != principal {
		return Receipt{}, "", ErrStale
	}

	accounts, err := s.lockTransferAccounts(ctx, tx, actor, recipient, currency)
	if err != nil {
		return Receipt{}, "", err
	}
	var valid bool
	if err = tx.QueryRow(ctx, `SELECT clock_timestamp() < $1::timestamptz
        AND fwd_tier($2,$3,$4,clock_timestamp())=$5`, expires, s.Environment, s.Brand, actor, tier).Scan(&valid); err != nil {
		return Receipt{}, "", err
	}
	if !valid {
		return Receipt{}, "", ErrStale
	}
	if accounts.available < total {
		return Receipt{}, "", ErrFunds
	}
	entries := []posting{{accounts.sender, currency, "debit", total}, {accounts.recipient, currency, "credit", net}}
	if fee > 0 {
		entries = append(entries, posting{accounts.fee, currency, "credit", fee})
	}
	posted, err := s.post(ctx, tx, "transfer", nil, entries)
	if err != nil {
		return Receipt{}, "", err
	}
	if _, err = tx.Exec(ctx, `INSERT INTO transfers VALUES ($1,$2,$3,$4)`, s.Environment, s.Brand, posted.id, preview); err != nil {
		return Receipt{}, "", err
	}
	receipt, err := scanReceipt(tx.QueryRow(ctx, receiptSQL+` AND j.id=$4`, s.Environment, s.Brand, actor, posted.id))
	return receipt, posted.id, err
}

type transferAccounts struct {
	sender, recipient, fee string
	available              int64
}

func (s Store) lockTransferAccounts(ctx context.Context, tx pgx.Tx, actor, recipient, currency string) (transferAccounts, error) {
	var result transferAccounts
	rows, err := tx.Query(ctx, `SELECT id::text,coalesce(owner_id::text,''),balance-reserved FROM ledger_accounts
        WHERE (environment,brand_id,currency)=($1,$2,$3)
            AND service_id IS NULL
            AND (
                (purpose='wallet' AND owner_id IN ($4,$5))
                OR (purpose='fee' AND owner_id IS NULL)
            )
            ORDER BY id FOR UPDATE`,
		s.Environment, s.Brand, currency, actor, recipient)
	if err != nil {
		return result, err
	}
	defer rows.Close()
	for rows.Next() {
		var id, owner string
		var available int64
		if err := rows.Scan(&id, &owner, &available); err != nil {
			return result, err
		}
		switch owner {
		case actor:
			result.sender, result.available = id, available
		case recipient:
			result.recipient = id
		default:
			result.fee = id
		}
	}
	if err := rows.Err(); err != nil {
		return result, err
	}
	if result.sender == "" || result.recipient == "" || result.fee == "" {
		return result, ErrPolicy
	}
	return result, nil
}

const receiptSQL = `SELECT j.reference,s.id::text,s.username,s.display_name,r.id::text,r.username,r.display_name,
    p.currency,p.tier,p.principal,p.fee,p.total,p.net,p.policy_version,j.occurred_at
    FROM transfers t JOIN journals j ON (t.environment,t.brand_id,t.journal_id)=(j.environment,j.brand_id,j.id)
    JOIN transfer_previews p ON (t.environment,t.brand_id,t.preview_id)=(p.environment,p.brand_id,p.id)
    JOIN users s ON (p.environment,p.brand_id,p.actor_id)=(s.environment,s.brand_id,s.id)
    JOIN users r ON (p.environment,p.brand_id,p.recipient_id)=(r.environment,r.brand_id,r.id)
    WHERE (t.environment,t.brand_id)=($1,$2) AND $3 IN (p.actor_id,p.recipient_id) AND j.posted`

func scanReceipt(row pgx.Row) (Receipt, error) {
	var r Receipt
	var principal, fee, total, net int64
	err := row.Scan(&r.Reference, &r.Sender.ID, &r.Sender.Username, &r.Sender.DisplayName, &r.Recipient.ID, &r.Recipient.Username, &r.Recipient.DisplayName,
		&r.Currency, &r.Tier, &principal, &fee, &total, &net, &r.PolicyVersion, &r.OccurredAt)
	r.Principal, r.Fee, r.Total, r.Net = decimal(principal), decimal(fee), decimal(total), decimal(net)
	r.OccurredAt = r.OccurredAt.UTC()
	return r, err
}

func (s Store) Activity(ctx context.Context, actor, search string) ([]Receipt, error) {
	if len(search) > 24 {
		return nil, ErrInvalid
	}
	rows, err := s.DB.Query(ctx, receiptSQL+` AND strpos(j.reference,$4)>0 ORDER BY j.occurred_at DESC,j.id LIMIT 50`,
		s.Environment, s.Brand, actor, strings.ToUpper(strings.TrimSpace(search)))
	if err != nil {
		return nil, err
	}
	return pgx.CollectRows(rows, func(row pgx.CollectableRow) (Receipt, error) {
		return scanReceipt(row)
	})
}

func (s Store) Receipt(ctx context.Context, actor, ref string) (Receipt, error) {
	if !referencePattern.MatchString(ref) {
		return Receipt{}, ErrMissing
	}
	receipt, err := scanReceipt(s.DB.QueryRow(ctx, receiptSQL+` AND j.reference=$4`, s.Environment, s.Brand, actor, ref))
	if errors.Is(err, pgx.ErrNoRows) {
		return Receipt{}, ErrMissing
	}
	return receipt, err
}
