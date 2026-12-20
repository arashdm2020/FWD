package migrations

import (
	"bytes"
	"context"
	"crypto/sha256"
	"fmt"
	"io/fs"
	"strings"

	"github.com/arashdm2020/FWD/db/bootstrap"
	"github.com/arashdm2020/FWD/db/security"
	"github.com/jackc/pgx/v5"
	"github.com/jackc/pgx/v5/pgxpool"
)

// Production candidate installation is intentionally separate from the public
// migration command. Activation remains gated by the release acceptance process.
var productionContracts = []string{
	"ledger-privileges", "transfer-authorization", "transfer-policy",
	"transfer-executor", "execute-wallet-transfer", "production-preview",
	"voucher-runtime-boundary", "production-voucher-issue", "production-voucher-reveal",
	"production-passkeys", "production-voucher-disposition", "production-voucher-read",
	"production-voucher-split", "production-voucher-claim", "production-voucher-expiry",
	"production-voucher-transfer", "production-voucher-inbox", "production-voucher-refund-worker",
	"production-voucher-review", "production-treasury-accounting", "production-manual-irr-settlement",
	"production-irr-orders", "production-merchant-orders", "production-merchant-checkout",
	"production-merchant-reads", "production-merchant-delivery", "production-merchant-refunds",
	"production-treasury-reconciliation", "production-treasury-policy", "production-treasury-overview",
	"production-wallet-reads", "production-admin", "production-support", "production-notifications", "production-telegram-delivery", "production-identity-runtime", "production-runtime-readiness", "production-vip-admin", "production-merchant-onboarding", "production-merchant-credentials", "production-merchant-policy", "production-crypto-orders", "production-crypto-review", "production-kyc", "production-wallet-payouts", "production-merchant-settlements", "production-merchant-settlement-review", "production-wallet-payout-review", "production-treasury-intake-risk", "production-financial-policy-admin", "production-standard-release", "production-irr-withdrawals",
}

type installItem struct {
	name    string
	source  fs.FS
	path    string
	wrapped bool
}

func productionInstallItems() []installItem {
	items := make([]installItem, 0, len(productionFoundationVersions)+len(productionContracts)+2)
	for _, p := range productionFoundationVersions {
		items = append(items, installItem{"schema/" + p, files, p, false})
	}
	for _, p := range []string{"production-finance.sql", "production-vouchers.sql"} {
		items = append(items, installItem{"bootstrap/" + p, bootstrap.Scripts, p, true})
	}
	for _, name := range productionContracts {
		p := name + ".sql"
		items = append(items, installItem{"security/" + p, security.Contracts, p, true})
	}
	return items
}

// stripContractTransaction preserves the caller's single atomic transaction.
// Reject changed wrappers rather than accidentally committing midway.
func stripContractTransaction(sql string) (string, error) {
	lines := strings.Split(sql, "\n")
	first, last := -1, -1
	for i, line := range lines {
		switch strings.TrimSpace(line) {
		case "BEGIN;":
			if first != -1 {
				return "", fmt.Errorf("duplicate transaction start")
			}
			first = i
		case "COMMIT;":
			if last != -1 {
				return "", fmt.Errorf("duplicate transaction end")
			}
			last = i
		}
	}
	if first < 0 || last <= first {
		return "", fmt.Errorf("invalid transaction wrapper")
	}
	for _, line := range append(append([]string{}, lines[:first]...), lines[last+1:]...) {
		t := strings.TrimSpace(line)
		if t != "" && !strings.HasPrefix(t, "--") {
			return "", fmt.Errorf("unexpected SQL outside transaction")
		}
	}
	lines[first] = ""
	lines[last] = ""
	return strings.Join(lines, "\n"), nil
}

