CREATE TABLE wallets (
    environment text NOT NULL,
    brand_id text NOT NULL,
    user_id uuid NOT NULL,
    tier text NOT NULL DEFAULT 'standard' CHECK (tier IN ('standard','vip')),
    verified boolean NOT NULL DEFAULT false,
    enabled boolean NOT NULL DEFAULT true,
    PRIMARY KEY (environment, brand_id, user_id),
    FOREIGN KEY (environment, brand_id, user_id) REFERENCES users
);

CREATE TABLE ledger_accounts (
    environment text NOT NULL,
    brand_id text NOT NULL,
    id uuid NOT NULL DEFAULT gen_random_uuid(),
    currency text NOT NULL CHECK (currency IN ('USD','EUR')),
    owner_id uuid,
    purpose text NOT NULL CHECK (purpose IN ('wallet','funding','fee')),
    balance bigint NOT NULL DEFAULT 0,
    reserved bigint NOT NULL DEFAULT 0,
    PRIMARY KEY (environment, brand_id, id),
    UNIQUE (environment, brand_id, id, currency),
    UNIQUE NULLS NOT DISTINCT (environment, brand_id, owner_id, purpose, currency),
    FOREIGN KEY (environment, brand_id) REFERENCES brands,
    FOREIGN KEY (environment, brand_id, owner_id) REFERENCES wallets,
    CHECK ((purpose='wallet') = (owner_id IS NOT NULL)),
    CHECK (purpose <> 'funding' OR environment='sandbox'),
    CHECK (reserved >= 0 AND (purpose <> 'wallet' OR balance >= reserved)),
    CHECK (purpose='wallet' OR reserved=0)
);

CREATE TABLE journals (
    environment text NOT NULL,
    brand_id text NOT NULL,
    id uuid NOT NULL DEFAULT gen_random_uuid(),
    kind text NOT NULL CHECK (kind IN ('opening','transfer','capture','correction')),
    reference text NOT NULL CHECK (reference COLLATE "C" ~ '^TR-[0-9A-HJKMNP-TV-Z]{8}-[0-9A-HJKMNP-TV-Z]{3}-[0-9A-HJKMNP-TV-Z]{2}-[0-9A-HJKMNP-TV-Z]{5}$'),
    corrects uuid,
    posted boolean NOT NULL DEFAULT false,
    occurred_at timestamptz NOT NULL DEFAULT clock_timestamp(),
    PRIMARY KEY (environment, brand_id, id),
    UNIQUE (environment, brand_id, reference),
    FOREIGN KEY (environment, brand_id) REFERENCES brands,
    FOREIGN KEY (environment, brand_id, corrects) REFERENCES journals,
    CHECK ((kind='correction') = (corrects IS NOT NULL) AND corrects IS DISTINCT FROM id),
    CHECK (kind <> 'opening' OR environment='sandbox')
);

CREATE TABLE ledger_entries (
    environment text NOT NULL,
    brand_id text NOT NULL,
    journal_id uuid NOT NULL,
    line integer NOT NULL CHECK (line > 0),
    account_id uuid NOT NULL,
    currency text NOT NULL,
    side text NOT NULL CHECK (side IN ('debit','credit')),
    amount bigint NOT NULL CHECK (amount > 0),
    PRIMARY KEY (environment, brand_id, journal_id, line),
    FOREIGN KEY (environment, brand_id, journal_id) REFERENCES journals,
    FOREIGN KEY (environment, brand_id, account_id, currency) REFERENCES ledger_accounts (environment, brand_id, id, currency)
);

CREATE FUNCTION guard_ledger_entry() RETURNS trigger LANGUAGE plpgsql AS $$
DECLARE already_posted boolean;
BEGIN
    IF TG_OP <> 'INSERT' THEN
        RAISE EXCEPTION 'ledger entries are immutable' USING ERRCODE='23514';
    END IF;
    SELECT posted INTO STRICT already_posted FROM journals
        WHERE (environment,brand_id,id)=(NEW.environment,NEW.brand_id,NEW.journal_id) FOR UPDATE;
    IF already_posted THEN
        RAISE EXCEPTION 'journal is sealed' USING ERRCODE='23514';
    END IF;
    RETURN NEW;
END;
$$;

CREATE TRIGGER ledger_entry_guard BEFORE INSERT OR UPDATE OR DELETE ON ledger_entries
FOR EACH ROW EXECUTE FUNCTION guard_ledger_entry();

