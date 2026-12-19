package finance

import (
	"context"
	"crypto/sha256"
	"encoding/json"
	"errors"
	"time"

	"github.com/jackc/pgx/v5"
)

func (s VoucherStore) Rate(ctx context.Context, actor, lane string, maxHits int) error {
	now := s.now()
	tag, err := s.DB.Exec(ctx, `INSERT INTO voucher_rate VALUES ($1,$2,$3,$4,$5,1)
        ON CONFLICT (environment,brand_id,user_id,lane) DO UPDATE SET
        window_start=CASE WHEN voucher_rate.window_start <= $6 THEN excluded.window_start ELSE voucher_rate.window_start END,
        hits=CASE WHEN voucher_rate.window_start <= $6 THEN 1 ELSE voucher_rate.hits+1 END
        WHERE voucher_rate.window_start <= $6 OR voucher_rate.hits < $7`,
		s.Environment, s.Brand, actor, lane, now, now.Add(-time.Minute), maxHits)
	if err == nil && tag.RowsAffected() == 0 {
		return ErrRate
	}
	return err
}

func (s VoucherStore) StepUp(ctx context.Context, actor, session string, confirmed bool) error {
	if s.Environment != "sandbox" || !confirmed || session == "" {
		return ErrStepUp
	}
	digest := sha256.Sum256([]byte(session))
	now := s.now()
	tag, err := s.DB.Exec(ctx, `INSERT INTO voucher_stepups
        SELECT environment,brand_id,digest,user_id,least(expires_at,$6) FROM sessions
        WHERE (environment,brand_id,digest,user_id)=($1,$2,$3,$4) AND expires_at>$5
        ON CONFLICT (environment,brand_id,session_digest) DO UPDATE SET expires_at=excluded.expires_at`,
		s.Environment, s.Brand, digest[:], actor, now, now.Add(2*time.Minute))
	if err == nil && tag.RowsAffected() != 1 {
		return ErrStepUp
	}
	return err
}

func (s VoucherStore) requireStepUp(ctx context.Context, tx pgx.Tx, actor, session string, now time.Time) error {
	if session == "" {
		return ErrStepUp
	}
	digest := sha256.Sum256([]byte(session))
	var allowed bool
	err := tx.QueryRow(ctx, `SELECT EXISTS (SELECT 1 FROM voucher_stepups u JOIN sessions s USING (environment,brand_id)
        WHERE (u.environment,u.brand_id,u.session_digest,u.user_id)=($1,$2,$3,$4) AND u.expires_at>$5
        AND s.digest=u.session_digest AND s.user_id=u.user_id AND s.expires_at>$5)`,
		s.Environment, s.Brand, digest[:], actor, now).Scan(&allowed)
	if err == nil && !allowed {
		return ErrStepUp
	}
	return err
}

func (s VoucherStore) Reveal(ctx context.Context, actor, session, id string) (string, error) {
	tx, err := s.begin(ctx)
	if err != nil {
		return "", err
	}
	defer tx.Rollback(ctx)
	now := s.now()
	if err = s.requireStepUp(ctx, tx, actor, session, now); err != nil {
		return "", err
	}
	v, err := s.load(ctx, tx, id, now)
	if err != nil {
		return "", err
	}
	if v.Owner != actor || v.State != "active" {
		return "", ErrMissing
	}
	if v.Blocked || v.Locked {
		return "", ErrRestricted
	}
	var digest, envelope []byte
	var version int
	if err = tx.QueryRow(ctx, `SELECT key_version,digest,envelope FROM vouchers
        WHERE (environment,brand_id,id)=($1,$2,$3)`, s.Environment, s.Brand, v.ID).Scan(&version, &digest, &envelope); err != nil {
		return "", err
	}
	keys, err := s.voucherKeysForVersion(version)
	if err != nil {
		return "", err
	}
	code, err := keys.decrypt(envelope, digest)
	if err != nil {
		return "", err
	}
	if _, err = s.event(ctx, tx, actor, "reveal", voucherEffect{voucher: v, result: VoucherResult{Status: "revealed"}}, now); err != nil {
		return "", err
	}
	if err = tx.Commit(ctx); err != nil {
		return "", err
	}
	return code, nil
}

type VoucherInboxItem struct {
	ID        string     `json:"id"`
	VoucherID string     `json:"voucherId,omitempty"`
	Category  string     `json:"category"`
	Status    string     `json:"status"`
	Direction string     `json:"direction"`
	Party     *Party     `json:"party,omitempty"`
	Deadline  *time.Time `json:"deadline,omitempty"`
	Net       *string    `json:"net,omitempty"`
	Currency  *string    `json:"currency,omitempty"`
}

