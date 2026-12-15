BEGIN;

-- A transfer is a saga. Its row says where the saga is, at all times.
CREATE TABLE transfers (
    id                  UUID        PRIMARY KEY DEFAULT gen_random_uuid(),
    user_id             UUID        NOT NULL,
    idempotency_key     TEXT        NOT NULL,
    from_wallet_id      UUID        NOT NULL,
    to_wallet_id        UUID        NOT NULL CHECK (to_wallet_id <> from_wallet_id),
    amount              BIGINT      NOT NULL CHECK (amount > 0),
    currency            TEXT        NOT NULL CHECK (currency ~ '^[A-Z]{3}$'),
    -- A CHECK, not an enum: states come and go as saga grows.
    state               TEXT        NOT NULL DEFAULT 'pending' CHECK (state IN ('pending', 'funds_held', 'completed', 'compensating', 'failed', 'reversed')),
    failure_reason      TEXT        NOT NULL DEFAULT '',
    -- tries of the current step, and when the next one is due
    attempts            INTEGER     NOT NULL DEFAULT 0,
    next_attempt_at     TIMESTAMPTZ NOT NULL DEFAULT NOW(),
    -- bumped by every write: optimistic concurrency
    version             INTEGER     NOT NULL DEFAULT 1,
    created_at          TIMESTAMPTZ NOT NULL DEFAULT NOW(),
    updated_at          TIMESTAMPTZ NOT NULL DEFAULT NOW(),
    UNIQUE (user_id, idempotency_key),
    CHECK ((state IN ('compensating', 'failed', 'reversed')) = (failure_reason <> ''))
);

-- Which unfinished transfers are due?
CREATE INDEX transfer_due_idx ON transfers (next_attempt_at)
    WHERE state IN ('pending', 'funds_held', 'compensating');

-- Every try of every step: the saga's history.
CREATE TABLE transfer_steps (
    id          BIGINT      GENERATED ALWAYS AS IDENTITY PRIMARY KEY,
    transfer_id UUID        NOT NULL REFERENCES transfers(id),
    step        TEXT        NOT NULL,
    outcome     TEXT        NOT NULL CHECK (outcome IN ('succeeded', 'rejected', 'failed')),
    detail      TEXT        NOT NULL DEFAULT '',
    created_at  TIMESTAMPTZ NOT NULL DEFAULT NOW()
);

CREATE INDEX transfer_steps_transfer_id_idx ON transfer_steps (transfer_id, id);

COMMIT;