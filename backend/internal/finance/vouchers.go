package finance

import (
	"context"
	"encoding/json"
	"errors"
	"regexp"
	"strings"
	"time"

	"github.com/jackc/pgx/v5"
)

var (
	ErrRestricted = errors.New("voucher_restricted")
	ErrRate       = errors.New("voucher_rate_limited")
	ErrStepUp     = errors.New("voucher_step_up_required")
	ErrWindow     = errors.New("voucher_window_closed")
	codePattern   = regexp.MustCompile(`^FWD-([0-9A-HJKMNP-TV-Z]{15}|[0-9A-HJKMNP-TV-Z]{8}-VIP-[0-9A-HJKMNP-TV-Z]{7})-[0-9A-HJKMNP-TV-Z]{4}$`)
)

type VoucherStore struct {
	Store
	Keys             *VoucherKeys
	Keyring          *VoucherKeyring
	DispatchDisabled bool
	DirectPayout     *SandboxDirectPayout
	Clock            func() time.Time
}

func (s VoucherStore) now() time.Time {
	if s.Clock != nil {
		return s.Clock().UTC().Truncate(time.Microsecond)
	}
	return time.Now().UTC().Truncate(time.Microsecond)
}

type Voucher struct {
	ID            string    `json:"id"`
	Root          string    `json:"root"`
	Parent        *string   `json:"parent,omitempty"`
	Owner         string    `json:"-"`
	Issuer        string    `json:"-"`
	Beneficiary   string    `json:"-"`
	Amount        string    `json:"amount"`
	Currency      string    `json:"currency"`
	Kind          string    `json:"kind"`
	State         string    `json:"state"`
	Masked        string    `json:"masked"`
	Expires       time.Time `json:"expiresAt"`
	Depth         int       `json:"depth"`
	Transfers     int       `json:"transfers"`
	Version       int64     `json:"version"`
	Locked        bool      `json:"locked"`
	Blocked       bool      `json:"restricted"`
	Offered       bool      `json:"offered"`
	RefundPending bool      `json:"refundPending"`
	value         int64
}

type VoucherCommand struct {
	Action    string `json:"action"`
	VoucherID string `json:"voucherId,omitempty"`
	RelatedID string `json:"relatedId,omitempty"`
	Currency  string `json:"currency,omitempty"`
	Amount    string `json:"amount,omitempty"`
	Kind      string `json:"kind,omitempty"`
	Days      int    `json:"days,omitempty"`
	Weights   []int  `json:"weights,omitempty"`
	Code      string `json:"code,omitempty"`
}

type VoucherResult struct {
	Codes     []string `json:"codes,omitempty"`
	Code      string   `json:"code,omitempty"`
	Reference string   `json:"reference"`
	VoucherID string   `json:"voucherId"`
	RelatedID string   `json:"relatedId,omitempty"`
	Children  []string `json:"children,omitempty"`
	Fee       string   `json:"fee,omitempty"`
	Net       string   `json:"net,omitempty"`
	Source    string   `json:"source,omitempty"`
	Savings   string   `json:"savings,omitempty"`
	Status    string   `json:"status"`
}

type voucherEffect struct {
	voucher Voucher
	result  VoucherResult
	journal journal
	other   *string
}

func (s VoucherStore) begin(ctx context.Context) (pgx.Tx, error) {
	if s.Environment != "sandbox" || s.Keys == nil {
		return nil, ErrPolicy
	}
	tx, err := s.DB.Begin(ctx)
	if err != nil {
		return nil, err
	}
	// A scoped row lock orders lifecycle, entitlement, and scheduler changes.
	// Phase 2 commands lock ledger accounts in the same UUID order as voucher postings.
	var brand string
	err = tx.QueryRow(ctx, `SELECT id FROM brands WHERE (environment,id)=($1,$2) FOR NO KEY UPDATE`,
		s.Environment, s.Brand).Scan(&brand)
	if err != nil {
		tx.Rollback(ctx)
		return nil, err
	}
	return tx, nil
}

const voucherSelect = `SELECT v.id::text,v.root_id::text,v.parent_id::text,v.owner_id::text,v.issuer_id::text,v.beneficiary_id::text,
    v.amount,v.currency,v.kind,v.state,v.masked,v.expires_at,v.depth,v.transfer_count,v.version,v.owner_locked,v.admin_blocked,
    EXISTS (SELECT 1 FROM voucher_offers o WHERE (o.environment,o.brand_id,o.voucher_id)=(v.environment,v.brand_id,v.id)
        AND o.status='open' AND o.deadline>$3),
    EXISTS (SELECT 1 FROM voucher_refunds r WHERE (r.environment,r.brand_id,r.voucher_id)=(v.environment,v.brand_id,v.id) AND r.journal_id IS NULL)
    FROM vouchers v WHERE (v.environment,v.brand_id)=($1,$2)`

