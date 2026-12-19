INSERT INTO brands (environment, id)
VALUES ('production', 'fwd')
ON CONFLICT DO NOTHING;

CREATE TABLE telegram_auth_replays (
    environment text NOT NULL
        CHECK (environment = 'production'),

    brand_id text NOT NULL,

    replay_digest bytea NOT NULL
        CHECK (octet_length(replay_digest) = 32),

    telegram_user_id bigint NOT NULL
        CHECK (telegram_user_id > 0),

    auth_date timestamptz NOT NULL,

    consumed_at timestamptz NOT NULL
        DEFAULT clock_timestamp(),

    expires_at timestamptz NOT NULL,

    PRIMARY KEY (
        environment,
        brand_id,
        replay_digest
    ),

    FOREIGN KEY (environment, brand_id)
        REFERENCES brands(environment, id),

    CHECK (expires_at > auth_date)
);

CREATE INDEX telegram_auth_replays_expiry
ON telegram_auth_replays (
    environment,
    brand_id,
    expires_at
);
