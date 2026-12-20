// Package passkey verifies user-verified WebAuthn ceremonies. It must use a
// separate database principal with the fwd_passkey_service privileges.
package passkey

import (
	"context"
	"crypto/sha256"
	"encoding/json"
	"errors"
	"net/http"
	"net/url"
	"regexp"
	"time"

	"github.com/go-webauthn/webauthn/protocol"
	"github.com/go-webauthn/webauthn/webauthn"
	"github.com/jackc/pgx/v5"
	"github.com/jackc/pgx/v5/pgxpool"
)

var ErrDenied = errors.New("passkey verification denied")

type Service struct {
	db  *pgxpool.Pool
	web *webauthn.WebAuthn
}
type user struct {
	id          string
	credentials []webauthn.Credential
}

func (u user) WebAuthnID() []byte                         { h := sha256.Sum256([]byte("fwd:production:" + u.id)); return h[:] }
func (u user) WebAuthnName() string                       { return u.id }
func (u user) WebAuthnDisplayName() string                { return "FWD account" }
func (u user) WebAuthnCredentials() []webauthn.Credential { return u.credentials }

func New(ctx context.Context, db *pgxpool.Pool, origin string) (*Service, error) {
	u, err := url.Parse(origin)
	if err != nil || u.Scheme != "https" || u.Hostname() == "" || u.User != nil || origin != "https://"+u.Host || db == nil {
		return nil, ErrDenied
	}
	var safe bool
	if err = db.QueryRow(ctx, `SELECT current_user='fwd_passkey_service'
	  AND NOT (r.rolsuper OR r.rolcreaterole OR r.rolcreatedb OR r.rolreplication OR r.rolbypassrls)
	  AND session_user<>current_user
	  AND NOT EXISTS (SELECT 1 FROM pg_auth_members m WHERE m.member=r.oid
	    AND m.roleid<>(SELECT oid FROM pg_roles WHERE rolname='fwd_passkey_service'))
	  AND pg_has_role(session_user,'fwd_passkey_service','MEMBER')
	  FROM pg_roles r WHERE r.rolname=session_user`).Scan(&safe); err != nil || !safe {
		return nil, ErrDenied
	}
	w, err := webauthn.New(&webauthn.Config{RPID: u.Hostname(), RPDisplayName: "FWD", RPOrigins: []string{origin},
		AuthenticatorSelection: protocol.AuthenticatorSelection{UserVerification: protocol.VerificationRequired},
		Timeouts:               webauthn.TimeoutsConfig{Login: webauthn.TimeoutConfig{Enforce: true, Timeout: 2 * time.Minute}, Registration: webauthn.TimeoutConfig{Enforce: true, Timeout: 2 * time.Minute}}})
	if err != nil {
		return nil, err
	}
	return &Service{db: db, web: w}, nil
}

func session(ctx context.Context, tx pgx.Tx, token string) (string, []byte, error) {
	if len(token) != 43 {
		return "", nil, ErrDenied
	}
	digest := sha256.Sum256([]byte(token))
	var id string
	if err := tx.QueryRow(ctx, `SELECT user_id::text FROM public.sessions WHERE environment='production' AND brand_id='fwd' AND digest=$1 AND expires_at>clock_timestamp()`, digest[:]).Scan(&id); err != nil {
		return "", nil, ErrDenied
	}
	return id, digest[:], nil
}
func loadUser(ctx context.Context, tx pgx.Tx, id string, lock bool) (user, error) {
	u := user{id: id}
	q := `SELECT credential FROM public.production_passkey_credentials WHERE environment='production' AND brand_id='fwd' AND user_id=$1 ORDER BY credential_id`
	if lock {
		q += " FOR UPDATE"
	}
	rows, err := tx.Query(ctx, q, id)
	if err != nil {
		return u, err
	}
	defer rows.Close()
	for rows.Next() {
		var b []byte
		var c webauthn.Credential
		if err = rows.Scan(&b); err != nil {
			return u, err
		}
		if err = json.Unmarshal(b, &c); err != nil {
			return u, err
		}
		u.credentials = append(u.credentials, c)
	}
	return u, rows.Err()
}
func enrollment(ctx context.Context, tx pgx.Tx, id string, digest []byte, consume bool) error {
	q := `SELECT 1 FROM public.production_passkey_enrollments WHERE environment='production' AND brand_id='fwd' AND user_id=$1 AND session_digest=$2 AND consumed_at IS NULL AND expires_at>clock_timestamp() FOR UPDATE`
	if consume {
		q = `UPDATE public.production_passkey_enrollments SET consumed_at=clock_timestamp() WHERE environment='production' AND brand_id='fwd' AND user_id=$1 AND session_digest=$2 AND consumed_at IS NULL AND expires_at>clock_timestamp() RETURNING 1`
	}
	var n int
	if err := tx.QueryRow(ctx, q, id, digest).Scan(&n); err != nil {
		return ErrDenied
	}
	return nil
}

