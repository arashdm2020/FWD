package finance

import (
	"context"
	"encoding/json"
	"errors"
	"io"
	"os"
	"strings"
	"time"

	"github.com/arashdm2020/FWD/backend/internal/dbrole"
	"github.com/jackc/pgx/v5"
	"github.com/jackc/pgx/v5/pgconn"
	"github.com/jackc/pgx/v5/pgxpool"
)

type ProductionVoucherReview struct{ db *pgxpool.Pool }

func OpenProductionVoucherReviewFile(ctx context.Context, path string) (*ProductionVoucherReview, error) {
	info, err := os.Lstat(path)
	if err != nil || !info.Mode().IsRegular() || info.Mode().Perm()&0077 != 0 {
		return nil, ErrPolicy
	}
	f, err := os.Open(path)
	if err != nil {
		return nil, ErrPolicy
	}
	defer f.Close()
	opened, err := f.Stat()
	if err != nil || !os.SameFile(info, opened) || opened.Mode().Perm()&0077 != 0 {
		return nil, ErrPolicy
	}
	b, err := io.ReadAll(io.LimitReader(f, 4097))
	defer clear(b)
	if err != nil || len(b) > 4096 {
		return nil, ErrPolicy
	}
	cfg, err := pgxpool.ParseConfig(strings.TrimSpace(string(b)))
	if err != nil {
		return nil, ErrPolicy
	}
	cfg.MaxConns = 4
	cfg.AfterConnect = func(ctx context.Context, c *pgx.Conn) error {
		if _, err := c.Exec(ctx, "SET ROLE fwd_voucher_review_runtime"); err != nil {
			return dbrole.ErrUnsafe
		}
		return dbrole.Validate(ctx, c, "fwd_voucher_review_runtime")
	}
	pool, err := pgxpool.NewWithConfig(ctx, cfg)
	if err != nil {
		return nil, ErrPolicy
	}
	if err = pool.Ping(ctx); err != nil {
		pool.Close()
		return nil, ErrPolicy
	}
	return &ProductionVoucherReview{db: pool}, nil
}
func (s *ProductionVoucherReview) Close() {
	if s != nil && s.db != nil {
		s.db.Close()
	}
}
func (s *ProductionVoucherReview) Queue(ctx context.Context, token string) (json.RawMessage, error) {
	if s == nil || s.db == nil {
		return nil, ErrPolicy
	}
	var raw []byte
	err := s.db.QueryRow(ctx, `SELECT public.read_production_voucher_reviews($1::text)`, pgx.QueryExecModeExec, token).Scan(&raw)
	return json.RawMessage(raw), voucherReviewError(err)
}
func (s *ProductionVoucherReview) Review(ctx context.Context, token, id, voucher string, blocked *bool, class, evidence, reason string, due time.Time) (json.RawMessage, error) {
	if s == nil || s.db == nil {
		return nil, ErrPolicy
	}
	if !uuidPattern.MatchString(id) || !uuidPattern.MatchString(voucher) || blocked == nil || due.IsZero() {
		return nil, ErrInvalid
	}
	var raw []byte
	err := s.db.QueryRow(ctx, `SELECT public.review_wallet_voucher($1::text,$2::uuid,$3::uuid,$4::boolean,$5::text,$6::text,$7::text,$8::timestamptz)`,
		pgx.QueryExecModeExec, token, id, voucher, *blocked, class, evidence, reason, due).Scan(&raw)
	return json.RawMessage(raw), voucherReviewError(err)
}

func voucherReviewError(err error) error {
	var e *pgconn.PgError
	if errors.As(err, &e) && e.Message == "voucher_restricted" {
		return ErrRestricted
	}
	return adminError(err)
}

func (s *ProductionVoucherReview) MatchesDatabase(ctx context.Context, db *pgxpool.Pool) bool {
	return s != nil && dbrole.SameDatabase(ctx, s.db, db)
}
