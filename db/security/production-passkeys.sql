-- Separate credential for the WebAuthn verifier. Provision its LOGIN membership
-- outside the application. Enrollment requires an offline authorization.
BEGIN;
CREATE ROLE fwd_passkey_service NOLOGIN NOINHERIT;
GRANT USAGE ON SCHEMA public TO fwd_passkey_service;
CREATE TABLE public.production_passkey_enrollments (
 environment text NOT NULL CHECK(environment='production'), brand_id text NOT NULL CHECK(brand_id='fwd'),
 session_digest bytea NOT NULL CHECK(octet_length(session_digest)=32), user_id uuid NOT NULL,
 approved_ref text NOT NULL CHECK(length(btrim(approved_ref)) BETWEEN 1 AND 100),
 expires_at timestamptz NOT NULL, consumed_at timestamptz,
 PRIMARY KEY(environment,brand_id,session_digest),
 FOREIGN KEY(environment,brand_id,session_digest) REFERENCES public.sessions(environment,brand_id,digest) ON DELETE CASCADE,
 FOREIGN KEY(environment,brand_id,user_id) REFERENCES public.users(environment,brand_id,id)
);
CREATE TABLE public.production_passkey_credentials (
 environment text NOT NULL CHECK(environment='production'),brand_id text NOT NULL CHECK(brand_id='fwd'),
 user_id uuid NOT NULL, credential_id bytea NOT NULL, credential jsonb NOT NULL,
 PRIMARY KEY(environment,brand_id,credential_id),
 FOREIGN KEY(environment,brand_id,user_id) REFERENCES public.users(environment,brand_id,id)
);
CREATE TABLE public.production_passkey_challenges (
 id uuid PRIMARY KEY DEFAULT gen_random_uuid(), environment text NOT NULL CHECK(environment='production'),
 brand_id text NOT NULL CHECK(brand_id='fwd'), session_digest bytea NOT NULL CHECK(octet_length(session_digest)=32),
 user_id uuid NOT NULL, ceremony text NOT NULL CHECK(ceremony IN ('register','verify') OR ceremony ~ '^payout:[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$'),
 data jsonb NOT NULL, expires_at timestamptz NOT NULL,
 FOREIGN KEY(environment,brand_id,session_digest) REFERENCES public.sessions(environment,brand_id,digest) ON DELETE CASCADE
);
CREATE INDEX ON public.production_passkey_challenges(expires_at);
CREATE TABLE public.production_payout_stepups (
 environment text NOT NULL CHECK(environment='production'), brand_id text NOT NULL CHECK(brand_id='fwd'),
 session_digest bytea NOT NULL CHECK(octet_length(session_digest)=32), user_id uuid NOT NULL, payout_id uuid NOT NULL,
 expires_at timestamptz NOT NULL, consumed_at timestamptz,
 PRIMARY KEY(environment,brand_id,session_digest,payout_id),
 FOREIGN KEY(environment,brand_id,session_digest) REFERENCES public.sessions(environment,brand_id,digest) ON DELETE CASCADE
);
REVOKE ALL ON public.production_payout_stepups FROM PUBLIC,fwd_runtime;
GRANT INSERT,SELECT,UPDATE(expires_at,consumed_at) ON public.production_payout_stepups TO fwd_passkey_service;
CREATE TABLE public.production_passkey_audit (
 id uuid PRIMARY KEY DEFAULT gen_random_uuid(), environment text NOT NULL CHECK(environment='production'),
 brand_id text NOT NULL CHECK(brand_id='fwd'), user_id uuid NOT NULL,
 action text NOT NULL CHECK(action IN ('registered','verified')), occurred_at timestamptz NOT NULL DEFAULT clock_timestamp(),
 FOREIGN KEY(environment,brand_id,user_id) REFERENCES public.users(environment,brand_id,id)
);
CREATE TRIGGER production_passkey_audit_immutable BEFORE UPDATE OR DELETE ON public.production_passkey_audit
 FOR EACH ROW EXECUTE FUNCTION public.immutable_financial_record();
REVOKE ALL ON public.production_passkey_enrollments,public.production_passkey_credentials,
 public.production_passkey_challenges,public.production_passkey_audit FROM PUBLIC,fwd_runtime;
GRANT SELECT ON public.sessions,public.users,public.production_passkey_enrollments TO fwd_passkey_service;
GRANT UPDATE(consumed_at) ON public.production_passkey_enrollments TO fwd_passkey_service;
GRANT SELECT,INSERT,UPDATE ON public.production_passkey_credentials TO fwd_passkey_service;
GRANT SELECT,INSERT,DELETE ON public.production_passkey_challenges TO fwd_passkey_service;
GRANT INSERT ON public.production_passkey_audit TO fwd_passkey_service;
GRANT SELECT,INSERT,UPDATE ON public.voucher_stepups TO fwd_passkey_service;
COMMIT;
