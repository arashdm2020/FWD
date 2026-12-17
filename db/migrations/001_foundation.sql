CREATE TABLE brands (
    environment text NOT NULL CHECK (environment IN ('sandbox', 'production')),
    id text NOT NULL,
    PRIMARY KEY (environment, id)
);

-- Username policy v1: lowercase ASCII canonical keys, with original spelling preserved.
-- Registration and its confusable/reserved-name review are outside this migration.
CREATE TABLE users (
    environment text NOT NULL,
    brand_id text NOT NULL,
    id uuid NOT NULL,
    username text NOT NULL CHECK (username COLLATE "C" ~ '^[A-Za-z][A-Za-z0-9_]{2,31}$'),
    username_key text GENERATED ALWAYS AS (lower(username COLLATE "C")) STORED,
    display_name text NOT NULL,
    PRIMARY KEY (environment, brand_id, id),
    UNIQUE (environment, brand_id, username_key),
    FOREIGN KEY (environment, brand_id) REFERENCES brands(environment, id)
);

CREATE FUNCTION preserve_username() RETURNS trigger LANGUAGE plpgsql AS $$
BEGIN
    IF NEW.username IS DISTINCT FROM OLD.username THEN
        RAISE EXCEPTION 'username is immutable' USING ERRCODE = '23514';
    END IF;
    RETURN NEW;
END;
$$;

CREATE TRIGGER immutable_username BEFORE UPDATE ON users
FOR EACH ROW EXECUTE FUNCTION preserve_username();

CREATE TABLE identity_links (
    environment text NOT NULL,
    brand_id text NOT NULL,
    provider text NOT NULL,
    subject text NOT NULL,
    user_id uuid NOT NULL,
    PRIMARY KEY (environment, brand_id, provider, subject),
    FOREIGN KEY (environment, brand_id, user_id) REFERENCES users(environment, brand_id, id)
);

CREATE TABLE locale_preferences (
    environment text NOT NULL,
    brand_id text NOT NULL,
    user_id uuid NOT NULL,
    locale text NOT NULL CHECK (locale IN ('en', 'fa')),
    PRIMARY KEY (environment, brand_id, user_id),
    FOREIGN KEY (environment, brand_id, user_id) REFERENCES users(environment, brand_id, id)
);

CREATE TABLE sessions (
    environment text NOT NULL,
    brand_id text NOT NULL,
    digest bytea NOT NULL CHECK (octet_length(digest) = 32),
    user_id uuid NOT NULL,
    expires_at timestamptz NOT NULL,
    PRIMARY KEY (environment, brand_id, digest),
    FOREIGN KEY (environment, brand_id, user_id) REFERENCES users(environment, brand_id, id)
);
CREATE INDEX sessions_expiry ON sessions (environment, brand_id, expires_at);