func (s VoucherStore) Inbox(ctx context.Context, actor string) ([]VoucherInboxItem, error) {
	rows, err := s.DB.Query(ctx, `SELECT o.id::text,o.voucher_id::text,'offer',
        CASE WHEN o.status='open' AND o.deadline<=$4 THEN 'expired' ELSE o.status END,
        CASE WHEN o.recipient_id=$3 THEN 'incoming' ELSE 'outgoing' END,
        u.id::text,u.username,u.display_name,o.deadline,p.terms->>'net',p.terms->>'currency'
        FROM voucher_offers o JOIN vouchers v ON (o.environment,o.brand_id,o.voucher_id)=(v.environment,v.brand_id,v.id)
        JOIN voucher_previews p ON (o.environment,o.brand_id,o.preview_id)=(p.environment,p.brand_id,p.id)
        JOIN users u ON (u.environment,u.brand_id,u.id)=(o.environment,o.brand_id,CASE WHEN o.recipient_id=$3 THEN v.owner_id ELSE o.recipient_id END)
        WHERE (o.environment,o.brand_id)=($1,$2) AND $3 IN (o.recipient_id,v.owner_id)
        UNION ALL
        SELECT c.id::text,CASE WHEN v.owner_id=$3 THEN c.voucher_id::text END,'claim',
        CASE WHEN c.status='pending' AND (v.expires_at<=$4 OR v.state<>'active') THEN 'closed' ELSE c.status END,
        CASE WHEN v.owner_id=$3 THEN 'incoming' ELSE 'outgoing' END,
        CASE WHEN v.owner_id=$3 THEN u.id::text END,CASE WHEN v.owner_id=$3 THEN u.username END,
        CASE WHEN v.owner_id=$3 THEN u.display_name END,v.expires_at,NULL,NULL
        FROM voucher_claims c JOIN vouchers v ON (c.environment,c.brand_id,c.voucher_id)=(v.environment,v.brand_id,v.id)
        JOIN users u ON (c.environment,c.brand_id,c.claimant_id)=(u.environment,u.brand_id,u.id)
        WHERE (c.environment,c.brand_id)=($1,$2) AND $3 IN (v.owner_id,c.claimant_id)
        ORDER BY 9 DESC,1 LIMIT 100`, s.Environment, s.Brand, actor, s.now())
	if err != nil {
		return nil, err
	}
	return pgx.CollectRows(rows, func(row pgx.CollectableRow) (VoucherInboxItem, error) {
		var item VoucherInboxItem
		var id, username, display, voucherID *string
		err := row.Scan(&item.ID, &voucherID, &item.Category, &item.Status, &item.Direction, &id, &username, &display, &item.Deadline, &item.Net, &item.Currency)
		if id != nil {
			item.Party = &Party{ID: *id, Username: *username, DisplayName: *display}
		}
		if voucherID != nil {
			item.VoucherID = *voucherID
		}
		return item, err
	})
}

type VoucherHistory struct {
	VoucherResult
	Action string    `json:"action"`
	At     time.Time `json:"at"`
}

func (s VoucherStore) History(ctx context.Context, actor, ref string) ([]VoucherHistory, error) {
	if ref != "" && !referencePattern.MatchString(ref) {
		return nil, ErrMissing
	}
	rows, err := s.DB.Query(ctx, `SELECT action,occurred_at,detail FROM voucher_events
        WHERE (environment,brand_id)=($1,$2) AND $3 IN (actor_id,counterparty_id)
        AND ($4='' OR reference=$4) AND action<>'reveal'
        ORDER BY occurred_at DESC,reference LIMIT 100`, s.Environment, s.Brand, actor, ref)
	if err != nil {
		return nil, err
	}
	return pgx.CollectRows(rows, func(row pgx.CollectableRow) (VoucherHistory, error) {
		var history VoucherHistory
		var detail []byte
		if err := row.Scan(&history.Action, &history.At, &detail); err != nil {
			return history, err
		}
		return history, json.Unmarshal(detail, &history.VoucherResult)
	})
}

type VoucherNotice struct {
	VoucherID string    `json:"voucherId"`
	Kind      string    `json:"kind"`
	Due       time.Time `json:"dueAt"`
}

func (s VoucherStore) Notices(ctx context.Context, actor string) ([]VoucherNotice, error) {
	rows, err := s.DB.Query(ctx, `SELECT voucher_id::text,kind,due_at FROM voucher_notices
        WHERE (environment,brand_id,recipient_id)=($1,$2,$3) AND processed_at IS NOT NULL ORDER BY due_at DESC LIMIT 50`,
		s.Environment, s.Brand, actor)
	if err != nil {
		return nil, err
	}
	return pgx.CollectRows(rows, func(row pgx.CollectableRow) (VoucherNotice, error) {
		var n VoucherNotice
		err := row.Scan(&n.VoucherID, &n.Kind, &n.Due)
		return n, err
	})
}