// Status reports available ceremonies without exposing credential material.
func (s *Service) Status(ctx context.Context, token string) (bool, bool, error) {
	tx, err := s.db.Begin(ctx)
	if err != nil {
		return false, false, err
	}
	defer tx.Rollback(ctx)
	id, digest, err := session(ctx, tx, token)
	if err != nil {
		return false, false, err
	}
	var registered, enrollable bool
	err = tx.QueryRow(ctx, `SELECT
  EXISTS(SELECT 1 FROM public.production_passkey_credentials WHERE environment='production' AND brand_id='fwd' AND user_id=$1),
  EXISTS(SELECT 1 FROM public.production_passkey_enrollments WHERE environment='production' AND brand_id='fwd'
   AND user_id=$1 AND session_digest=$2 AND consumed_at IS NULL AND expires_at>clock_timestamp())`, id, digest).Scan(&registered, &enrollable)
	return registered, enrollable, err
}

var payoutCeremony = regexp.MustCompile(`^payout:[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$`)

func validCeremony(c string) bool {
	return c == "register" || c == "verify" || payoutCeremony.MatchString(c)
}

// Begin creates a short-lived, session-bound, single-use challenge.
func (s *Service) Begin(ctx context.Context, token, ceremony string) (string, any, error) {
	if !validCeremony(ceremony) {
		return "", nil, ErrDenied
	}
	tx, err := s.db.Begin(ctx)
	if err != nil {
		return "", nil, err
	}
	defer tx.Rollback(ctx)
	id, digest, err := session(ctx, tx, token)
	if err != nil {
		return "", nil, err
	}
	u, err := loadUser(ctx, tx, id, false)
	if err != nil {
		return "", nil, err
	}
	var options any
	var ceremonyData *webauthn.SessionData
	if ceremony == "register" {
		if err = enrollment(ctx, tx, id, digest, false); err != nil {
			return "", nil, err
		}
		options, ceremonyData, err = s.web.BeginRegistration(u, webauthn.WithExclusions(webauthn.Credentials(u.credentials).CredentialDescriptors()))
	} else {
		if len(u.credentials) == 0 {
			return "", nil, ErrDenied
		}
		options, ceremonyData, err = s.web.BeginLogin(u, webauthn.WithUserVerification(protocol.VerificationRequired))
	}
	if err != nil {
		return "", nil, ErrDenied
	}
	data, err := json.Marshal(ceremonyData)
	if err != nil {
		return "", nil, err
	}
	// Serialize starts for this session and cap outstanding ceremonies.
	if _, err = tx.Exec(ctx, `SELECT pg_advisory_xact_lock(hashtextextended(encode($1::bytea,'hex'),0))`, digest); err != nil {
		return "", nil, err
	}
	if _, err = tx.Exec(ctx, `DELETE FROM public.production_passkey_challenges WHERE session_digest=$1 AND (expires_at<=clock_timestamp() OR ceremony=$2)`, digest, ceremony); err != nil {
		return "", nil, err
	}
	var challenge string
	err = tx.QueryRow(ctx, `INSERT INTO public.production_passkey_challenges(environment,brand_id,session_digest,user_id,ceremony,data,expires_at)
 VALUES ('production','fwd',$1,$2,$3,$4,clock_timestamp()+interval '2 minutes') RETURNING id::text`, digest, id, ceremony, data).Scan(&challenge)
	if err != nil {
		return "", nil, err
	}
	if err = tx.Commit(ctx); err != nil {
		return "", nil, err
	}
	return challenge, options, nil
}