CREATE FUNCTION seal_journal() RETURNS trigger LANGUAGE plpgsql AS $$
DECLARE item record;
BEGIN
    IF TG_OP='INSERT' THEN
        IF NEW.posted THEN
            RAISE EXCEPTION 'journal must open before posting' USING ERRCODE='23514';
        END IF;
        RETURN NEW;
    END IF;
    IF TG_OP='DELETE' THEN
        RAISE EXCEPTION 'journal is immutable' USING ERRCODE='23514';
    END IF;
    IF OLD.posted OR NOT NEW.posted OR
        (NEW.environment,NEW.brand_id,NEW.id,NEW.kind,NEW.reference,NEW.occurred_at)
        IS DISTINCT FROM (OLD.environment,OLD.brand_id,OLD.id,OLD.kind,OLD.reference,OLD.occurred_at)
        OR NEW.corrects IS DISTINCT FROM OLD.corrects THEN
        RAISE EXCEPTION 'journal is immutable' USING ERRCODE='23514';
    END IF;
    IF NOT EXISTS (SELECT 1 FROM ledger_entries WHERE (environment,brand_id,journal_id)=(NEW.environment,NEW.brand_id,NEW.id))
       OR EXISTS (
        SELECT 1 FROM ledger_entries WHERE (environment,brand_id,journal_id)=(NEW.environment,NEW.brand_id,NEW.id)
        GROUP BY currency HAVING sum(CASE side WHEN 'credit' THEN amount ELSE -amount END) <> 0
    ) THEN
        RAISE EXCEPTION 'journal must balance by currency' USING ERRCODE='23514';
    END IF;

    FOR item IN
        SELECT account_id, sum(CASE side WHEN 'credit' THEN amount ELSE -amount END) AS delta
        FROM ledger_entries WHERE (environment,brand_id,journal_id)=(NEW.environment,NEW.brand_id,NEW.id)
        GROUP BY account_id ORDER BY account_id
    LOOP
        UPDATE ledger_accounts SET balance=(balance::numeric + item.delta)::bigint
            WHERE (environment,brand_id,id)=(NEW.environment,NEW.brand_id,item.account_id);
    END LOOP;
    RETURN NEW;
END;
$$;

CREATE TRIGGER journal_guard BEFORE INSERT OR UPDATE OR DELETE ON journals
FOR EACH ROW EXECUTE FUNCTION seal_journal();

CREATE FUNCTION require_posted_journal() RETURNS trigger LANGUAGE plpgsql AS $$
BEGIN
    IF NOT EXISTS (SELECT 1 FROM journals
        WHERE (environment,brand_id,id)=(NEW.environment,NEW.brand_id,NEW.id) AND posted) THEN
        RAISE EXCEPTION 'journal must be posted before commit' USING ERRCODE='23514';
    END IF;
    RETURN NULL;
END;
$$;

CREATE CONSTRAINT TRIGGER journal_commit_guard AFTER INSERT ON journals
DEFERRABLE INITIALLY DEFERRED FOR EACH ROW EXECUTE FUNCTION require_posted_journal();

CREATE TABLE financial_policies (
    environment text NOT NULL,
    brand_id text NOT NULL,
    version integer NOT NULL CHECK (version > 0),
    standard_bps integer NOT NULL CHECK (standard_bps BETWEEN 0 AND 10000),
    vip_bps integer NOT NULL CHECK (vip_bps BETWEEN 0 AND 10000),
    issuance_unverified bigint NOT NULL CHECK (issuance_unverified >= 0),
    withdrawal_unverified bigint NOT NULL CHECK (withdrawal_unverified >= 0),
    withdrawal_verified bigint NOT NULL CHECK (withdrawal_verified >= 0),
    PRIMARY KEY (environment, brand_id, version),
    FOREIGN KEY (environment, brand_id) REFERENCES brands
);

CREATE FUNCTION immutable_financial_record() RETURNS trigger LANGUAGE plpgsql AS $$
BEGIN
    RAISE EXCEPTION 'financial record is immutable' USING ERRCODE='23514';
END;
$$;
CREATE TRIGGER policy_immutable BEFORE UPDATE OR DELETE ON financial_policies
FOR EACH ROW EXECUTE FUNCTION immutable_financial_record();

CREATE TABLE active_financial_policies (
    environment text NOT NULL,
    brand_id text NOT NULL,
    version integer NOT NULL,
    PRIMARY KEY (environment, brand_id),
    FOREIGN KEY (environment, brand_id, version) REFERENCES financial_policies
);

CREATE TABLE usage_buckets (
    environment text NOT NULL,
    brand_id text NOT NULL,
    user_id uuid NOT NULL,
    kind text NOT NULL CHECK (kind IN ('issuance','withdrawal')),
    month date NOT NULL CHECK (extract(day from month)=1),
    reserved bigint NOT NULL DEFAULT 0 CHECK (reserved >= 0),
    consumed bigint NOT NULL DEFAULT 0 CHECK (consumed >= 0),
    PRIMARY KEY (environment, brand_id, user_id, kind, month),
    FOREIGN KEY (environment, brand_id, user_id) REFERENCES wallets
);