// RunDue applies the persisted Sandbox schedule. A delivery is an inbox row;
// no credentials or network dispatch are involved.
func (s VoucherStore) RunDue(ctx context.Context) error {
	tx, err := s.begin(ctx)
	if err != nil {
		return err
	}
	defer tx.Rollback(ctx)
	now := s.now()
	if _, err = tx.Exec(ctx, `UPDATE voucher_offers SET status='expired'
        WHERE (environment,brand_id)=($1,$2) AND status='open' AND deadline<=$3`, s.Environment, s.Brand, now); err != nil {
		return err
	}
	if _, err = tx.Exec(ctx, `UPDATE voucher_notices n SET processed_at=$3,recipient_id=CASE
        WHEN n.kind IN ('expires_72h','expires_24h') AND $3<v.expires_at AND v.state='active' THEN v.owner_id
        WHEN n.kind='expired' AND v.state IN ('active','expired') THEN v.beneficiary_id
        WHEN n.kind IN ('refund_48h','refund_6h') AND $3<v.expires_at+interval '168 hours' AND v.state IN ('active','expired')
            AND NOT EXISTS (SELECT 1 FROM voucher_refunds r WHERE (r.environment,r.brand_id,r.voucher_id)=(v.environment,v.brand_id,v.id))
            THEN v.beneficiary_id END
        FROM vouchers v WHERE (n.environment,n.brand_id,n.voucher_id)=(v.environment,v.brand_id,v.id)
        AND (n.environment,n.brand_id)=($1,$2) AND n.processed_at IS NULL AND n.due_at<=$3`, s.Environment, s.Brand, now); err != nil {
		return err
	}

	// A bounded batch prevents a backlog from holding the scope indefinitely.
	rows, err := tx.Query(ctx, `SELECT v.id::text,v.beneficiary_id::text,v.state,v.expires_at,r.voucher_id IS NOT NULL
        FROM vouchers v LEFT JOIN voucher_refunds r ON (v.environment,v.brand_id,v.id)=(r.environment,r.brand_id,r.voucher_id)
        WHERE (v.environment,v.brand_id)=($1,$2) AND
        (v.state='active' AND v.expires_at<=$3 OR v.state='expired' AND v.expires_at+interval '168 hours'<=$3 AND r.voucher_id IS NULL)
        ORDER BY v.expires_at,v.id LIMIT 50`, s.Environment, s.Brand, now)
	if err != nil {
		return err
	}
	type due struct {
		id, beneficiary, state string
		expiry                 time.Time
		requested              bool
	}
	dueRows, err := pgx.CollectRows(rows, func(row pgx.CollectableRow) (due, error) {
		var d due
		err := row.Scan(&d.id, &d.beneficiary, &d.state, &d.expiry, &d.requested)
		return d, err
	})
	if err != nil {
		return err
	}
	for _, d := range dueRows {
		state := "expired"
		if !d.requested && !now.Before(d.expiry.Add(168*time.Hour)) {
			state = "unclaimed"
		}
		v := Voucher{ID: d.id}
		if err = s.setState(ctx, tx, v, state); err != nil {
			return err
		}
		if _, err = s.event(ctx, tx, d.beneficiary, state, voucherEffect{voucher: v, result: VoucherResult{Status: state}}, now); err != nil {
			return err
		}
	}

	var pending string
	err = tx.QueryRow(ctx, `SELECT v.id::text FROM voucher_refunds r
        JOIN vouchers v ON (r.environment,r.brand_id,r.voucher_id)=(v.environment,v.brand_id,v.id)
        JOIN wallets w ON (r.environment,r.brand_id,r.beneficiary_id)=(w.environment,w.brand_id,w.user_id)
        WHERE (r.environment,r.brand_id)=($1,$2) AND r.journal_id IS NULL AND v.state='expired'
        AND w.enabled AND NOT v.admin_blocked AND NOT v.owner_locked ORDER BY r.requested_at,v.id LIMIT 1`,
		s.Environment, s.Brand).Scan(&pending)
	if err == nil {
		v, err := s.load(ctx, tx, pending, now)
		if err != nil {
			return err
		}
		effect, err := s.payRefund(ctx, tx, v.Beneficiary, v)
		if err != nil {
			return err
		}
		if _, err = s.event(ctx, tx, v.Beneficiary, "refund", effect, now); err != nil {
			return err
		}
	} else if !errors.Is(err, pgx.ErrNoRows) {
		return err
	}
	return tx.Commit(ctx)
}
