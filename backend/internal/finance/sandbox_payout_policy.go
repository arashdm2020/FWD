package finance

import (
	"context"
	"strings"
	"time"

	"github.com/jackc/pgx/v5"
)

type SandboxPayoutPolicy struct {
	Version     int       `json:"version"`
	Stopped     bool      `json:"stopped"`
	Actor       *string   `json:"actor,omitempty"`
	Reason      string    `json:"reason"`
	EffectiveAt time.Time `json:"effectiveAt"`
}

func (s VoucherStore) payoutPolicy(ctx context.Context, tx pgx.Tx) (SandboxPayoutPolicy, error) {
	var p SandboxPayoutPolicy
	err := tx.QueryRow(ctx, `SELECT version,stopped,actor_id::text,reason,effective_at FROM sandbox_payout_policy
 WHERE (environment,brand_id)=($1,$2) ORDER BY version DESC LIMIT 1`, s.Environment, s.Brand).
		Scan(&p.Version, &p.Stopped, &p.Actor, &p.Reason, &p.EffectiveAt)
	return p, err
}

func (s VoucherStore) PayoutPolicy(ctx context.Context, actor string) (SandboxPayoutPolicy, error) {
	tx, err := s.begin(ctx)
	if err != nil {
		return SandboxPayoutPolicy{}, err
	}
	defer tx.Rollback(ctx)
	if err = s.treasuryRole(ctx, tx, actor, "executor"); err == ErrRestricted {
		err = s.treasuryRole(ctx, tx, actor, "reviewer")
	}
	if err != nil {
		return SandboxPayoutPolicy{}, err
	}
	return s.payoutPolicy(ctx, tx)
}

func (s VoucherStore) ChangePayoutPolicy(ctx context.Context, actor string, expected int, stopped bool, reason string) (SandboxPayoutPolicy, error) {
	var result SandboxPayoutPolicy
	reason = strings.TrimSpace(reason)
	if reason == "" || len(reason) > 300 {
		return result, ErrInvalid
	}
	tx, err := s.begin(ctx)
	if err != nil {
		return result, err
	}
	defer tx.Rollback(ctx)
	role := "reviewer"
	if stopped {
		role = "executor"
	}
	if err = s.treasuryRole(ctx, tx, actor, role); err != nil {
		return result, err
	}
	current, err := s.payoutPolicy(ctx, tx)
	if err != nil {
		return result, err
	}
	if current.Version != expected || current.Stopped == stopped {
		return result, ErrStale
	}
	if !stopped && current.Actor != nil && *current.Actor == actor {
		return result, ErrRestricted
	}
	result = SandboxPayoutPolicy{Version: expected + 1, Stopped: stopped, Actor: &actor, Reason: reason, EffectiveAt: s.now()}
	_, err = tx.Exec(ctx, `INSERT INTO sandbox_payout_policy VALUES ($1,$2,$3,$4,$5,$6,$7)`, s.Environment, s.Brand, result.Version, stopped, actor, reason, result.EffectiveAt)
	if err != nil {
		return result, err
	}
	return result, tx.Commit(ctx)
}