CREATE TABLE financial_holds (
    environment text NOT NULL,
    brand_id text NOT NULL,
    id uuid NOT NULL DEFAULT gen_random_uuid(),
    user_id uuid NOT NULL,
    account_id uuid NOT NULL,
    currency text NOT NULL,
    amount bigint NOT NULL CHECK (amount > 0),
    status text NOT NULL DEFAULT 'reserved' CHECK (status IN ('reserved','captured','released')),
    quota_kind text,
    quota_month date,
    quota_usd_amount bigint,
    policy_version integer,
    captured_journal uuid,
    PRIMARY KEY (environment, brand_id, id),
    FOREIGN KEY (environment, brand_id, user_id) REFERENCES wallets,
    FOREIGN KEY (environment, brand_id, account_id, currency) REFERENCES ledger_accounts (environment,brand_id,id,currency),
    FOREIGN KEY (environment, brand_id, user_id, quota_kind, quota_month) REFERENCES usage_buckets,
    FOREIGN KEY (environment, brand_id, policy_version) REFERENCES financial_policies,
    FOREIGN KEY (environment, brand_id, captured_journal) REFERENCES journals,
    CHECK ((quota_kind IS NULL AND quota_month IS NULL AND quota_usd_amount IS NULL AND policy_version IS NULL)
        OR (quota_kind IS NOT NULL AND quota_month IS NOT NULL AND quota_usd_amount IS NOT NULL AND quota_usd_amount > 0 AND policy_version IS NOT NULL)),
    CHECK ((status='captured') = (captured_journal IS NOT NULL))
);

CREATE TABLE transfer_previews (
    environment text NOT NULL,
    brand_id text NOT NULL,
    id uuid NOT NULL DEFAULT gen_random_uuid(),
    actor_id uuid NOT NULL,
    recipient_id uuid NOT NULL,
    currency text NOT NULL CHECK (currency IN ('USD','EUR')),
    tier text NOT NULL CHECK (tier IN ('standard','vip')),
    principal bigint NOT NULL CHECK (principal > 0),
    fee bigint NOT NULL CHECK (fee >= 0),
    total bigint NOT NULL CHECK (total::numeric = principal::numeric + fee),
    net bigint NOT NULL CHECK (net=principal),
    policy_version integer NOT NULL,
    expires_at timestamptz NOT NULL,
    PRIMARY KEY (environment, brand_id, id),
    FOREIGN KEY (environment, brand_id, actor_id) REFERENCES wallets,
    FOREIGN KEY (environment, brand_id, recipient_id) REFERENCES wallets,
    FOREIGN KEY (environment, brand_id, policy_version) REFERENCES financial_policies,
    CHECK (actor_id <> recipient_id)
);

CREATE TABLE transfers (
    environment text NOT NULL,
    brand_id text NOT NULL,
    journal_id uuid NOT NULL,
    preview_id uuid NOT NULL,
    PRIMARY KEY (environment, brand_id, journal_id),
    UNIQUE (environment, brand_id, preview_id),
    FOREIGN KEY (environment, brand_id, journal_id) REFERENCES journals,
    FOREIGN KEY (environment, brand_id, preview_id) REFERENCES transfer_previews
);

CREATE INDEX previews_actor_idx ON transfer_previews (environment, brand_id, actor_id, id);
CREATE INDEX previews_recipient_idx ON transfer_previews (environment, brand_id, recipient_id, id);

CREATE TABLE operation_results (
    environment text NOT NULL,
    brand_id text NOT NULL,
    actor_id uuid NOT NULL,
    command text NOT NULL,
    key text NOT NULL CHECK (char_length(key) BETWEEN 1 AND 100),
    fingerprint bytea NOT NULL CHECK (octet_length(fingerprint)=32),
    journal_id uuid NOT NULL,
    result jsonb NOT NULL,
    PRIMARY KEY (environment, brand_id, actor_id, command, key),
    FOREIGN KEY (environment, brand_id, actor_id) REFERENCES wallets,
    FOREIGN KEY (environment, brand_id, journal_id) REFERENCES journals
);

CREATE TABLE financial_outbox (
    environment text NOT NULL,
    brand_id text NOT NULL,
    id uuid NOT NULL DEFAULT gen_random_uuid(),
    journal_id uuid NOT NULL,
    event_type text NOT NULL,
    payload jsonb NOT NULL,
    occurred_at timestamptz NOT NULL DEFAULT clock_timestamp(),
    PRIMARY KEY (environment, brand_id, id),
    UNIQUE (environment, brand_id, journal_id, event_type),
    FOREIGN KEY (environment, brand_id, journal_id) REFERENCES journals
);
CREATE TRIGGER preview_immutable BEFORE UPDATE OR DELETE ON transfer_previews
FOR EACH ROW EXECUTE FUNCTION immutable_financial_record();
CREATE TRIGGER transfer_immutable BEFORE UPDATE OR DELETE ON transfers
FOR EACH ROW EXECUTE FUNCTION immutable_financial_record();
CREATE TRIGGER result_immutable BEFORE UPDATE OR DELETE ON operation_results
FOR EACH ROW EXECUTE FUNCTION immutable_financial_record();
