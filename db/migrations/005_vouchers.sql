-- On a fresh install, flush the opening journals' deferred checks before DDL.
SET CONSTRAINTS journal_commit_guard IMMEDIATE;

-- Expand the existing posting boundary while retaining the original constraints.
ALTER TABLE ledger_accounts DROP CONSTRAINT ledger_accounts_purpose_check;
ALTER TABLE ledger_accounts ADD CHECK (purpose IN ('wallet','funding','fee','voucher'));
ALTER TABLE ledger_accounts ADD CHECK (purpose <> 'voucher' OR (balance >= 0 AND reserved=0));
ALTER TABLE journals DROP CONSTRAINT journals_kind_check;
ALTER TABLE journals ADD CHECK (kind IN ('opening','transfer','capture','correction','voucher'));
SET CONSTRAINTS journal_commit_guard DEFERRED;

CREATE TABLE public_financial_references (
    environment text NOT NULL, brand_id text NOT NULL,
    reference text NOT NULL CHECK (reference COLLATE "C" ~ '^TR-[0-9A-HJKMNP-TV-Z]{8}-[0-9A-HJKMNP-TV-Z]{3}-[0-9A-HJKMNP-TV-Z]{2}-[0-9A-HJKMNP-TV-Z]{5}$'),
    source text NOT NULL CHECK (source IN ('journal','voucher_event')),
    PRIMARY KEY (environment,brand_id,reference),
    FOREIGN KEY (environment,brand_id) REFERENCES brands
);
INSERT INTO public_financial_references SELECT environment,brand_id,reference,'journal' FROM journals;
CREATE TRIGGER public_reference_immutable BEFORE UPDATE OR DELETE ON public_financial_references
FOR EACH ROW EXECUTE FUNCTION immutable_financial_record();

CREATE FUNCTION register_journal_reference() RETURNS trigger LANGUAGE plpgsql AS $$
BEGIN
    INSERT INTO public_financial_references VALUES (NEW.environment,NEW.brand_id,NEW.reference,'journal')
    ON CONFLICT DO NOTHING;
    IF NOT EXISTS (SELECT 1 FROM public_financial_references
        WHERE (environment,brand_id,reference,source)=(NEW.environment,NEW.brand_id,NEW.reference,'journal')) THEN
        RAISE EXCEPTION 'reference is already in use' USING ERRCODE='23505';
    END IF;
    RETURN NULL;
END;
$$;
CREATE TRIGGER journal_reference_registered AFTER INSERT ON journals
FOR EACH ROW EXECUTE FUNCTION register_journal_reference();

CREATE TABLE voucher_policies (
    environment text NOT NULL, brand_id text NOT NULL, version int NOT NULL CHECK (version>0),
    split_bps int NOT NULL CHECK (split_bps BETWEEN 100 AND 300),
    first_promo boolean NOT NULL,
    eur_per_usd_num bigint NOT NULL CHECK (eur_per_usd_num>0),
    eur_per_usd_den bigint NOT NULL CHECK (eur_per_usd_den>0),
    quote_until timestamptz NOT NULL,
    CHECK (eur_per_usd_num::numeric <= 1000 * eur_per_usd_den::numeric),
    PRIMARY KEY (environment,brand_id,version),
    FOREIGN KEY (environment,brand_id) REFERENCES brands
);
CREATE TRIGGER voucher_policy_immutable BEFORE UPDATE OR DELETE ON voucher_policies
FOR EACH ROW EXECUTE FUNCTION immutable_financial_record();

CREATE TABLE vouchers (
    environment text NOT NULL, brand_id text NOT NULL, id uuid NOT NULL DEFAULT gen_random_uuid(),
    owner_id uuid NOT NULL, beneficiary_id uuid NOT NULL, issuer_id uuid NOT NULL,
    root_id uuid NOT NULL, parent_id uuid,
    amount bigint NOT NULL CHECK (amount>=5000000),
    currency text NOT NULL CHECK (currency IN ('USD','EUR')),
    kind text NOT NULL CHECK (kind IN ('standard','vip')),
    state text NOT NULL DEFAULT 'active' CHECK (state IN ('active','split','transferred','redeemed','cancelled','expired','unclaimed','refunded')),
    expires_at timestamptz NOT NULL,
    depth int NOT NULL CHECK (depth BETWEEN 0 AND 10),
    transfer_count int NOT NULL CHECK (transfer_count>=0),
    version bigint NOT NULL DEFAULT 1 CHECK (version>0),
    owner_locked boolean NOT NULL DEFAULT false,
    admin_blocked boolean NOT NULL DEFAULT false,
    key_version int NOT NULL CHECK (key_version>0),
    digest bytea NOT NULL CHECK (octet_length(digest)=32),
    envelope bytea NOT NULL,
    masked text NOT NULL,
    PRIMARY KEY (environment,brand_id,id),
    UNIQUE (environment,brand_id,key_version,digest),
    FOREIGN KEY (environment,brand_id,owner_id) REFERENCES wallets,
    FOREIGN KEY (environment,brand_id,beneficiary_id) REFERENCES wallets,
    FOREIGN KEY (environment,brand_id,issuer_id) REFERENCES wallets,
    FOREIGN KEY (environment,brand_id,root_id) REFERENCES vouchers,
    FOREIGN KEY (environment,brand_id,parent_id) REFERENCES vouchers,
    CHECK ((parent_id IS NULL)=(root_id=id))
);
CREATE INDEX voucher_owner_idx ON vouchers(environment,brand_id,owner_id,expires_at DESC);
CREATE INDEX voucher_due_idx ON vouchers(environment,brand_id,expires_at) WHERE state IN ('active','expired');
CREATE INDEX voucher_root_idx ON vouchers(environment,brand_id,root_id,depth);

