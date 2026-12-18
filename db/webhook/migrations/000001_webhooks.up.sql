BEGIN;

-- Where a user wants their events delivered, and the secret we sign them with.
CREATE TABLE webhook_endpoints (
    id          UUID        PRIMARY KEY,
    user_id     UUID        NOT NULL,
    url         TEXT        NOT NULL,
    event_types TEXT[]      NOT NULL,
    secret      TEXT        NOT NULL,
    created_at  TIMESTAMPTZ NOT NULL DEFAULT NOW()
);

CREATE INDEX webhook_endpoints_user_id_idx ON webhook_endpoints (user_id);

-- One row per event, per endpoint: the work queue, and the delivery log.
CREATE TABLE webhook_deliveries (
    id               UUID        PRIMARY KEY DEFAULT gen_random_uuid(),
    endpoint_id      UUID        NOT NULL REFERENCES webhook_endpoints (id) ON DELETE CASCADE,
    event_id         UUID        NOT NULL,
    event_type       TEXT        NOT NULL,
    -- the exact bytes we sign and send, every time
    payload          BYTEA       NOT NULL,
    state            TEXT        NOT NULL DEFAULT 'pending' CHECK (state IN ('pending', 'succeeded', 'failed')),
    attempts         INTEGER     NOT NULL DEFAULT 0,
    next_attempt_at  TIMESTAMPTZ NOT NULL DEFAULT NOW(),
    last_status      INTEGER     NOT NULL DEFAULT 0, -- 0: no response at all
    last_error       TEXT        NOT NULL DEFAULT '',
    last_response_ms INTEGER     NOT NULL DEFAULT 0,
    created_at       TIMESTAMPTZ NOT NULL DEFAULT NOW(),
    -- an even redelivered by NATS finds its row
    UNIQUE (endpoint_id, event_id)
);

-- The worker's question, many times a second: what's due?
CREATE INDEX webhook_deliveries_due_idx ON webhook_deliveries (next_attempt_at) WHERE state = 'pending';

COMMIT;