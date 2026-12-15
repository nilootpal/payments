BEGIN;

-- Money set aside for a transfer saga, until it's captured or released.
CREATE TYPE hold_status AS ENUM ('held', 'captured', 'released');

CREATE TABLE holds (
    -- chosen by the caller: the idempotency key
    id            UUID        PRIMARY KEY,
    wallet_id     UUID        NOT NULL REFERENCES accounts (id),
    amount        BIGINT      NOT NULL CHECK (amount > 0),
    currency      TEXT        NOT NULL,
    status        hold_status NOT NULL DEFAULT 'held',
    hold_tx_id    UUID        NOT NULL REFERENCES transactions (id),
    -- where the money went in the end
    settled_to    UUID        REFERENCES accounts (id),
    settle_tx_id  UUID        REFERENCES transactions (id),
    created_at    TIMESTAMPTZ NOT NULL DEFAULT NOW(),
    settled_at    TIMESTAMPTZ,
    CHECK ((status = 'held') = (settle_tx_id IS NULL))
);

-- Held money waits in a system account, one per currency.
INSERT INTO accounts (kind, name, currency, normal_balance) VALUES
    ('system', 'holds', 'EUR', 'credit'),
    ('system', 'holds', 'USD', 'credit'),
    ('system', 'holds', 'GBP', 'credit'),
    ('system', 'holds', 'JPY', 'credit');

-- A frozen wallet can't send or receive money.
ALTER TABLE accounts ADD COLUMN frozen boolean NOT NULL DEFAULT false;

COMMIT;