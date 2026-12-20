// Package dbrole validates dedicated PostgreSQL login boundaries.
package dbrole

import (
	"context"
	"errors"

	"github.com/jackc/pgx/v5"
)

type querier interface {
	QueryRow(context.Context, string, ...any) pgx.Row
}

var ErrUnsafe = errors.New("unsafe database role")

// Validate requires a non-inheriting login with exactly the designated role.
// Call after SET ROLE on every new connection.
func Validate(ctx context.Context, db querier, role string) error {
	var safe bool
	err := db.QueryRow(ctx, `SELECT current_user=$1 AND session_user<>current_user
 AND NOT (r.rolsuper OR r.rolcreaterole OR r.rolcreatedb OR r.rolreplication OR r.rolbypassrls OR r.rolinherit)
 AND r.rolcanlogin AND d.datdba<>r.oid
 AND NOT has_schema_privilege(session_user,'public','CREATE')
 AND NOT EXISTS (
  SELECT 1 FROM pg_class c JOIN pg_namespace n ON n.oid=c.relnamespace
  WHERE n.nspname='public' AND c.relkind IN ('r','p','v','m','f')
  AND (has_table_privilege(session_user,c.oid,'SELECT,INSERT,UPDATE,DELETE,TRUNCATE,REFERENCES,TRIGGER')
   OR has_any_column_privilege(session_user,c.oid,'SELECT,INSERT,UPDATE,REFERENCES'))
 )
 AND EXISTS (SELECT 1 FROM pg_roles s WHERE s.rolname=$1 AND NOT
  (s.rolcanlogin OR s.rolsuper OR s.rolcreaterole OR s.rolcreatedb OR s.rolreplication OR s.rolbypassrls OR s.rolinherit))
 AND NOT EXISTS (SELECT 1 FROM pg_auth_members m WHERE m.member=r.oid
  AND m.roleid<>(SELECT oid FROM pg_roles WHERE rolname=$1))
 AND EXISTS (SELECT 1 FROM pg_auth_members m JOIN pg_roles s ON s.oid=m.roleid
  WHERE m.member=r.oid AND s.rolname=$1 AND m.set_option)
 AND NOT EXISTS (SELECT 1 FROM pg_auth_members m JOIN pg_roles s ON s.oid=m.member WHERE s.rolname=$1)
 FROM pg_roles r JOIN pg_database d ON d.datname=current_database() WHERE r.rolname=session_user`, role).Scan(&safe)
	if err != nil || !safe {
		return ErrUnsafe
	}
	return nil
}
