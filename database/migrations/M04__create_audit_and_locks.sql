-- =============================================================================
-- Migration: M04__create_audit_and_locks.sql
-- Purpose:   Create audit_log (append-only) and processing_lock (single-row
--            concurrency lock) in wi_audit.
-- Authority: WI-DBD-001 v0.3 §5, §7, PRD v1.7 §6.7, §7.5
-- Depends:   M01__create_schemas.sql
-- =============================================================================

BEGIN;

CREATE TABLE IF NOT EXISTS wi_audit.processing_lock (
    lock_id            SMALLINT    PRIMARY KEY,
    is_locked          BOOLEAN     NOT NULL DEFAULT FALSE,
    locked_by          TEXT        NULL,
    operation_type     TEXT        NULL,
    locked_at          TIMESTAMPTZ NULL,
    expires_at         TIMESTAMPTZ NULL,
    cleared_by         TEXT        NULL,
    stale_clear_reason TEXT        NULL,

    CONSTRAINT chk_processing_lock_singleton
        CHECK (lock_id = 1),
    CONSTRAINT chk_processing_lock_state
        CHECK (
            (is_locked = FALSE AND locked_by IS NULL AND operation_type IS NULL AND locked_at IS NULL)
            OR (is_locked = TRUE AND locked_by IS NOT NULL AND operation_type IS NOT NULL AND locked_at IS NOT NULL)
        )
);

COMMENT ON TABLE wi_audit.processing_lock IS 'Single-row concurrency lock serialising ingestion, retry, forced rerun, partial approval, publication, and re-pinning (PRD §7.5).';

-- AUD-03: Seed the required singleton lock row
INSERT INTO wi_audit.processing_lock (lock_id, is_locked)
VALUES (1, FALSE)
ON CONFLICT (lock_id) DO NOTHING;

CREATE TABLE IF NOT EXISTS wi_audit.audit_log (
    audit_id      BIGINT      GENERATED ALWAYS AS IDENTITY PRIMARY KEY,
    event_type    TEXT        NOT NULL,
    actor         TEXT        NOT NULL,
    target_entity TEXT        NOT NULL,
    target_id     BIGINT      NULL,
    details       JSONB       NULL,
    occurred_at   TIMESTAMPTZ NOT NULL DEFAULT now()
);

COMMENT ON TABLE wi_audit.audit_log IS 'Append-only operational audit trail.';

-- Enforce append-only behaviour on audit_log (DB-10)
CREATE OR REPLACE FUNCTION wi_audit.fn_audit_log_immutable()
RETURNS TRIGGER
LANGUAGE plpgsql
AS $$
BEGIN
    RAISE EXCEPTION 'wi_audit.audit_log is append-only; % is not permitted', TG_OP;
END;
$$;

DROP TRIGGER IF EXISTS trg_audit_log_append_only ON wi_audit.audit_log;
CREATE TRIGGER trg_audit_log_append_only
    BEFORE UPDATE OR DELETE ON wi_audit.audit_log
    FOR EACH ROW
    EXECUTE FUNCTION wi_audit.fn_audit_log_immutable();

COMMIT;

-- =============================================================================
-- Rollback Guidance:
--   DROP TABLE IF EXISTS wi_audit.audit_log;
--   DROP TABLE IF EXISTS wi_audit.processing_lock;
--   DROP FUNCTION IF EXISTS wi_audit.fn_audit_log_immutable();
-- =============================================================================
