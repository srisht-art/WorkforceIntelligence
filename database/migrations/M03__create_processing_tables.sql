-- =============================================================================
-- Migration: M03__create_processing_tables.sql
-- Purpose:   Create processing foundation tables (processing_job,
--            duplicate_group, processing_outcome) with composite FKs,
--            classification matrix checks, and job-lifecycle protection.
-- Authority: WI-DBD-001 v0.3 §4–6, PRD v1.7 §6.3–6.5, §7.2, §7.4
-- Depends:   M02__create_ingestion_tables.sql
-- Note:      Idempotency unique index is isolated in
--            database/pending/M03_idempotency_index_pending.sql (DB-11).
-- =============================================================================

BEGIN;

CREATE TABLE IF NOT EXISTS wi_process.processing_job (
    job_id                    BIGINT GENERATED ALWAYS AS IDENTITY PRIMARY KEY,
    batch_id                  BIGINT      NOT NULL,
    git_commit_hash           CHAR(40)    NOT NULL, -- Assumes 40-char SHA-1 Git commit hash (DB-09)
    validation_config_version TEXT        NOT NULL,
    idempotency_key           CHAR(64)    NOT NULL,
    is_forced_rerun           BOOLEAN     NOT NULL DEFAULT FALSE,
    job_status                TEXT        NOT NULL,
    started_at                TIMESTAMPTZ NOT NULL DEFAULT now(),
    completed_at              TIMESTAMPTZ NULL,

    CONSTRAINT fk_processing_job_batch
        FOREIGN KEY (batch_id)
        REFERENCES wi_ingest.ingestion_batch (batch_id)
        ON DELETE RESTRICT,

    CONSTRAINT chk_processing_job_git_hash_hex
        CHECK (git_commit_hash ~ '^[0-9a-f]{40}$'),
    CONSTRAINT chk_processing_job_idempotency_hex
        CHECK (idempotency_key ~ '^[0-9a-f]{64}$'),
    CONSTRAINT chk_processing_job_status
        CHECK (job_status IN ('RUNNING', 'SUCCESS', 'PARTIAL_SUCCESS', 'FAILED')),
    CONSTRAINT chk_processing_job_timestamps
        CHECK (completed_at IS NULL OR completed_at >= started_at),
    CONSTRAINT chk_processing_job_lifecycle_ts
        CHECK (
            (job_status = 'RUNNING' AND completed_at IS NULL)
            OR (job_status IN ('SUCCESS', 'PARTIAL_SUCCESS', 'FAILED') AND completed_at IS NOT NULL)
        ),

    -- Supports composite FK from processing_outcome and published_snapshot (DB-01)
    CONSTRAINT uq_processing_job_id_batch
        UNIQUE (job_id, batch_id)
);

COMMENT ON TABLE wi_process.processing_job IS 'Tracks each processing execution, idempotency key, Git commit, and lifecycle status.';

-- Prevent terminal job states from transitioning back to RUNNING (DB-19)
CREATE OR REPLACE FUNCTION wi_process.fn_prevent_terminal_job_reopen()
RETURNS TRIGGER
LANGUAGE plpgsql
AS $$
BEGIN
    IF OLD.job_status IN ('SUCCESS', 'PARTIAL_SUCCESS', 'FAILED')
       AND NEW.job_status IS DISTINCT FROM OLD.job_status THEN
        RAISE EXCEPTION 'Terminal job_status (%) cannot transition to %', OLD.job_status, NEW.job_status;
    END IF;
    RETURN NEW;
END;
$$;

DROP TRIGGER IF EXISTS trg_processing_job_terminal_state ON wi_process.processing_job;
CREATE TRIGGER trg_processing_job_terminal_state
    BEFORE UPDATE ON wi_process.processing_job
    FOR EACH ROW
    EXECUTE FUNCTION wi_process.fn_prevent_terminal_job_reopen();

