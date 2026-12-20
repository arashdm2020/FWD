package finance

import (
	"context"
	"encoding/json"
	"errors"
	"regexp"
	"time"

	"github.com/arashdm2020/FWD/backend/internal/dbrole"
	"github.com/jackc/pgx/v5"
	"github.com/jackc/pgx/v5/pgconn"
	"github.com/jackc/pgx/v5/pgxpool"
)

// Treasury review uses a dedicated login. The consumer pool cannot attest or credit.
type ProductionTreasuryReview struct{ db *pgxpool.Pool }

func OpenProductionTreasuryReview(ctx context.Context, dsn string) (*ProductionTreasuryReview, error) {
	cfg, err := pgxpool.ParseConfig(dsn)
	if err != nil {
		return nil, ErrPolicy
	}
	cfg.AfterConnect = func(ctx context.Context, c *pgx.Conn) error {
		if _, err := c.Exec(ctx, "SET ROLE fwd_treasury_review_runtime"); err != nil {
			return dbrole.ErrUnsafe
		}
		return dbrole.Validate(ctx, c, "fwd_treasury_review_runtime")
	}
	pool, err := pgxpool.NewWithConfig(ctx, cfg)
	if err != nil {
		return nil, ErrPolicy
	}
	if err = pool.Ping(ctx); err != nil {
		pool.Close()
		return nil, ErrPolicy
	}
	return &ProductionTreasuryReview{db: pool}, nil
}
func (s *ProductionTreasuryReview) Close() {
	if s != nil && s.db != nil {
		s.db.Close()
	}
}

var cryptoProofPattern = regexp.MustCompile(`^[A-Za-z0-9._:-]{1,100}$`)
var tronHexAddress = regexp.MustCompile(`^41[0-9a-f]{40}$`)

func (s *ProductionTreasuryReview) Queue(ctx context.Context, token string) (json.RawMessage, error) {
	if s == nil || s.db == nil {
		return nil, ErrPolicy
	}
	var raw []byte
	err := s.db.QueryRow(ctx, `SELECT public.read_production_crypto_review_queue($1::text)`, pgx.QueryExecModeExec, token).Scan(&raw)
	return json.RawMessage(raw), treasuryReviewError(err)
}

// Attest records an operator's independently verified finalized event.
// The caller must have checked the event against a trusted TRON node.
func (s *ProductionTreasuryReview) Attest(ctx context.Context, token, txid string, index int, contract, destination, amount string, blockTime time.Time, proof string) error {
	if s == nil || s.db == nil {
		return ErrPolicy
	}
	if !tronHashPattern.MatchString(txid) || index < 0 || !tronHexAddress.MatchString(contract) ||
		!tronHexAddress.MatchString(destination) || !nativeIntegerPattern.MatchString(amount) || blockTime.IsZero() || !cryptoProofPattern.MatchString(proof) {
		return ErrInvalid
	}
	_, err := s.db.Exec(ctx, `SELECT public.attest_production_crypto_event($1::text,$2::text,$3::integer,$4::text,$5::text,$6::text::numeric,$7::timestamptz,$8::text)`,
		pgx.QueryExecModeExec, token, txid, index, contract, destination, amount, blockTime, proof)
	return treasuryReviewError(err)
}
func (s *ProductionTreasuryReview) Decide(ctx context.Context, token, order string, approve bool, index *int, reason string) (json.RawMessage, error) {
	if s == nil || s.db == nil {
		return nil, ErrPolicy
	}
	if !uuidPattern.MatchString(order) || (approve && (index == nil || *index < 0)) || (!approve && index != nil) {
		return nil, ErrInvalid
	}
	var raw []byte
	err := s.db.QueryRow(ctx, `SELECT public.decide_production_crypto_deposit($1::text,$2::uuid,$3::boolean,$4::integer,$5::text,$6::text)`,
		pgx.QueryExecModeExec, token, order, approve, index, reason, reference()).Scan(&raw)
	return json.RawMessage(raw), treasuryReviewError(err)
}
func treasuryReviewError(err error) error {
	var e *pgconn.PgError
	if errors.As(err, &e) {
		switch e.Message {
		case "payout_stepup_required":
			return ErrStepUp
		case "treasury_restricted":
			return ErrRestricted
		case "treasury_limit":
			return ErrLimit
		case "insufficient_liquidity":
			return ErrFunds
		case "invalid_evidence":
			return ErrInvalid
		}
	}
	return productionTransferError(err)
}

func OpenProductionTreasuryReviewFile(ctx context.Context, path string) (*ProductionTreasuryReview, error) {
	dsn, err := dbrole.ReadSecret(path)
	if err != nil {
		return nil, ErrPolicy
	}
	return OpenProductionTreasuryReview(ctx, dsn)
}

func (s *ProductionTreasuryReview) MatchesDatabase(ctx context.Context, db *pgxpool.Pool) bool {
	return s != nil && dbrole.SameDatabase(ctx, s.db, db)
}
