package finance

import (
	"context"
	"strings"
)

func (s VoucherStore) RequestIdentityReview(ctx context.Context, actor, country, document string) (string, error) {
	if (country != "IR" && country != "TR" && country != "OTHER") || (document != "identity_card" && document != "passport") {
		return "", ErrInvalid
	}
	tx, err := s.begin(ctx)
	if err != nil {
		return "", err
	}
	defer tx.Rollback(ctx)
	var id string
	err = tx.QueryRow(ctx, `INSERT INTO sandbox_identity_reviews(environment,brand_id,user_id,country,document_type,submitted_at)
 VALUES($1,$2,$3,$4,$5,$6) RETURNING id::text`, s.Environment, s.Brand, actor, country, document, s.now()).Scan(&id)
	if err != nil {
		return "", err
	}
	return id, tx.Commit(ctx)
}

func (s VoucherStore) DecideIdentityReview(ctx context.Context, reviewer, id, decision, reason string) error {
	if !uuidPattern.MatchString(id) || (decision != "approved" && decision != "rejected") || strings.TrimSpace(reason) == "" || len(reason) > 300 {
		return ErrInvalid
	}
	tx, err := s.begin(ctx)
	if err != nil {
		return err
	}
	defer tx.Rollback(ctx)
	if err = s.treasuryRole(ctx, tx, reviewer, "reviewer"); err != nil {
		return err
	}
	var actor string
	err = tx.QueryRow(ctx, `UPDATE sandbox_identity_reviews SET reviewer_id=$4,decision=$5,reason=$6,decided_at=$7
 WHERE(environment,brand_id,id)=($1,$2,$3) AND decision IS NULL AND user_id<>$4 RETURNING user_id::text`,
		s.Environment, s.Brand, id, reviewer, decision, reason, s.now()).Scan(&actor)
	if err != nil {
		return ErrMissing
	}
	if decision == "approved" {
		if _, err = tx.Exec(ctx, `UPDATE wallets SET verified=true WHERE(environment,brand_id,user_id)=($1,$2,$3)`, s.Environment, s.Brand, actor); err != nil {
			return err
		}
	}
	return tx.Commit(ctx)
}
