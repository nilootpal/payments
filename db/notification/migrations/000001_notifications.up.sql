BEGIN;

-- One row per event we notified someone about. The primary key is what makes
-- the consumer idempotent: an event delivered twice finds its row.
CREATE TABLE notifications (
    event_id   UUID        PRIMARY KEY,
    user_id    UUID        NOT NULL,
    recipient  TEXT        NOT NULL,
    subject    TEXT        NOT NULL,
    sent_at    TIMESTAMPTZ NOT NULL DEFAULT NOW()
);

-- Messages we gave up on, and why, until someone replays them.
CREATE TABLE dead_letters (
    stream      TEXT        NOT NULL,
    seq         BIGINT      NOT NULL,
    subject     TEXT        NOT NULL,
    -- exactly as it arrived: it might not even decode
    payload     BYTEA       NOT NULL,
    error       TEXT        NOT NULL,
    deliveries  INTEGER     NOT NULL,
    failed_at   TIMESTAMPTZ NOT NULL DEFAULT NOW(),
    replayed_at TIMESTAMPTZ,
    PRIMARY KEY (stream, seq)
);

COMMIT;