func passkeyAuditAction(c string) string {
	if c == "register" {
		return "registered"
	}
	return "verified"
}

// Finish consumes the challenge before verification, including on failure.
// A grant is written only after signature and user-verification checks succeed.
func (s *Service) Finish(ctx context.Context, token, challenge, ceremony string, request *http.Request) error {
	if !validCeremony(ceremony) {
		return ErrDenied
	}
	tx, err := s.db.Begin(ctx)
	if err != nil {
		return err
	}
	defer tx.Rollback(ctx)
	id, digest, err := session(ctx, tx, token)
	if err != nil {
		return err
	}
	var data []byte
	err = tx.QueryRow(ctx, `DELETE FROM public.production_passkey_challenges WHERE id::text=$1 AND environment='production'
 AND brand_id='fwd' AND session_digest=$2 AND user_id=$3 AND ceremony=$4 AND expires_at>clock_timestamp() RETURNING data`, challenge, digest, id, ceremony).Scan(&data)
	if err != nil {
		return ErrDenied
	}
	if err = tx.Commit(ctx); err != nil {
		return err
	}
	var ceremonyData webauthn.SessionData
	if json.Unmarshal(data, &ceremonyData) != nil {
		return ErrDenied
	}
	tx, err = s.db.Begin(ctx)
	if err != nil {
		return err
	}
	defer tx.Rollback(ctx)
	current, _, err := session(ctx, tx, token)
	if err != nil || current != id {
		return ErrDenied
	}
	u, err := loadUser(ctx, tx, id, true)
	if err != nil {
		return err
	}
	if ceremony == "register" {
		if err = enrollment(ctx, tx, id, digest, true); err != nil {
			return err
		}
		credential, err := s.web.FinishRegistration(u, ceremonyData, request)
		if err != nil || !credential.Flags.UserVerified {
			return ErrDenied
		}
		b, err := json.Marshal(credential)
		if err != nil {
			return err
		}
		_, err = tx.Exec(ctx, `INSERT INTO public.production_passkey_credentials VALUES ('production','fwd',$1,$2,$3)`, id, credential.ID, b)
		if err != nil {
			return ErrDenied
		}
	} else {
		if len(u.credentials) == 0 {
			return ErrDenied
		}
		credential, err := s.web.FinishLogin(u, ceremonyData, request)
		if err != nil || !credential.Flags.UserVerified || credential.Authenticator.CloneWarning {
			return ErrDenied
		}
		b, err := json.Marshal(credential)
		if err != nil {
			return err
		}
		tag, err := tx.Exec(ctx, `UPDATE public.production_passkey_credentials SET credential=$1 WHERE environment='production'
   AND brand_id='fwd' AND user_id=$2 AND credential_id=$3`, b, id, credential.ID)
		if err != nil || tag.RowsAffected() != 1 {
			return ErrDenied
		}
		// Recheck the session after verification before issuing a short-lived grant.
		if _, _, err = session(ctx, tx, token); err != nil {
			return ErrDenied
		}
		if payoutCeremony.MatchString(ceremony) {
			_, err = tx.Exec(ctx, `INSERT INTO public.production_payout_stepups(environment,brand_id,session_digest,user_id,payout_id,expires_at)
 VALUES ('production','fwd',$1,$2,$3::uuid,clock_timestamp()+interval '2 minutes')
 ON CONFLICT(environment,brand_id,session_digest,payout_id) DO UPDATE SET expires_at=excluded.expires_at,consumed_at=NULL`, digest, id, ceremony[7:])
		} else {
			_, err = tx.Exec(ctx, `INSERT INTO public.voucher_stepups VALUES ('production','fwd',$1,$2,clock_timestamp()+interval '2 minutes')
   ON CONFLICT(environment,brand_id,session_digest) DO UPDATE SET user_id=excluded.user_id,expires_at=excluded.expires_at`, digest, id)
		}
		if err != nil {
			return err
		}
	}
	_, err = tx.Exec(ctx, `INSERT INTO public.production_passkey_audit(environment,brand_id,user_id,action) VALUES ('production','fwd',$1,$2)`,
		id, passkeyAuditAction(ceremony))
	if err != nil {
		return err
	}
	return tx.Commit(ctx)
}