CREATE FUNCTION guard_voucher() RETURNS trigger LANGUAGE plpgsql AS $$
BEGIN
    IF TG_OP='DELETE' THEN
        RAISE EXCEPTION 'voucher trail is immutable' USING ERRCODE='23514';
    END IF;
    IF (to_jsonb(NEW)-ARRAY['state','owner_locked','admin_blocked','version'])
       IS DISTINCT FROM (to_jsonb(OLD)-ARRAY['state','owner_locked','admin_blocked','version'])
       OR NEW.version<>OLD.version+1
       OR NOT (NEW.state=OLD.state OR
           (OLD.state='active' AND NEW.state IN ('split','transferred','redeemed','cancelled','expired','unclaimed','refunded'))
           OR (OLD.state='expired' AND NEW.state IN ('unclaimed','refunded'))) THEN
        RAISE EXCEPTION 'invalid voucher transition' USING ERRCODE='23514';
    END IF;
    RETURN NEW;
END;
$$;
CREATE TRIGGER voucher_guard BEFORE UPDATE OR DELETE ON vouchers
FOR EACH ROW EXECUTE FUNCTION guard_voucher();

CREATE FUNCTION reconcile_voucher_liability() RETURNS trigger LANGUAGE plpgsql AS $$
DECLARE scoped_environment text := NEW.environment;
DECLARE scoped_brand text := NEW.brand_id;
DECLARE scoped_currency text := NEW.currency;
DECLARE projected numeric;
DECLARE outstanding numeric;
BEGIN
    SELECT balance INTO projected FROM ledger_accounts
        WHERE (environment,brand_id,currency,purpose)=(scoped_environment,scoped_brand,scoped_currency,'voucher');
    SELECT coalesce(sum(amount),0) INTO outstanding FROM vouchers
        WHERE (environment,brand_id,currency)=(scoped_environment,scoped_brand,scoped_currency)
        AND state IN ('active','expired','unclaimed');
    IF projected IS DISTINCT FROM outstanding THEN
        RAISE EXCEPTION 'voucher liability mismatch' USING ERRCODE='23514';
    END IF;
    RETURN NULL;
END;
$$;
CREATE CONSTRAINT TRIGGER voucher_liability_on_voucher AFTER INSERT OR UPDATE ON vouchers
    DEFERRABLE INITIALLY DEFERRED FOR EACH ROW EXECUTE FUNCTION reconcile_voucher_liability();
CREATE CONSTRAINT TRIGGER voucher_liability_on_control AFTER INSERT OR UPDATE ON ledger_accounts
    DEFERRABLE INITIALLY DEFERRED FOR EACH ROW WHEN (NEW.purpose='voucher') EXECUTE FUNCTION reconcile_voucher_liability();

CREATE TABLE voucher_previews (
    environment text NOT NULL, brand_id text NOT NULL, id uuid NOT NULL DEFAULT gen_random_uuid(),
    voucher_id uuid NOT NULL, payer_id uuid NOT NULL, recipient_id uuid NOT NULL,
    source text NOT NULL CHECK (source IN ('code','wallet')), terms jsonb NOT NULL,
    expires_at timestamptz NOT NULL, used boolean NOT NULL DEFAULT false,
    PRIMARY KEY (environment,brand_id,id),
    FOREIGN KEY (environment,brand_id,voucher_id) REFERENCES vouchers,
    FOREIGN KEY (environment,brand_id,payer_id) REFERENCES wallets,
    FOREIGN KEY (environment,brand_id,recipient_id) REFERENCES wallets
);

CREATE TABLE voucher_offers (
    environment text NOT NULL, brand_id text NOT NULL, id uuid NOT NULL DEFAULT gen_random_uuid(),
    voucher_id uuid NOT NULL, preview_id uuid NOT NULL, recipient_id uuid NOT NULL,
    status text NOT NULL DEFAULT 'open' CHECK (status IN ('open','accepted','declined','cancelled','expired')),
    deadline timestamptz NOT NULL,
    PRIMARY KEY (environment,brand_id,id),
    UNIQUE (environment,brand_id,preview_id),
    FOREIGN KEY (environment,brand_id,voucher_id) REFERENCES vouchers,
    FOREIGN KEY (environment,brand_id,preview_id) REFERENCES voucher_previews,
    FOREIGN KEY (environment,brand_id,recipient_id) REFERENCES wallets
);
CREATE UNIQUE INDEX one_live_voucher_offer ON voucher_offers(environment,brand_id,voucher_id) WHERE status='open';

