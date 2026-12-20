package dbrole

import (
	"context"
	"io"
	"os"
	"strings"

	"github.com/jackc/pgx/v5"
	"github.com/jackc/pgx/v5/pgxpool"
)

// ReadPrivateFile accepts only a private regular file and limits its size.
func ReadPrivateFile(path string) ([]byte, error) {
	info, err := os.Lstat(path)
	if err != nil || !info.Mode().IsRegular() || info.Mode().Perm()&0077 != 0 {
		return nil, ErrUnsafe
	}
	f, err := os.Open(path)
	if err != nil {
		return nil, ErrUnsafe
	}
	defer f.Close()
	opened, err := f.Stat()
	if err != nil || !os.SameFile(info, opened) || !opened.Mode().IsRegular() || opened.Mode().Perm()&0077 != 0 {
		return nil, ErrUnsafe
	}
	b, err := io.ReadAll(io.LimitReader(f, 4097))
	if err != nil || len(b) > 4096 {
		clear(b)
		return nil, ErrUnsafe
	}
	if len(b) == 0 {
		return nil, ErrUnsafe
	}
	return b, nil
}

func ReadSecret(path string) (string, error) {
	b, err := ReadPrivateFile(path)
	if err != nil {
		return "", err
	}
	defer clear(b)
	s := strings.TrimSpace(string(b))
	if s == "" {
		return "", ErrUnsafe
	}
	return s, nil
}

// OpenFile validates the login and role on every connection.
func OpenFile(ctx context.Context, path, role string) (*pgxpool.Pool, error) {
	// Role names are constants selected by the application.
	switch role {
	case "fwd_runtime", "fwd_identity_runtime", "fwd_passkey_service",
		"fwd_merchant_delivery_worker", "fwd_telegram_delivery_worker",
		"fwd_voucher_expiry_worker", "fwd_payout_expiry_runtime":
	default:
		return nil, ErrUnsafe
	}
	dsn, err := ReadSecret(path)
	if err != nil {
		return nil, err
	}
	cfg, err := pgxpool.ParseConfig(dsn)
	if err != nil {
		return nil, ErrUnsafe
	}
	cfg.MaxConns = 8
	cfg.AfterConnect = func(ctx context.Context, c *pgx.Conn) error {
		if _, err := c.Exec(ctx, "SET ROLE "+role); err != nil {
			return ErrUnsafe
		}
		return Validate(ctx, c, role)
	}
	pool, err := pgxpool.NewWithConfig(ctx, cfg)
	if err != nil {
		return nil, ErrUnsafe
	}
	if err = pool.Ping(ctx); err != nil {
		pool.Close()
		return nil, ErrUnsafe
	}
	return pool, nil
}

// SameDatabase rejects accidentally mixed database endpoints across roles.
func SameDatabase(ctx context.Context, a, b *pgxpool.Pool) bool {
	if a == nil || b == nil {
		return false
	}
	type fingerprint struct {
		name    string
		oid     uint32
		address string
		port    int
		started string
	}
	read := func(p *pgxpool.Pool) (fingerprint, error) {
		var f fingerprint
		err := p.QueryRow(ctx, `SELECT current_database(),oid,coalesce(inet_server_addr()::text,''),
   coalesce(inet_server_port(),0),pg_postmaster_start_time()::text FROM pg_database WHERE datname=current_database()`).Scan(
			&f.name, &f.oid, &f.address, &f.port, &f.started)
		return f, err
	}
	x, err := read(a)
	if err != nil || x.address == "" || x.port == 0 {
		return false
	}
	y, err := read(b)
	return err == nil && x == y
}
