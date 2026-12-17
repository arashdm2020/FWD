package finance

import (
	"context"
	"errors"
	"strings"
	"time"

	"github.com/jackc/pgx/v5"
)

type VIPGrant struct {
	Source  string     `json:"source"`
	Starts  time.Time  `json:"startsAt"`
	Ends    time.Time  `json:"endsAt"`
	Revoked *time.Time `json:"revokedAt,omitempty"`
}

type VIPPlan struct {
	Months  int     `json:"months"`
	Enabled bool    `json:"enabled"`
	Price   *string `json:"sandboxPriceUsd,omitempty"`
}

type VIPStatus struct {
	Tier   string     `json:"tier"`
	Grants []VIPGrant `json:"grants"`
	Plans  []VIPPlan  `json:"plans"`
}

func (s VoucherStore) VIP(ctx context.Context, actor string) (VIPStatus, error) {
	tx, err := s.begin(ctx)
	if err != nil {
		return VIPStatus{}, err
	}
	defer tx.Rollback(ctx)
	result := VIPStatus{Grants: []VIPGrant{}, Plans: []VIPPlan{}}
	result.Tier, _, err = s.tier(ctx, tx, actor, s.now())
	if err != nil {
		return result, err
	}
	rows, err := tx.Query(ctx, `SELECT source,starts_at,ends_at,revoked_at FROM vip_grants
        WHERE (environment,brand_id,subject_id)=($1,$2,$3) ORDER BY ends_at DESC LIMIT 50`, s.Environment, s.Brand, actor)
	if err != nil {
		return result, err
	}
	result.Grants, err = pgx.CollectRows(rows, func(row pgx.CollectableRow) (VIPGrant, error) {
		var item VIPGrant
		err := row.Scan(&item.Source, &item.Starts, &item.Ends, &item.Revoked)
		item.Starts, item.Ends = item.Starts.UTC(), item.Ends.UTC()
		return item, err
	})
	if err != nil {
		return result, err
	}
	rows, err = tx.Query(ctx, `SELECT months,enabled,sandbox_price_usd FROM vip_plans
        WHERE (environment,brand_id)=($1,$2) ORDER BY months`, s.Environment, s.Brand)
	if err != nil {
		return result, err
	}
	result.Plans, err = pgx.CollectRows(rows, func(row pgx.CollectableRow) (VIPPlan, error) {
		var item VIPPlan
		var price *int64
		err := row.Scan(&item.Months, &item.Enabled, &price)
		if price != nil {
			value := decimal(*price)
			item.Price = &value
		}
		return item, err
	})
	if err != nil {
		return result, err
	}
	if result.Grants == nil {
		result.Grants = []VIPGrant{}
	}
	if result.Plans == nil {
		result.Plans = []VIPPlan{}
	}
	return result, tx.Commit(ctx)
}

func (s VoucherStore) reviewer(ctx context.Context, tx pgx.Tx, id string) error {
	var allowed bool
	err := tx.QueryRow(ctx, `SELECT EXISTS (SELECT 1 FROM sandbox_finance_reviewers
        WHERE (environment,brand_id,user_id)=($1,$2,$3))`, s.Environment, s.Brand, id).Scan(&allowed)
	if err == nil && !allowed {
		return ErrRestricted
	}
	return err
}

// GrantVIP accepts reviewer-approved, independently expiring Sandbox grants.
func (s VoucherStore) GrantVIP(ctx context.Context, reviewer, actor, reviewID, reason string, ends time.Time) error {
	if !uuidPattern.MatchString(actor) || !uuidPattern.MatchString(reviewer) || actor == reviewer ||
		!keyPattern.MatchString(reviewID) || strings.TrimSpace(reason) == "" || len(reason) > 500 {
		return ErrInvalid
	}
	tx, err := s.begin(ctx)
	if err != nil {
		return err
	}
	defer tx.Rollback(ctx)
	if err = s.reviewer(ctx, tx, reviewer); err != nil {
		return err
	}
	now := s.now()
	ends = ends.UTC().Truncate(time.Microsecond)
	if !ends.After(now) {
		return ErrInvalid
	}
	tag, err := tx.Exec(ctx, `INSERT INTO vip_grants (environment,brand_id,subject_id,source,source_key,starts_at,ends_at,approved_by,reason)
        VALUES ($1,$2,$3,'admin',$4,$5,$6,$7,$8) ON CONFLICT DO NOTHING`, s.Environment, s.Brand, actor, reviewID, now, ends, reviewer, reason)
	if err != nil {
		return err
	}
	if tag.RowsAffected() == 0 {
		var same bool
		err = tx.QueryRow(ctx, `SELECT (approved_by,reason,ends_at)=($5,$6,$7) FROM vip_grants
            WHERE (environment,brand_id,subject_id,source,source_key)=($1,$2,$3,'admin',$4)`,
			s.Environment, s.Brand, actor, reviewID, reviewer, reason, ends).Scan(&same)
		if err != nil {
			return err
		}
		if !same {
			return ErrConflict
		}
	}
	return tx.Commit(ctx)
}