CREATE TABLE voucher_claims (
    environment text NOT NULL, brand_id text NOT NULL, id uuid NOT NULL DEFAULT gen_random_uuid(),
    voucher_id uuid NOT NULL, claimant_id uuid NOT NULL,
    status text NOT NULL DEFAULT 'pending' CHECK (status IN ('pending','authorized','declined','closed')),
    PRIMARY KEY (environment,brand_id,id),
    UNIQUE (environment,brand_id,voucher_id,claimant_id),
    FOREIGN KEY (environment,brand_id,voucher_id) REFERENCES vouchers,
    FOREIGN KEY (environment,brand_id,claimant_id) REFERENCES wallets
);

CREATE TABLE voucher_refunds (
    environment text NOT NULL, brand_id text NOT NULL, voucher_id uuid NOT NULL,
    beneficiary_id uuid NOT NULL, requested_at timestamptz NOT NULL,
    journal_id uuid,
    PRIMARY KEY (environment,brand_id,voucher_id),
    FOREIGN KEY (environment,brand_id,voucher_id) REFERENCES vouchers,
    FOREIGN KEY (environment,brand_id,beneficiary_id) REFERENCES wallets,
    FOREIGN KEY (environment,brand_id,journal_id) REFERENCES journals
);

CREATE TABLE voucher_events (
    environment text NOT NULL, brand_id text NOT NULL, reference text NOT NULL,
    voucher_id uuid NOT NULL, actor_id uuid NOT NULL, counterparty_id uuid,
    action text NOT NULL, journal_id uuid, occurred_at timestamptz NOT NULL, detail jsonb NOT NULL,
    FOREIGN KEY (environment,brand_id,reference) REFERENCES public_financial_references,
    PRIMARY KEY (environment,brand_id,reference),
    FOREIGN KEY (environment,brand_id,voucher_id) REFERENCES vouchers,
    FOREIGN KEY (environment,brand_id,actor_id) REFERENCES wallets,
    FOREIGN KEY (environment,brand_id,counterparty_id) REFERENCES wallets,
    FOREIGN KEY (environment,brand_id,journal_id) REFERENCES journals
);
CREATE TRIGGER voucher_event_immutable BEFORE UPDATE OR DELETE ON voucher_events
FOR EACH ROW EXECUTE FUNCTION immutable_financial_record();
CREATE INDEX voucher_event_limit_idx ON voucher_events(environment,brand_id,actor_id,action,occurred_at);

CREATE TABLE voucher_results (
    environment text NOT NULL, brand_id text NOT NULL, actor_id uuid NOT NULL,
    action text NOT NULL, key text NOT NULL, fingerprint bytea NOT NULL CHECK (octet_length(fingerprint)=32),
    result jsonb NOT NULL,
    PRIMARY KEY (environment,brand_id,actor_id,action,key),
    FOREIGN KEY (environment,brand_id,actor_id) REFERENCES wallets
);
CREATE TRIGGER voucher_result_immutable BEFORE UPDATE OR DELETE ON voucher_results
FOR EACH ROW EXECUTE FUNCTION immutable_financial_record();

CREATE TABLE voucher_first_use (
    environment text NOT NULL, brand_id text NOT NULL, identity_id uuid NOT NULL,
    voucher_id uuid NOT NULL,
    PRIMARY KEY (environment,brand_id,identity_id),
    FOREIGN KEY (environment,brand_id,identity_id) REFERENCES users,
    FOREIGN KEY (environment,brand_id,voucher_id) REFERENCES vouchers
);

CREATE TABLE voucher_notices (
    environment text NOT NULL, brand_id text NOT NULL, voucher_id uuid NOT NULL,
    kind text NOT NULL, due_at timestamptz NOT NULL, processed_at timestamptz, recipient_id uuid,
    PRIMARY KEY (environment,brand_id,voucher_id,kind),
    FOREIGN KEY (environment,brand_id,voucher_id) REFERENCES vouchers,
    FOREIGN KEY (environment,brand_id,recipient_id) REFERENCES wallets
);
CREATE INDEX voucher_notice_due_idx ON voucher_notices(environment,brand_id,due_at) WHERE processed_at IS NULL;

CREATE TABLE voucher_stepups (
    environment text NOT NULL, brand_id text NOT NULL, session_digest bytea NOT NULL,
    user_id uuid NOT NULL, expires_at timestamptz NOT NULL,
    PRIMARY KEY (environment,brand_id,session_digest),
    FOREIGN KEY (environment,brand_id,session_digest) REFERENCES sessions ON DELETE CASCADE,
    FOREIGN KEY (environment,brand_id,user_id) REFERENCES wallets
);
CREATE TABLE voucher_rate (
    environment text NOT NULL, brand_id text NOT NULL, user_id uuid NOT NULL,
    lane text NOT NULL, window_start timestamptz NOT NULL, hits int NOT NULL CHECK (hits>0),
    PRIMARY KEY (environment,brand_id,user_id,lane),
    FOREIGN KEY (environment,brand_id,user_id) REFERENCES wallets
);
