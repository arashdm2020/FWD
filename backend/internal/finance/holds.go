package finance

import (
	"context"
	"errors"
	"time"

	"github.com/jackc/pgx/v5"
	_ "time/tzdata"
)

var financialZone = func() *time.Location {
	zone, err := time.LoadLocation("Europe/Istanbul")
	if err != nil {
		panic(err)
	}
	return zone
}()

func financialMonth(now time.Time) string {
	return now.In(financialZone).Format("2006-01") + "-01"
}

type quota struct {
	kind      string
	usdAmount int64
}

// reserve is internal. The caller supplies the trusted USD basis for a quota,
// while the wallet hold stays denominated in the original account currency.
func (s Store) reserve(ctx context.Context, actor, currency string, amount int64, limit *quota) (string, error) {
	if amount <= 0 || !supportedCurrency(currency) {
		return "", ErrInvalid
	}
	tx, err := s.DB.Begin(ctx)
	if err != nil {
		return "", err
	}
	defer tx.Rollback(ctx)

	result, err := s.reserveInTx(ctx, tx, actor, currency, amount, limit)
	if err != nil {
		return "", err
	}
	return result, tx.Commit(ctx)
}

func (s Store) reserveInTx(ctx context.Context, tx pgx.Tx, actor, currency string, amount int64, limit *quota) (string, error) {

	if amount <= 0 || !supportedCurrency(currency) {
		return "", ErrInvalid
	}

	var err error

	var account string
	var available int64
	var verified bool
	err = tx.QueryRow(ctx, `SELECT a.id::text,a.balance-a.reserved,w.verified FROM ledger_accounts a
        JOIN wallets w ON (a.environment,a.brand_id,a.owner_id)=(w.environment,w.brand_id,w.user_id)
        WHERE (a.environment,a.brand_id,a.owner_id,a.currency)=($1,$2,$3,$4) AND w.enabled
        AND a.purpose='wallet'
        AND a.service_id IS NULL
        FOR UPDATE OF a FOR SHARE OF w`, s.Environment, s.Brand, actor, currency).Scan(&account, &available, &verified)
	if errors.Is(err, pgx.ErrNoRows) {
		return "", ErrMissing
	}
	if err != nil {
		return "", err
	}
	if available < amount {
		return "", ErrFunds
	}

	var quotaKind, month *string
	var quotaAmount *int64
	var policyVersion *int
	if limit != nil {
		p, err := s.activePolicy(ctx, tx)
		if err != nil {
			return "", err
		}
		max, err := p.quotaLimit(*limit, verified)
		if err != nil {
			return "", err
		}
		if currency == "USD" && limit.usdAmount != amount {
			return "", ErrInvalid
		}
		var now time.Time
		if err = tx.QueryRow(ctx, "SELECT clock_timestamp()").Scan(&now); err != nil {
			return "", err
		}
		bucket := financialMonth(now)
		if err = s.reserveUsage(ctx, tx, actor, bucket, *limit, max); err != nil {
			return "", err
		}
		quotaKind, month, quotaAmount, policyVersion = &limit.kind, &bucket, &limit.usdAmount, &p.version
	}

	if _, err = tx.Exec(ctx, `UPDATE ledger_accounts SET reserved=reserved+$4 WHERE (environment,brand_id,id)=($1,$2,$3)`,
		s.Environment, s.Brand, account, amount); err != nil {
		return "", err
	}
	var id string
	err = tx.QueryRow(ctx, `INSERT INTO financial_holds
        (environment,brand_id,user_id,account_id,currency,amount,quota_kind,quota_month,quota_usd_amount,policy_version)
        VALUES ($1,$2,$3,$4,$5,$6,$7,$8::text::date,$9,$10) RETURNING id::text`,
		s.Environment, s.Brand, actor, account, currency, amount, quotaKind, month, quotaAmount, policyVersion).Scan(&id)
	if err != nil {
		return "", err
	}
	return id, nil
}

func (p policy) quotaLimit(q quota, verified bool) (int64, error) {
	if q.usdAmount <= 0 {
		return 0, ErrInvalid
	}
	switch q.kind {
	case "issuance":
		if verified {
			return 0, ErrPolicy
		}
		return p.issuance, nil
	case "withdrawal":
		if verified {
			return p.verifiedWithdrawal, nil
		}
		return p.withdrawal, nil
	default:
		return 0, ErrInvalid
	}
}