// ReviewVoucher changes only the administrative restriction, independently of the owner lock.
func (s VoucherStore) ReviewVoucher(ctx context.Context, reviewer, id, reviewID, reason string, blocked bool) error {
	if !uuidPattern.MatchString(id) || !uuidPattern.MatchString(reviewer) ||
		!keyPattern.MatchString(reviewID) || strings.TrimSpace(reason) == "" || len(reason) > 500 {
		return ErrInvalid
	}
	tx, err := s.begin(ctx)
	if err != nil {
		return err
	}
	defer tx.Rollback(ctx)
	if err = s.reviewer(ctx, tx, reviewer); err != nil {
		return err
	}
	stamp := s.now()
	v, err := s.load(ctx, tx, id, stamp)
	if err != nil {
		return err
	}
	if reviewer == v.Owner {
		return ErrRestricted
	}
	tag, err := tx.Exec(ctx, `INSERT INTO voucher_restriction_audit VALUES ($1,$2,$3,$4,$5,$6,$7,$8) ON CONFLICT DO NOTHING`,
		s.Environment, s.Brand, id, reviewID, reviewer, blocked, reason, stamp)
	if err != nil {
		return err
	}
	if tag.RowsAffected() == 0 {
		var same bool
		err = tx.QueryRow(ctx, `SELECT (voucher_id,reviewer_id,blocked,reason)=($4,$5,$6,$7) FROM voucher_restriction_audit
            WHERE (environment,brand_id,review_id)=($1,$2,$3)`, s.Environment, s.Brand, reviewID, id, reviewer, blocked, reason).Scan(&same)
		if err != nil {
			return err
		}
		if !same {
			return ErrConflict
		}
		return tx.Commit(ctx)
	}
	_, err = tx.Exec(ctx, `UPDATE vouchers SET admin_blocked=$4,version=version+1 WHERE (environment,brand_id,id)=($1,$2,$3)`,
		s.Environment, s.Brand, id, blocked)
	if err != nil {
		return err
	}
	return tx.Commit(ctx)
}

type TurnoverEvidence struct {
	Operation, Actor, Lineage                  string
	USD                                        int64
	SettledAt                                  time.Time
	IndependentlyVerified, Related, Artificial bool
}

// RecordTurnover is an internal contract for reviewed settled economic events.
// A mere wallet movement or a Sandbox persona interaction is not reviewed evidence.
func (s VoucherStore) RecordTurnover(ctx context.Context, e TurnoverEvidence) error {
	if !e.IndependentlyVerified || e.Related || e.Artificial {
		return ErrRestricted
	}
	if !keyPattern.MatchString(e.Operation) || !keyPattern.MatchString(e.Lineage) || !uuidPattern.MatchString(e.Actor) ||
		e.USD <= 0 || e.SettledAt.IsZero() {
		return ErrInvalid
	}
	tx, err := s.begin(ctx)
	if err != nil {
		return err
	}
	defer tx.Rollback(ctx)
	now := s.now()
	e.SettledAt = e.SettledAt.UTC().Truncate(time.Microsecond)
	if e.SettledAt.After(now) {
		return ErrInvalid
	}
	month := financialMonth(e.SettledAt)
	tag, err := tx.Exec(ctx, `INSERT INTO vip_turnover VALUES ($1,$2,$3,$4,$5::text::date,$6,$7,$8) ON CONFLICT DO NOTHING`,
		s.Environment, s.Brand, e.Operation, e.Actor, month, e.USD, e.Lineage, e.SettledAt)
	if err != nil {
		return err
	}
	if tag.RowsAffected() == 0 {
		var same bool
		err = tx.QueryRow(ctx, `SELECT (actor_id,eligible_usd,lineage,settled_at)=($4,$5,$6,$7) FROM vip_turnover
            WHERE (environment,brand_id,operation)=($1,$2,$3)`, s.Environment, s.Brand, e.Operation, e.Actor, e.USD, e.Lineage, e.SettledAt).Scan(&same)
		if errors.Is(err, pgx.ErrNoRows) || err == nil && !same {
			return ErrConflict
		}
		if err != nil {
			return err
		}
		return tx.Commit(ctx)
	}
	if err = s.refreshTurnover(ctx, tx, e.Actor, month, now); err != nil {
		return err
	}
	return tx.Commit(ctx)
}