CREATE TABLE IF NOT EXISTS wi_process.duplicate_group (
    duplicate_group_id BIGINT  GENERATED ALWAYS AS IDENTITY PRIMARY KEY,
    job_id             BIGINT  NOT NULL,
    employee_number    TEXT    NOT NULL,
    is_conflicting     BOOLEAN NOT NULL,

    CONSTRAINT fk_duplicate_group_job
        FOREIGN KEY (job_id)
        REFERENCES wi_process.processing_job (job_id)
        ON DELETE RESTRICT,

    CONSTRAINT uq_duplicate_group_job_emp
        UNIQUE (job_id, employee_number),
    -- Supports composite FK from processing_outcome enforcing job + employee_number consistency (DB-02)
    CONSTRAINT uq_duplicate_group_id_job_emp
        UNIQUE (duplicate_group_id, job_id, employee_number)
);

COMMENT ON TABLE wi_process.duplicate_group IS 'Scopes duplicate EmployeeNumber groups to a processing_job.';

CREATE TABLE IF NOT EXISTS wi_process.processing_outcome (
    outcome_id              BIGINT   GENERATED ALWAYS AS IDENTITY PRIMARY KEY,
    job_id                  BIGINT   NOT NULL,
    batch_id                BIGINT   NOT NULL,
    source_record_id        BIGINT   NOT NULL,
    duplicate_group_id      BIGINT   NULL,
    classification          TEXT     NOT NULL,
    employee_number         TEXT     NULL,
    warning_flags           JSONB    NULL,
    quarantine_reason       TEXT     NULL,
    transformed_payload     JSONB    NULL,
    canonical_business_hash CHAR(64) NULL,

    -- Composite FKs enforce batch consistency across job and source_record (DB-01)
    CONSTRAINT fk_outcome_job_batch
        FOREIGN KEY (job_id, batch_id)
        REFERENCES wi_process.processing_job (job_id, batch_id)
        ON DELETE RESTRICT,
    CONSTRAINT fk_outcome_source_batch
        FOREIGN KEY (source_record_id, batch_id)
        REFERENCES wi_ingest.source_record (source_record_id, batch_id)
        ON DELETE RESTRICT,
    -- Composite FK enforces duplicate_group belongs to same job and employee_number (DB-02)
    CONSTRAINT fk_outcome_duplicate_group
        FOREIGN KEY (duplicate_group_id, job_id, employee_number)
        REFERENCES wi_process.duplicate_group (duplicate_group_id, job_id, employee_number)
        ON DELETE RESTRICT,

    CONSTRAINT uq_outcome_job_source_record
        UNIQUE (job_id, source_record_id),

    CONSTRAINT chk_outcome_classification
        CHECK (classification IN ('ACCEPTED', 'ACCEPTED_WITH_WARNING', 'DUPLICATE_IDENTICAL', 'QUARANTINED')),
    CONSTRAINT chk_outcome_business_hash_hex
        CHECK (canonical_business_hash IS NULL OR canonical_business_hash ~ '^[0-9a-f]{64}$'),

    -- DB-03: Accepted outcomes must have non-null employee_number
    CONSTRAINT chk_outcome_accepted_emp_not_null
        CHECK (classification NOT IN ('ACCEPTED', 'ACCEPTED_WITH_WARNING') OR employee_number IS NOT NULL),

    -- DB-05 / DB-13: Classification-specific conditional constraints
    CONSTRAINT chk_outcome_quarantined_fields
        CHECK (
            classification <> 'QUARANTINED'
            OR (quarantine_reason IS NOT NULL AND transformed_payload IS NULL AND canonical_business_hash IS NULL)
        ),
    CONSTRAINT chk_outcome_non_quarantined_fields
        CHECK (
            classification = 'QUARANTINED'
            OR (quarantine_reason IS NULL AND transformed_payload IS NOT NULL AND canonical_business_hash IS NOT NULL)
        ),
    CONSTRAINT chk_outcome_warning_flags_required
        CHECK (classification <> 'ACCEPTED_WITH_WARNING' OR warning_flags IS NOT NULL),
    CONSTRAINT chk_outcome_duplicate_group_required
        CHECK (classification <> 'DUPLICATE_IDENTICAL' OR duplicate_group_id IS NOT NULL),
    -- AUD-05: ACCEPTED records must not belong to a duplicate group
    CONSTRAINT chk_outcome_accepted_no_dup_group
        CHECK (classification <> 'ACCEPTED' OR duplicate_group_id IS NULL),
    -- AUD-01: Prevent MATCH SIMPLE composite-FK NULL bypass when duplicate_group_id is set
    CONSTRAINT chk_outcome_dup_group_requires_emp
        CHECK (duplicate_group_id IS NULL OR employee_number IS NOT NULL)
);