func scanVoucher(row pgx.Row, now time.Time) (Voucher, error) {
	var v Voucher
	err := row.Scan(&v.ID, &v.Root, &v.Parent, &v.Owner, &v.Issuer, &v.Beneficiary, &v.value, &v.Currency, &v.Kind, &v.State, &v.Masked,
		&v.Expires, &v.Depth, &v.Transfers, &v.Version, &v.Locked, &v.Blocked, &v.Offered, &v.RefundPending)
	if errors.Is(err, pgx.ErrNoRows) {
		return v, ErrMissing
	}
	v.Amount, v.Expires = decimal(v.value), v.Expires.UTC()
	if v.State == "active" && !now.Before(v.Expires) {
		v.State = "expired"
	}
	if v.State == "expired" && !v.RefundPending && !now.Before(v.Expires.Add(168*time.Hour)) {
		v.State = "unclaimed"
	}
	return v, err
}

func (s VoucherStore) load(ctx context.Context, tx pgx.Tx, id string, now time.Time) (Voucher, error) {
	if !uuidPattern.MatchString(id) {
		return Voucher{}, ErrInvalid
	}
	return scanVoucher(tx.QueryRow(ctx, voucherSelect+` AND v.id=$4 FOR UPDATE OF v`, s.Environment, s.Brand, now, id), now)
}

func (s VoucherStore) List(ctx context.Context, actor string) ([]Voucher, error) {
	now := s.now()
	rows, err := s.DB.Query(ctx, voucherSelect+` AND v.owner_id=$4 ORDER BY v.expires_at DESC,v.id LIMIT 200`, s.Environment, s.Brand, now, actor)
	if err != nil {
		return nil, err
	}
	return pgx.CollectRows(rows, func(row pgx.CollectableRow) (Voucher, error) { return scanVoucher(row, now) })
}

func (s VoucherStore) create(ctx context.Context, tx pgx.Tx, v Voucher) (Voucher, error) {
	if v.ID == "" {
		if err := tx.QueryRow(ctx, "SELECT gen_random_uuid()::text").Scan(&v.ID); err != nil {
			return v, err
		}
	}
	if v.Root == "" {
		v.Root = v.ID
	}
	version, keys, err := s.activeVoucherKeys()
	if err != nil {
		return v, err
	}
	for range 4 {
		code := voucherCode(v.Kind)
		digest := keys.digest(s.Environment+"/"+s.Brand, code)
		envelope, err := keys.encrypt(code, digest)
		if err != nil {
			return v, err
		}
		v.Masked = "FWD-••••-" + code[len(code)-4:]
		err = tx.QueryRow(ctx, `INSERT INTO vouchers
            (environment,brand_id,id,owner_id,beneficiary_id,issuer_id,root_id,parent_id,amount,currency,kind,expires_at,
             depth,transfer_count,key_version,digest,envelope,masked)
            VALUES ($1,$2,$3,$4,$5,$6,$7,$8,$9,$10,$11,$12,$13,$14,$15,$16,$17,$18)
            ON CONFLICT (environment,brand_id,key_version,digest) DO NOTHING RETURNING id::text`,
			s.Environment, s.Brand, v.ID, v.Owner, v.Beneficiary, v.Issuer, v.Root, v.Parent, v.value, v.Currency, v.Kind, v.Expires,
			v.Depth, v.Transfers, version, digest, envelope, v.Masked).Scan(&v.ID)
		if errors.Is(err, pgx.ErrNoRows) {
			continue
		}
		if err != nil {
			return v, err
		}
		_, err = tx.Exec(ctx, `INSERT INTO voucher_notices (environment,brand_id,voucher_id,kind,due_at)
            SELECT $1,$2,$3,kind,$4::timestamptz+lag FROM (VALUES ('expires_72h',interval '-72 hours'),('expires_24h',interval '-24 hours'),
            ('expired',interval '0'),('refund_48h',interval '120 hours'),('refund_6h',interval '162 hours')) AS reminders(kind,lag)`, s.Environment, s.Brand, v.ID, v.Expires)
		return v, err
	}
	return v, errors.New("voucher allocation failed")
}

func (s VoucherStore) setState(ctx context.Context, tx pgx.Tx, v Voucher, state string) error {
	_, err := tx.Exec(ctx, `UPDATE vouchers SET state=$4,version=version+1 WHERE (environment,brand_id,id)=($1,$2,$3)`,
		s.Environment, s.Brand, v.ID, state)
	return err
}

func (v Voucher) spendable(allowOffer bool) error {
	if v.State != "active" {
		return ErrConsumed
	}
	if v.Locked || v.Blocked || (v.Offered && !allowOffer) {
		return ErrRestricted
	}
	return nil
}