func (s Store) reserveUsage(ctx context.Context, tx pgx.Tx, actor, month string, q quota, max int64) error {
	if _, err := tx.Exec(ctx, `INSERT INTO usage_buckets (environment,brand_id,user_id,kind,month)
        VALUES ($1,$2,$3,$4,$5::text::date) ON CONFLICT DO NOTHING`, s.Environment, s.Brand, actor, q.kind, month); err != nil {
		return err
	}
	tag, err := tx.Exec(ctx, `UPDATE usage_buckets SET reserved=reserved+$6
        WHERE (environment,brand_id,user_id,kind,month)=($1,$2,$3,$4,$5::text::date)
        AND reserved::numeric+consumed+$6::bigint <= $7::bigint`, s.Environment, s.Brand, actor, q.kind, month, q.usdAmount, max)
	if err == nil && tag.RowsAffected() != 1 {
		return ErrLimit
	}
	return err
}

func (s Store) release(ctx context.Context, actor, id string) error {
	_, err := s.resolveHold(ctx, actor, id, "")
	return err
}

func (s Store) capture(ctx context.Context, actor, id, creditAccount string) (string, error) {
	if !uuidPattern.MatchString(creditAccount) {
		return "", ErrInvalid
	}
	return s.resolveHold(ctx, actor, id, creditAccount)
}

func (s Store) resolveHold(ctx context.Context, actor, id, creditAccount string) (string, error) {
	tx, err := s.DB.Begin(ctx)
	if err != nil {
		return "", err
	}
	defer tx.Rollback(ctx)

	result, err := s.resolveHoldInTx(ctx, tx, actor, id, creditAccount)
	if err != nil {
		return "", err
	}
	return result, tx.Commit(ctx)
}

func (s Store) resolveHoldInTx(ctx context.Context, tx pgx.Tx, actor, id, creditAccount string) (string, error) {
	var err error

	var account, currency, status string
	var amount int64
	var kind, month *string
	var quotaAmount *int64
	err = tx.QueryRow(ctx, `SELECT account_id::text,currency,amount,status,quota_kind,quota_month::text,quota_usd_amount
        FROM financial_holds WHERE (environment,brand_id,user_id,id)=($1,$2,$3,$4) FOR UPDATE`,
		s.Environment, s.Brand, actor, id).Scan(&account, &currency, &amount, &status, &kind, &month, &quotaAmount)
	if errors.Is(err, pgx.ErrNoRows) {
		return "", ErrMissing
	}
	if err != nil {
		return "", err
	}
	if status == "released" && creditAccount == "" {
		return "", nil
	}
	if status != "reserved" {
		return "", ErrConsumed
	}

	state := "released"
	if creditAccount != "" {
		if account == creditAccount {
			return "", ErrInvalid
		}
		rows, err := tx.Query(ctx, `SELECT id::text FROM ledger_accounts WHERE (environment,brand_id,currency)=($1,$2,$3)
            AND id IN ($4,$5) ORDER BY id FOR UPDATE`, s.Environment, s.Brand, currency, account, creditAccount)
		if err != nil {
			return "", err
		}
		locked, err := pgx.CollectRows(rows, pgx.RowTo[string])
		if err != nil {
			return "", err
		}
		if len(locked) != 2 {
			return "", ErrMissing
		}
		state = "captured"
	}
	if _, err = tx.Exec(ctx, `UPDATE ledger_accounts SET reserved=reserved-$4 WHERE (environment,brand_id,id)=($1,$2,$3)`,
		s.Environment, s.Brand, account, amount); err != nil {
		return "", err
	}
	var captured *string
	var ref string
	var consume int64
	if state == "captured" {
		entry, err := s.post(ctx, tx, "capture", nil, []posting{{account, currency, "debit", amount}, {creditAccount, currency, "credit", amount}})
		if err != nil {
			return "", err
		}
		captured, ref = &entry.id, entry.reference
		if quotaAmount != nil {
			consume = *quotaAmount
		}
	}
	if quotaAmount != nil {
		if _, err = tx.Exec(ctx, `UPDATE usage_buckets SET reserved=reserved-$6,consumed=consumed+$7
            WHERE (environment,brand_id,user_id,kind,month)=($1,$2,$3,$4,$5::text::date)`,
			s.Environment, s.Brand, actor, kind, month, quotaAmount, consume); err != nil {
			return "", err
		}
	}
	if _, err = tx.Exec(ctx, `UPDATE financial_holds SET status=$4,captured_journal=$5 WHERE (environment,brand_id,id)=($1,$2,$3)`,
		s.Environment, s.Brand, id, state, captured); err != nil {
		return "", err
	}
	return ref, nil
}