COMMENT ON TABLE wi_process.processing_outcome IS 'Mutually exclusive outcome per source_record per processing_job. Confidential.';

-- Enforce uniqueness of accepted canonical EmployeeNumber per processing_job
CREATE UNIQUE INDEX IF NOT EXISTS uq_outcome_accepted_emp_per_job
    ON wi_process.processing_outcome (job_id, employee_number)
    WHERE classification IN ('ACCEPTED', 'ACCEPTED_WITH_WARNING');

CREATE INDEX IF NOT EXISTS idx_outcome_job_classification
    ON wi_process.processing_outcome (job_id, classification);

-- Cross-table constraint trigger: if duplicate_group.is_conflicting = TRUE, all members must be QUARANTINED (DB-02 / DB-12)
CREATE OR REPLACE FUNCTION wi_process.fn_check_conflicting_group_quarantined()
RETURNS TRIGGER
LANGUAGE plpgsql
AS $$
BEGIN
    IF EXISTS (
        SELECT 1
        FROM wi_process.duplicate_group dg
        JOIN wi_process.processing_outcome po
          ON po.duplicate_group_id = dg.duplicate_group_id
         AND po.job_id = dg.job_id
        WHERE dg.job_id = NEW.job_id
          AND dg.is_conflicting = TRUE
          AND po.classification <> 'QUARANTINED'
    ) THEN
        RAISE EXCEPTION 'Conflicting duplicate_group in job % must have all member outcomes QUARANTINED', NEW.job_id;
    END IF;
    RETURN NULL;
END;
$$;

DROP TRIGGER IF EXISTS trg_outcome_conflicting_group_quarantined ON wi_process.processing_outcome;
CREATE CONSTRAINT TRIGGER trg_outcome_conflicting_group_quarantined
    AFTER INSERT OR UPDATE ON wi_process.processing_outcome
    DEFERRABLE INITIALLY DEFERRED
    FOR EACH ROW
    EXECUTE FUNCTION wi_process.fn_check_conflicting_group_quarantined();

-- AUD-02: Companion trigger when duplicate_group.is_conflicting changes after outcomes exist
DROP TRIGGER IF EXISTS trg_duplicate_group_conflicting_quarantined ON wi_process.duplicate_group;
CREATE CONSTRAINT TRIGGER trg_duplicate_group_conflicting_quarantined
    AFTER UPDATE OF is_conflicting ON wi_process.duplicate_group
    DEFERRABLE INITIALLY DEFERRED
    FOR EACH ROW
    EXECUTE FUNCTION wi_process.fn_check_conflicting_group_quarantined();

COMMIT;

-- =============================================================================
-- Rollback Guidance:
--   DROP TABLE IF EXISTS wi_process.processing_outcome;
--   DROP TABLE IF EXISTS wi_process.duplicate_group;
--   DROP TABLE IF EXISTS wi_process.processing_job;
--   DROP FUNCTION IF EXISTS wi_process.fn_check_conflicting_group_quarantined();
--   DROP FUNCTION IF EXISTS wi_process.fn_prevent_terminal_job_reopen();
-- =============================================================================
