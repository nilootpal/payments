BEGIN;

-- citext compares text without regard to case, so Alice@Example.com and
-- alice@example.com are the same email, and the unique constraint knows it
CREATE EXTENSION IF NOT EXISTS citext;

CREATE TABLE users (
    id            UUID        PRIMARY KEY DEFAULT gen_random_uuid(),
    email         CITEXT      NOT NULL UNIQUE CHECK (length(email) <= 254),
    -- argon2id, in the PHC string format: the parameters, the salt and the
    -- hash, in one string. Never the password itself
    password_hash TEXT        NOT NULL,
    created_at    TIMESTAMPTZ NOT NULL DEFAULT NOW()
);

COMMIT;