func (s VoucherStore) Command(ctx context.Context, actor, session, key string, input VoucherCommand) (VoucherResult, error) {
	if !keyPattern.MatchString(key) {
		return VoucherResult{}, ErrInvalid
	}
	input.VoucherID = strings.ToLower(input.VoucherID)
	input.RelatedID = strings.ToLower(input.RelatedID)
	input.Code = strings.ToUpper(strings.TrimSpace(input.Code))
	intentKeys, err := s.voucherKeysForVersion(1)
	if err != nil {
		return VoucherResult{}, err
	}
	canonical, err := json.Marshal(input)
	if err != nil {
		return VoucherResult{}, err
	}
	sum := intentKeys.hmac("voucher-intent:v1", s.Environment+"/"+s.Brand, string(canonical))
	tx, err := s.begin(ctx)
	if err != nil {
		return VoucherResult{}, err
	}
	defer tx.Rollback(ctx)
	var seen, record []byte
	err = tx.QueryRow(ctx, `SELECT fingerprint,result FROM voucher_results
        WHERE (environment,brand_id,actor_id,action,key)=($1,$2,$3,$4,$5)`, s.Environment, s.Brand, actor, input.Action, key).Scan(&seen, &record)
	if err == nil {
		if string(seen) != string(sum) {
			return VoucherResult{}, ErrConflict
		}
		var result VoucherResult
		err = json.Unmarshal(record, &result)
		return result, err
	}
	if !errors.Is(err, pgx.ErrNoRows) {
		return VoucherResult{}, err
	}
	now := s.now()
	effect, err := s.execute(ctx, tx, actor, session, input, now)
	if err != nil {
		return VoucherResult{}, err
	}
	result, err := s.event(ctx, tx, actor, input.Action, effect, now)
	if err != nil {
		return VoucherResult{}, err
	}
	if _, err = tx.Exec(ctx, `INSERT INTO voucher_results VALUES ($1,$2,$3,$4,$5,$6,$7)`,
		s.Environment, s.Brand, actor, input.Action, key, sum, result); err != nil {
		return VoucherResult{}, err
	}
	return result, tx.Commit(ctx)
}

func (s VoucherStore) event(ctx context.Context, tx pgx.Tx, actor, action string, effect voucherEffect, now time.Time) (VoucherResult, error) {
	r := effect.result
	r.VoucherID = effect.voucher.ID
	var journalID *string
	if effect.journal.id != "" {
		journalID = &effect.journal.id
		r.Reference = effect.journal.reference
	}
	if journalID == nil {
		ref, err := s.allocateReference(ctx, tx, "voucher_event")
		if err != nil {
			return r, err
		}
		r.Reference = ref
	}
	_, err := tx.Exec(ctx, `INSERT INTO voucher_events VALUES ($1,$2,$3,$4,$5,$6,$7,$8,$9,$10)`,
		s.Environment, s.Brand, r.Reference, r.VoucherID, actor, effect.other, action, journalID, now, r)
	if err != nil {
		return r, err
	}
	if journalID != nil {
		_, err = tx.Exec(ctx, `INSERT INTO financial_outbox (environment,brand_id,journal_id,event_type,payload)
            VALUES ($1,$2,$3,$4,$5)`, s.Environment, s.Brand, *journalID, "voucher."+action, r)
	}
	return r, err
}

type voucherAccounts struct {
	wallet, control, fee string
	available            int64
}

func (s VoucherStore) accounts(ctx context.Context, tx pgx.Tx, actor, currency string) (voucherAccounts, error) {
	var out voucherAccounts
	rows, err := tx.Query(ctx, `SELECT id::text,purpose,balance-reserved FROM ledger_accounts
        WHERE (environment,brand_id,currency)=($1,$2,$3)
          AND service_id IS NULL
          AND (
              (purpose='wallet' AND owner_id=$4)
              OR
              (purpose IN ('voucher','fee') AND owner_id IS NULL)
          )
        ORDER BY id FOR UPDATE`, s.Environment, s.Brand, currency, actor)
	if err != nil {
		return out, err
	}
	defer rows.Close()
	for rows.Next() {
		var id, purpose string
		var available int64
		if err = rows.Scan(&id, &purpose, &available); err != nil {
			return out, err
		}
		switch purpose {
		case "wallet":
			if out.wallet != "" {
				return out, ErrPolicy
			}
			out.wallet, out.available = id, available
		case "voucher":
			if out.control != "" {
				return out, ErrPolicy
			}
			out.control = id
		case "fee":
			if out.fee != "" {
				return out, ErrPolicy
			}
			out.fee = id
		}
	}
	if err = rows.Err(); err != nil {
		return out, err
	}
	if out.wallet == "" || out.control == "" || out.fee == "" {
		return out, ErrPolicy
	}
	return out, nil
}

func (s VoucherStore) tier(ctx context.Context, tx pgx.Tx, actor string, now time.Time) (string, bool, error) {
	var tier string
	var verified bool
	err := tx.QueryRow(ctx, `SELECT fwd_tier(environment,brand_id,user_id,$4),verified FROM wallets
        WHERE (environment,brand_id,user_id)=($1,$2,$3) AND enabled FOR SHARE`, s.Environment, s.Brand, actor, now).Scan(&tier, &verified)
	if errors.Is(err, pgx.ErrNoRows) {
		return "", false, ErrRestricted
	}
	return tier, verified, err
}
