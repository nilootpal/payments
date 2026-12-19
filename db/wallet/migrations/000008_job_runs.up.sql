-- Every run of a scheduled job: when it ran, how it went, and what it found.
-- One run per and slot, the time it was due: a replica that wrongly
-- thinks it leads still can't run the same slot twice.
CREATE TABLE job_runs (
    id          BIGINT      GENERATED ALWAYS AS IDENTITY PRIMARY KEY,
    job         TEXT        NOT NULL,
    slot        TIMESTAMPTZ NOT NULL,
    status      TEXT        NOT NULL DEFAULT 'running' CHECK (status IN ('running', 'succeeded', 'failed')),
    summary     JSONB,
    started_at  TIMESTAMPTZ NOT NULL DEFAULT NOW(),
    finished_at TIMESTAMPTZ,
    UNIQUE (job, slot)
);