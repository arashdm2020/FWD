package finance

import (
	"bytes"
	"context"
	"errors"
	"regexp"
	"strconv"
	"strings"

	"github.com/jackc/pgx/v5"
	"github.com/jackc/pgx/v5/pgconn"
)

var manualCardPattern = regexp.MustCompile(`^[0-9]{16}$`)

func (s VoucherStore) SubmitManualCardReceipt(ctx context.Context, actor, id, reference, media string, body []byte) error {
	reference = strings.ToUpper(strings.TrimSpace(reference))
	if !uuidPattern.MatchString(id) || !keyPattern.MatchString(reference) || len(body) == 0 || len(body) > 524288 || (media != "image/png" && media != "image/jpeg") {
		return ErrInvalid
	}
	tx, err := s.begin(ctx)
	if err != nil {
		return err
	}
	defer tx.Rollback(ctx)
	now := s.now()
	order, err := scanManualDeposit(tx.QueryRow(ctx, manualDepositQuery+" AND d.id=$4 AND d.buyer_id=$5", s.Environment, s.Brand, now, id, actor))
	if err != nil {
		return err
	}
	if order.ReceiptReference != nil {
		var old []byte
		var oldMedia string
		err = tx.QueryRow(ctx, `SELECT media_type,body FROM sandbox_manual_card_receipts WHERE (environment,brand_id,order_id)=($1,$2,$3)`, s.Environment, s.Brand, id).Scan(&oldMedia, &old)
		if err != nil {
			return err
		}
		if *order.ReceiptReference != reference || oldMedia != media || !bytes.Equal(old, body) {
			return ErrConflict
		}
		return nil
	}
	if order.State != "awaiting_receipt" {
		return ErrStale
	}
	_, err = tx.Exec(ctx, `INSERT INTO sandbox_manual_card_receipts VALUES ($1,$2,$3,$4,$5,$6,$7)`, s.Environment, s.Brand, id, reference, media, body, now)
	if err != nil {
		return err
	}
	return tx.Commit(ctx)
}

func (s VoucherStore) ManualCardReceipt(ctx context.Context, actor, id string) (string, []byte, error) {
	if !uuidPattern.MatchString(id) {
		return "", nil, ErrInvalid
	}
	tx, err := s.begin(ctx)
	if err != nil {
		return "", nil, err
	}
	defer tx.Rollback(ctx)
	var media string
	var body []byte
	err = tx.QueryRow(ctx, `SELECT c.media_type,c.body FROM sandbox_manual_card_receipts c
 JOIN sandbox_deposit_orders d ON (d.environment,d.brand_id,d.id)=(c.environment,c.brand_id,c.order_id)
 WHERE (c.environment,c.brand_id,c.order_id)=($1,$2,$3) AND
 (d.buyer_id=$4 OR EXISTS (SELECT FROM sandbox_treasury_roles WHERE (environment,brand_id,user_id)=($1,$2,$4) AND role IN ('reviewer','evidence')))`, s.Environment, s.Brand, id, actor).Scan(&media, &body)
	if errors.Is(err, pgx.ErrNoRows) {
		err = ErrMissing
	}
	return media, body, err
}

func (s VoucherStore) MatchManualCardReceipt(ctx context.Context, actor, id, reference, rial, card, reason string) error {
	reference = strings.ToUpper(strings.TrimSpace(reference))
	reason = strings.TrimSpace(reason)
	if !uuidPattern.MatchString(id) || !keyPattern.MatchString(reference) || !manualCardPattern.MatchString(card) || reason == "" || len(reason) > 300 {
		return ErrInvalid
	}
	amount, err := strconv.ParseInt(rial, 10, 64)
	if err != nil || amount <= 0 || strconv.FormatInt(amount, 10) != rial {
		return ErrInvalid
	}
	tx, err := s.begin(ctx)
	if err != nil {
		return err
	}
	defer tx.Rollback(ctx)
	if err = s.treasuryRole(ctx, tx, actor, "evidence"); err != nil {
		return err
	}
	now := s.now()
	order, err := scanManualDeposit(tx.QueryRow(ctx, manualDepositQuery+" AND d.id=$4 AND d.buyer_id<>$5", s.Environment, s.Brand, now, id, actor))
	if err != nil {
		return err
	}
	if order.ReceiptReference == nil || *order.ReceiptReference != reference || order.Destination == nil || *order.Destination != card || order.Rial != rial {
		return ErrConflict
	}
	var recorded *string
	err = tx.QueryRow(ctx, `SELECT bank_reference FROM sandbox_bank_statement WHERE (environment,brand_id,evidence_id)=($1,$2,$3)`, s.Environment, s.Brand, order.Evidence).Scan(&recorded)
	if err == nil {
		if recorded != nil && *recorded == reference {
			return nil
		}
		return ErrConflict
	}
	if !errors.Is(err, pgx.ErrNoRows) {
		return err
	}
	if order.State != "awaiting_bank_match" || !now.Before(order.Expires) {
		return ErrStale
	}
	_, err = tx.Exec(ctx, `INSERT INTO sandbox_bank_statement(environment,brand_id,evidence_id,rial,observed_at,bank_reference,destination_card,observer_id,observation_reason)
 VALUES ($1,$2,$3,$4,$5,$6,$7,$8,$9)`, s.Environment, s.Brand, order.Evidence, amount, now, reference, card, actor, reason)
	var conflict *pgconn.PgError
	if errors.As(err, &conflict) && conflict.ConstraintName == "sandbox_unique_manual_bank_reference" {
		return ErrConflict
	}
	if err != nil {
		return err
	}
	return tx.Commit(ctx)
}

// ManualDepositOperator authorizes access to operator-only deposit settings.
func (s VoucherStore) ManualDepositOperator(ctx context.Context, actor string) error {
	tx, err := s.begin(ctx)
	if err != nil {
		return err
	}
	defer tx.Rollback(ctx)
	return s.manualDepositOperator(ctx, tx, actor)
}

func (s VoucherStore) manualDepositOperator(ctx context.Context, tx pgx.Tx, actor string) error {
	err := s.treasuryRole(ctx, tx, actor, "reviewer")
	if errors.Is(err, ErrRestricted) {
		return s.treasuryRole(ctx, tx, actor, "evidence")
	}
	return err
}
