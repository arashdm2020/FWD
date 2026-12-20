package finance

import (
	"context"
	"crypto/rand"
	"crypto/sha256"
	"encoding/base64"
	"encoding/json"
	"errors"
	"io"
	"os"
	"sort"
	"strings"

	"github.com/arashdm2020/FWD/backend/internal/dbrole"
	"github.com/jackc/pgx/v5"
	"github.com/jackc/pgx/v5/pgconn"
	"github.com/jackc/pgx/v5/pgxpool"
)

// ProductionMerchantManager uses a separate login, never the consumer runtime pool.
type ProductionMerchantManager struct{ db *pgxpool.Pool }

func OpenProductionMerchantManager(ctx context.Context, dsn string) (*ProductionMerchantManager, error) {
	cfg, err := pgxpool.ParseConfig(dsn)
	if err != nil {
		return nil, ErrPolicy
	}
	cfg.AfterConnect = func(ctx context.Context, c *pgx.Conn) error {
		if _, err := c.Exec(ctx, "SET ROLE fwd_merchant_management_runtime"); err != nil {
			return dbrole.ErrUnsafe
		}
		return dbrole.Validate(ctx, c, "fwd_merchant_management_runtime")
	}
	pool, err := pgxpool.NewWithConfig(ctx, cfg)
	if err != nil {
		return nil, ErrPolicy
	}
	if err = pool.Ping(ctx); err != nil {
		pool.Close()
		return nil, ErrPolicy
	}
	return &ProductionMerchantManager{db: pool}, nil
}

func (m *ProductionMerchantManager) Close() {
	if m != nil && m.db != nil {
		m.db.Close()
	}
}

// Change returns a credential exactly once. A replay returns only its ID.
// If the first response was lost, rotate the recorded credential using a new request ID.
func (m *ProductionMerchantManager) Change(ctx context.Context, session, service, request, action string, old *string, label string, permissions []string) (map[string]any, error) {
	if m == nil || m.db == nil {
		return nil, ErrPolicy
	}
	if !uuidPattern.MatchString(service) || !uuidPattern.MatchString(request) || (old != nil && !uuidPattern.MatchString(*old)) ||
		(action != "create" && action != "rotate" && action != "revoke") || (action == "create" && old != nil) || (action != "create" && old == nil) {
		return nil, ErrInvalid
	}
	var lookup []byte
	var name any
	var perms any
	var token string
	if action == "revoke" {
		if label != "" || len(permissions) != 0 {
			return nil, ErrInvalid
		}
	} else {
		allowed := map[string]bool{"read": true, "orders": true, "redeem": true, "issue": true, "withdraw": true, "refund": true, "batch": true}
		if len(permissions) < 1 || len(permissions) > 7 || len(label) < 1 || len(label) > 100 {
			return nil, ErrInvalid
		}
		permissions = append([]string(nil), permissions...)
		sort.Strings(permissions)
		for i, p := range permissions {
			if !allowed[p] || (i > 0 && permissions[i-1] == p) {
				return nil, ErrInvalid
			}
		}
		var secret [32]byte
		if _, err := rand.Read(secret[:]); err != nil {
			return nil, ErrPolicy
		}
		token = "fwd_live_" + base64.RawURLEncoding.EncodeToString(secret[:])
		clear(secret[:])
		digest := sha256.Sum256([]byte("fwd-production-merchant:" + token))
		lookup = digest[:]
		name = label
		perms = permissions
	}
	var raw []byte
	err := m.db.QueryRow(ctx, `SELECT public.manage_production_merchant_credential($1::text,$2::uuid,$3::uuid,$4::text,$5::uuid,$6::bytea,$7::text,$8::text[])`,
		pgx.QueryExecModeExec, session, service, request, action, old, lookup, name, perms).Scan(&raw)
	if err != nil {
		return nil, merchantManagementError(err)
	}
	var result map[string]any
	if json.Unmarshal(raw, &result) != nil {
		return nil, ErrPolicy
	}
	if replay, ok := result["replayed"].(bool); ok && !replay && token != "" {
		result["token"] = token
	}
	return result, nil
}

func (m *ProductionMerchantManager) List(ctx context.Context, session, service string) (json.RawMessage, error) {
	if m == nil || m.db == nil {
		return nil, ErrPolicy
	}
	if !uuidPattern.MatchString(service) {
		return nil, ErrInvalid
	}
	var raw []byte
	err := m.db.QueryRow(ctx, `SELECT public.read_production_merchant_credentials($1::text,$2::uuid)`, pgx.QueryExecModeExec, session, service).Scan(&raw)
	return json.RawMessage(raw), merchantManagementError(err)
}

// OpenProductionMerchantManagerFile reads a private, regular mounted DSN file.
func OpenProductionMerchantManagerFile(ctx context.Context, path string) (*ProductionMerchantManager, error) {
	info, err := os.Lstat(path)
	if err != nil || !info.Mode().IsRegular() || info.Mode().Perm()&0077 != 0 || info.Size() > 4096 {
		return nil, ErrPolicy
	}
	f, err := os.Open(path)
	if err != nil {
		return nil, ErrPolicy
	}
	defer f.Close()
	opened, err := f.Stat()
	if err != nil || !os.SameFile(info, opened) {
		return nil, ErrPolicy
	}
	buf, err := io.ReadAll(io.LimitReader(f, 4097))
	defer clear(buf)
	if err != nil || len(buf) > 4096 {
		return nil, ErrPolicy
	}
	return OpenProductionMerchantManager(ctx, strings.TrimSpace(string(buf)))
}

func merchantManagementError(err error) error {
	var pgErr *pgconn.PgError
	if errors.As(err, &pgErr) && pgErr.Message == "merchant_scope_denied" {
		return ErrRestricted
	}
	return adminError(err)
}

func (m *ProductionMerchantManager) Services(ctx context.Context, session string) (json.RawMessage, error) {
	if m == nil || m.db == nil {
		return nil, ErrPolicy
	}
	var raw []byte
	err := m.db.QueryRow(ctx, `SELECT public.list_production_merchant_services($1::text)`, pgx.QueryExecModeExec, session).Scan(&raw)
	return json.RawMessage(raw), merchantManagementError(err)
}

func (s *ProductionMerchantManager) MatchesDatabase(ctx context.Context, db *pgxpool.Pool) bool {
	return s != nil && dbrole.SameDatabase(ctx, s.db, db)
}