// InstallProductionCandidate installs the pinned contracts atomically into a
// fresh database. It requires a dedicated migration principal with CREATEROLE.
// Existing installations are verified by checksum; changes require a new version.
func InstallProductionCandidate(ctx context.Context, db *pgxpool.Pool) error {
	tx, err := db.Begin(ctx)
	if err != nil {
		return err
	}
	defer tx.Rollback(ctx)
	if _, err = tx.Exec(ctx, "SELECT pg_advisory_xact_lock(743996529)"); err != nil {
		return err
	}
	if _, err = tx.Exec(ctx, `CREATE TABLE IF NOT EXISTS public.production_installations
 (position integer PRIMARY KEY, name text UNIQUE NOT NULL, sha256 bytea NOT NULL,
 installed_at timestamptz NOT NULL DEFAULT clock_timestamp());
 REVOKE ALL ON public.production_installations FROM PUBLIC;`, pgx.QueryExecModeSimpleProtocol); err != nil {
		return err
	}
	items := productionInstallItems()
	var count int
	if err = tx.QueryRow(ctx, "SELECT count(*) FROM public.production_installations").Scan(&count); err != nil {
		return err
	}
	// Only the explicitly supported append-only IRR withdrawal upgrade may
	// extend the previous pinned installation. Every preceding checksum is
	// verified below before the new contract executes in this transaction.
	upgrade := count == len(items)-1 && items[len(items)-1].name == "security/production-irr-withdrawals.sql"
	if count != 0 && count != len(items) && !upgrade {
		return fmt.Errorf("production installation manifest mismatch")
	}
	if count == 0 {
		var occupied bool
		if err = tx.QueryRow(ctx, `SELECT to_regclass('public.schema_migrations') IS NOT NULL OR to_regclass('public.users') IS NOT NULL`).Scan(&occupied); err != nil {
			return err
		}
		if occupied {
			return fmt.Errorf("production installation requires an empty database")
		}
		// Runtime and ledger roles must never inherit privileges or permit login.
		for _, role := range []string{"fwd_runtime", "fwd_ledger_writer"} {
			var exists, safe bool
			err = tx.QueryRow(ctx, `SELECT EXISTS(SELECT 1 FROM pg_roles WHERE rolname=$1),
    EXISTS(SELECT 1 FROM pg_roles WHERE rolname=$1 AND NOT(rolcanlogin OR rolsuper OR rolcreaterole OR rolcreatedb OR rolreplication OR rolbypassrls OR rolinherit)
     AND NOT EXISTS(SELECT 1 FROM pg_auth_members WHERE member=pg_roles.oid))`, role).Scan(&exists, &safe)
			if err != nil {
				return err
			}
			if exists && !safe {
				return fmt.Errorf("unsafe role %s", role)
			}
			if !exists {
				if _, err = tx.Exec(ctx, "CREATE ROLE "+pgx.Identifier{role}.Sanitize()+" NOLOGIN NOINHERIT"); err != nil {
					return err
				}
			}
		}
		if _, err = tx.Exec(ctx, "CREATE TABLE public.schema_migrations(version text PRIMARY KEY)"); err != nil {
			return err
		}
	}
	for i, item := range items {
		raw, e := fs.ReadFile(item.source, item.path)
		if e != nil {
			return fmt.Errorf("%s: %w", item.name, e)
		}
		sum := sha256.Sum256(raw)
		if i < count {
			var matches bool
			e = tx.QueryRow(ctx, "SELECT name=$2 AND sha256=$3 FROM public.production_installations WHERE position=$1", i+1, item.name, sum[:]).Scan(&matches)
			if e != nil || !matches {
				return fmt.Errorf("production manifest checksum mismatch: %s", item.name)
			}
			continue
		}
		sql := string(raw)
		if item.wrapped {
			sql, e = stripContractTransaction(sql)
			if e != nil {
				return fmt.Errorf("%s: %w", item.name, e)
			}
		}
		if _, e = tx.Exec(ctx, sql, pgx.QueryExecModeSimpleProtocol); e != nil {
			return fmt.Errorf("%s: %w", item.name, e)
		}
		// Flush deferred constraint triggers before subsequent ALTER TABLE
		// statements in the same installation transaction.
		if _, e = tx.Exec(ctx, "SET CONSTRAINTS ALL IMMEDIATE"); e != nil {
			return fmt.Errorf("%s constraints: %w", item.name, e)
		}
		if !item.wrapped {
			if _, e = tx.Exec(ctx, "INSERT INTO public.schema_migrations(version) VALUES ($1)", item.path); e != nil {
				return e
			}
		}
		if _, e = tx.Exec(ctx, "INSERT INTO public.production_installations(position,name,sha256) VALUES ($1,$2,$3)", i+1, item.name, sum[:]); e != nil {
			return e
		}
	}
	return tx.Commit(ctx)
}

// VerifyProductionCandidate checks the pinned manifest without modifying the
// database. It does not certify external providers or authorize traffic.
func VerifyProductionCandidate(ctx context.Context, db *pgxpool.Pool) error {
	tx, err := db.BeginTx(ctx, pgx.TxOptions{AccessMode: pgx.ReadOnly, IsoLevel: pgx.RepeatableRead})
	if err != nil {
		return err
	}
	defer tx.Rollback(ctx)
	items := productionInstallItems()
	rows, err := tx.Query(ctx, "SELECT position,name,sha256 FROM public.production_installations ORDER BY position")
	if err != nil {
		return fmt.Errorf("production manifest unavailable: %w", err)
	}
	defer rows.Close()
	i := 0
	for rows.Next() {
		var position int
		var name string
		var checksum []byte
		if err = rows.Scan(&position, &name, &checksum); err != nil {
			return err
		}
		if i >= len(items) || position != i+1 || name != items[i].name {
			return fmt.Errorf("production installation manifest mismatch")
		}
		raw, e := fs.ReadFile(items[i].source, items[i].path)
		if e != nil {
			return fmt.Errorf("%s: %w", name, e)
		}
		sum := sha256.Sum256(raw)
		if !bytes.Equal(checksum, sum[:]) {
			return fmt.Errorf("production manifest checksum mismatch: %s", name)
		}
		i++
	}
	if err = rows.Err(); err != nil {
		return err
	}
	if i != len(items) {
		return fmt.Errorf("production installation manifest mismatch")
	}

	return tx.Commit(ctx)
}

// ProductionManifestDigest identifies the exact embedded installation contract.
func ProductionManifestDigest() (string, error) {
	h := sha256.New()
	for _, item := range productionInstallItems() {
		raw, err := fs.ReadFile(item.source, item.path)
		if err != nil {
			return "", err
		}
		sum := sha256.Sum256(raw)
		fmt.Fprintf(h, "%s\x00", item.name)
		h.Write(sum[:])
	}
	return fmt.Sprintf("%x", h.Sum(nil)), nil
}