func (s VoucherStore) ReverseTurnover(ctx context.Context, operation, reversal string, usd int64) error {
	if !keyPattern.MatchString(operation) || !keyPattern.MatchString(reversal) || usd <= 0 {
		return ErrInvalid
	}
	tx, err := s.begin(ctx)
	if err != nil {
		return err
	}
	defer tx.Rollback(ctx)
	var savedOperation string
	var savedAmount int64
	err = tx.QueryRow(ctx, `SELECT operation,usd_amount FROM vip_turnover_reversals WHERE (environment,brand_id,reversal)=($1,$2,$3)`,
		s.Environment, s.Brand, reversal).Scan(&savedOperation, &savedAmount)
	if err == nil {
		if operation != savedOperation || usd != savedAmount {
			return ErrConflict
		}
		return tx.Commit(ctx)
	}
	if !errors.Is(err, pgx.ErrNoRows) {
		return err
	}
	var actor, month string
	var remaining bool
	err = tx.QueryRow(ctx, `SELECT t.actor_id::text,t.month::text,t.eligible_usd::numeric-coalesce(sum(r.usd_amount),0)>=$4::bigint
        FROM vip_turnover t LEFT JOIN vip_turnover_reversals r USING (environment,brand_id,operation)
        WHERE (t.environment,t.brand_id,t.operation)=($1,$2,$3) GROUP BY t.environment,t.brand_id,t.operation`,
		s.Environment, s.Brand, operation, usd).Scan(&actor, &month, &remaining)
	if errors.Is(err, pgx.ErrNoRows) {
		return ErrMissing
	}
	if err != nil {
		return err
	}
	if !remaining {
		return ErrInvalid
	}
	if _, err = tx.Exec(ctx, `INSERT INTO vip_turnover_reversals VALUES ($1,$2,$3,$4,$5)`, s.Environment, s.Brand, reversal, operation, usd); err != nil {
		return err
	}
	if err = s.refreshTurnover(ctx, tx, actor, month, s.now()); err != nil {
		return err
	}
	return tx.Commit(ctx)
}

func (s VoucherStore) refreshTurnover(ctx context.Context, tx pgx.Tx, actor, month string, now time.Time) error {
	var qualified bool
	err := tx.QueryRow(ctx, `SELECT coalesce(sum(t.eligible_usd::numeric-coalesce(r.reversed,0)),0)>=$5::bigint
        FROM vip_turnover t LEFT JOIN LATERAL (
            SELECT sum(usd_amount) AS reversed FROM vip_turnover_reversals
            WHERE (environment,brand_id,operation)=(t.environment,t.brand_id,t.operation)
        ) r ON true WHERE (t.environment,t.brand_id,t.actor_id,t.month)=($1,$2,$3,$4::text::date)`,
		s.Environment, s.Brand, actor, month, int64(10000*units)).Scan(&qualified)
	if err != nil {
		return err
	}
	start, err := time.ParseInLocation("2006-01-02", month, financialZone)
	if err != nil {
		return err
	}
	end := start.AddDate(0, 2, 0)
	if qualified && now.Before(end) {
		_, err = tx.Exec(ctx, `INSERT INTO vip_grants (environment,brand_id,subject_id,source,source_key,starts_at,ends_at,reason)
            VALUES ($1,$2,$3,'turnover',$4,$5,$6,'Qualified monthly net turnover')
            ON CONFLICT (environment,brand_id,subject_id,source,source_key) DO UPDATE SET revoked_at=NULL
            WHERE vip_grants.revoked_at IS NOT NULL`, s.Environment, s.Brand, actor, month, now, end)
		return err
	}
	if !qualified {
		_, err = tx.Exec(ctx, `UPDATE vip_grants SET revoked_at=$5
            WHERE (environment,brand_id,subject_id,source,source_key)=($1,$2,$3,'turnover',$4) AND revoked_at IS NULL`,
			s.Environment, s.Brand, actor, month, now)
	}
	return err
}
