BEGIN;

-- One row per idempotency key: the proof that a request ran, and the response
-- we sent, so a retry gets the same answer instead of running again.
CREATE TABLE idempotency_keys (
    -- who sent the key: clients choose keys, so they're only unique per caller
    scope         TEXT        NOT NULL,
    key           TEXT        NOT NULL,
    -- SHA-256 of the method, the path and the canonical body
    fingerprint   BYTEA       NOT NULL,
    status        TEXT        NOT NULL DEFAULT 'in_progress' CHECK (status IN ('in_progress', 'completed', 'failed')),
    -- the response we sent replayed byte for byte
    response_code INTEGER,
    response_body BYTEA,
    created_at    TIMESTAMPTZ NOT NULL DEFAULT NOW(),
    -- when the request last claimed the key: a claim that's too old was abandoned
    locked_at     TIMESTAMPTZ NOT NULL DEFAULT NOW(),
    completed_at  TIMESTAMPTZ,
    expires_at    TIMESTAMPTZ NOT NULL,
    PRIMARY KEY (scope, key),
    -- a completed key always has its response, and only a completed key does
    CHECK ((status = 'completed') = (response_code IS NOT NULL AND response_body IS NOT NULL))
);

-- The cleanup job deletes expired keys, oldest first
CREATE INDEX idempotency_keys_expires_at_idx ON idempotency_keys (expires_at);

COMMIT;