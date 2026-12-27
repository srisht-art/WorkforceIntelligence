-- =============================================================================
-- M05__create_publication_control.sql
-- Publication control foundation: TD-04 / TD-05
-- Prerequisites: M01-M04 and completed OD-12 security baseline.
-- Aggregate publication tables and orchestration functions are deferred.
-- =============================================================================

\set ON_ERROR_STOP on

BEGIN;

-- ---------------------------------------------------------------------------
-- 1. Snapshot registry
-- ---------------------------------------------------------------------------
CREATE TABLE wi_pub.published_snapshot (
    snapshot_id BIGINT GENERATED ALWAYS AS IDENTITY PRIMARY KEY,
    job_id BIGINT NOT NULL,
    batch_id BIGINT NOT NULL,
    is_eligible_for_reporting BOOLEAN NOT NULL DEFAULT FALSE,
    is_partial_publication BOOLEAN NOT NULL DEFAULT FALSE,
    partial_approval_reason TEXT,
    approved_by TEXT,
    published_at TIMESTAMPTZ,

    CONSTRAINT fk_published_snapshot_job_batch
        FOREIGN KEY (job_id, batch_id)
        REFERENCES wi_process.processing_job (job_id, batch_id)
        ON DELETE RESTRICT,

    CONSTRAINT uq_published_snapshot_job
        UNIQUE (job_id),

    CONSTRAINT chk_snapshot_partial_approval
        CHECK (
            (NOT is_partial_publication
             AND partial_approval_reason IS NULL
             AND approved_by IS NULL)
            OR
            (is_partial_publication
             AND NULLIF(btrim(partial_approval_reason), '') IS NOT NULL
             AND NULLIF(btrim(approved_by), '') IS NOT NULL)
        ),

    CONSTRAINT chk_snapshot_publication_timestamp
        CHECK (
            (NOT is_eligible_for_reporting AND published_at IS NULL)
            OR
            (is_eligible_for_reporting AND published_at IS NOT NULL)
        )
);

COMMENT ON TABLE wi_pub.published_snapshot IS
'Immutable publication registry with controlled eligibility transition.';

-- ---------------------------------------------------------------------------
-- 2. Publication manifest
-- ---------------------------------------------------------------------------
CREATE TABLE wi_pub.publication_manifest (
    snapshot_id BIGINT PRIMARY KEY,
    source_version_ref TEXT NOT NULL,
    processing_version_ref TEXT NOT NULL,
    reporting_dataset_version TEXT NOT NULL,
    validation_outcome TEXT NOT NULL,
    privacy_validation_outcome TEXT NOT NULL,
    canonical_content_hash CHAR(64) NOT NULL,
    created_at TIMESTAMPTZ NOT NULL DEFAULT now(),

    CONSTRAINT fk_manifest_snapshot
        FOREIGN KEY (snapshot_id)
        REFERENCES wi_pub.published_snapshot (snapshot_id)
        ON DELETE RESTRICT,

    CONSTRAINT chk_manifest_validation
        CHECK (validation_outcome IN ('PASSED', 'FAILED')),

    CONSTRAINT chk_manifest_privacy
        CHECK (privacy_validation_outcome IN ('PASSED', 'FAILED')),

    CONSTRAINT chk_manifest_hash
        CHECK (canonical_content_hash ~ '^[0-9a-f]{64}$'),

    CONSTRAINT chk_manifest_version_refs
        CHECK (
            NULLIF(btrim(source_version_ref), '') IS NOT NULL
            AND NULLIF(btrim(processing_version_ref), '') IS NOT NULL
            AND NULLIF(btrim(reporting_dataset_version), '') IS NOT NULL
        )
);

COMMENT ON TABLE wi_pub.publication_manifest IS
'Insert-only provenance and validation record for a publication snapshot.';

-- ---------------------------------------------------------------------------
-- 3. Active snapshot pointer
-- ---------------------------------------------------------------------------
CREATE TABLE wi_pub.active_snapshot_pointer (
    pointer_id SMALLINT PRIMARY KEY,
    active_snapshot_id BIGINT NOT NULL,
    updated_at TIMESTAMPTZ NOT NULL DEFAULT now(),
    updated_by TEXT NOT NULL,

    CONSTRAINT chk_active_pointer_singleton
        CHECK (pointer_id = 1),

    CONSTRAINT fk_active_pointer_snapshot
        FOREIGN KEY (active_snapshot_id)
        REFERENCES wi_pub.published_snapshot (snapshot_id)
        ON DELETE RESTRICT,

    CONSTRAINT chk_active_pointer_actor
        CHECK (NULLIF(btrim(updated_by), '') IS NOT NULL)
);

COMMENT ON TABLE wi_pub.active_snapshot_pointer IS
'Singleton pointer to the active eligible reporting snapshot.';

-- ---------------------------------------------------------------------------
-- 4. Refresh control
-- ---------------------------------------------------------------------------
CREATE TABLE wi_pub.refresh_control (
    refresh_id BIGINT GENERATED ALWAYS AS IDENTITY PRIMARY KEY,
    semantic_model_id TEXT NOT NULL,
    snapshot_id BIGINT NOT NULL,
    refresh_status TEXT NOT NULL DEFAULT 'IN_PROGRESS',
    started_at TIMESTAMPTZ NOT NULL DEFAULT now(),
    completed_at TIMESTAMPTZ,
    abandoned_reason TEXT,
    pbi_refresh_request_id TEXT,

    CONSTRAINT fk_refresh_snapshot
        FOREIGN KEY (snapshot_id)
        REFERENCES wi_pub.published_snapshot (snapshot_id)
        ON DELETE RESTRICT,

    CONSTRAINT chk_refresh_status
        CHECK (
            refresh_status IN
            ('IN_PROGRESS', 'SUCCEEDED', 'FAILED', 'ABANDONED')
        ),

    CONSTRAINT chk_refresh_lifecycle
        CHECK (
            (refresh_status = 'IN_PROGRESS'
             AND completed_at IS NULL
             AND abandoned_reason IS NULL)
            OR
            (refresh_status IN ('SUCCEEDED', 'FAILED')
             AND completed_at IS NOT NULL
             AND abandoned_reason IS NULL)
            OR
            (refresh_status = 'ABANDONED'
             AND completed_at IS NOT NULL
             AND NULLIF(btrim(abandoned_reason), '') IS NOT NULL)
        ),

    CONSTRAINT chk_refresh_model_id
        CHECK (NULLIF(btrim(semantic_model_id), '') IS NOT NULL)
);

CREATE UNIQUE INDEX uq_refresh_one_in_progress_per_model
    ON wi_pub.refresh_control (semantic_model_id)
    WHERE refresh_status = 'IN_PROGRESS';

CREATE INDEX idx_refresh_control_snapshot
    ON wi_pub.refresh_control (snapshot_id);

-- ---------------------------------------------------------------------------
-- 5. Publication lock assertion
-- Row-level FOR UPDATE serialises concurrent transactions.
-- The logical flag must also be TRUE during publication operations.
-- ---------------------------------------------------------------------------
CREATE OR REPLACE FUNCTION wi_pub.fn_assert_publication_lock()
RETURNS VOID
LANGUAGE plpgsql
AS $$
DECLARE
    v_is_locked BOOLEAN;
BEGIN
    SELECT is_locked
      INTO v_is_locked
      FROM wi_audit.processing_lock
     WHERE lock_id = 1
     FOR UPDATE;

    IF NOT FOUND OR v_is_locked IS DISTINCT FROM TRUE THEN
        RAISE EXCEPTION
            'Publication requires processing_lock lock_id=1 to be acquired';
    END IF;
END;
$$;

-- ---------------------------------------------------------------------------
-- 6. Snapshot insert, eligibility and immutability guard
-- ---------------------------------------------------------------------------
CREATE OR REPLACE FUNCTION wi_pub.fn_guard_published_snapshot()
RETURNS TRIGGER
LANGUAGE plpgsql
AS $$
DECLARE
    v_job_status TEXT;
    v_validation TEXT;
    v_privacy TEXT;
BEGIN
    IF TG_OP = 'DELETE' THEN
        RAISE EXCEPTION 'Published snapshots cannot be deleted';
    END IF;

    PERFORM wi_pub.fn_assert_publication_lock();

    IF TG_OP = 'INSERT' THEN
        IF NEW.is_eligible_for_reporting IS TRUE
           OR NEW.published_at IS NOT NULL THEN
            RAISE EXCEPTION
                'A snapshot must be inserted as ineligible';
        END IF;

        SELECT job_status
          INTO v_job_status
          FROM wi_process.processing_job
         WHERE job_id = NEW.job_id
           AND batch_id = NEW.batch_id;

        IF v_job_status IS NULL
           OR v_job_status NOT IN ('SUCCESS', 'PARTIAL_SUCCESS') THEN
            RAISE EXCEPTION
                'Only completed successful processing jobs can be published';
        END IF;


        RETURN NEW;
    END IF;

    -- Updates may only perform FALSE -> TRUE eligibility transition.
    IF OLD.is_eligible_for_reporting IS TRUE
       OR NEW.is_eligible_for_reporting IS NOT TRUE THEN
        RAISE EXCEPTION
            'Only one FALSE-to-TRUE eligibility transition is permitted';
    END IF;

    IF NEW.snapshot_id IS DISTINCT FROM OLD.snapshot_id
       OR NEW.job_id IS DISTINCT FROM OLD.job_id
       OR NEW.batch_id IS DISTINCT FROM OLD.batch_id
       OR NEW.is_partial_publication IS DISTINCT FROM OLD.is_partial_publication
       OR NEW.partial_approval_reason IS DISTINCT FROM OLD.partial_approval_reason
       OR NEW.approved_by IS DISTINCT FROM OLD.approved_by THEN
        RAISE EXCEPTION 'Snapshot metadata is immutable';
    END IF;

    SELECT validation_outcome, privacy_validation_outcome
      INTO v_validation, v_privacy
      FROM wi_pub.publication_manifest
     WHERE snapshot_id = OLD.snapshot_id;

    IF NOT FOUND THEN
        RAISE EXCEPTION 'Publication manifest is required';
    END IF;

    IF v_validation <> 'PASSED' OR v_privacy <> 'PASSED' THEN
        RAISE EXCEPTION
            'Both data validation and privacy validation must pass';
    END IF;

    NEW.published_at := clock_timestamp();

    RETURN NEW;
END;
$$;

CREATE TRIGGER trg_guard_published_snapshot
BEFORE INSERT OR UPDATE OR DELETE ON wi_pub.published_snapshot
FOR EACH ROW
EXECUTE FUNCTION wi_pub.fn_guard_published_snapshot();

-- ---------------------------------------------------------------------------
-- 7. Manifest insert-only guard
-- ---------------------------------------------------------------------------
CREATE OR REPLACE FUNCTION wi_pub.fn_guard_publication_manifest()
RETURNS TRIGGER
LANGUAGE plpgsql
AS $$
BEGIN
    IF TG_OP <> 'INSERT' THEN
        RAISE EXCEPTION 'Publication manifests are immutable';
    END IF;

    PERFORM wi_pub.fn_assert_publication_lock();

    IF NOT EXISTS (
        SELECT 1
          FROM wi_pub.published_snapshot
         WHERE snapshot_id = NEW.snapshot_id
           AND is_eligible_for_reporting IS FALSE
    ) THEN
        RAISE EXCEPTION
            'Manifest must belong to an existing ineligible snapshot';
    END IF;

    RETURN NEW;
END;
$$;

CREATE TRIGGER trg_guard_publication_manifest
BEFORE INSERT OR UPDATE OR DELETE ON wi_pub.publication_manifest
FOR EACH ROW
EXECUTE FUNCTION wi_pub.fn_guard_publication_manifest();

-- ---------------------------------------------------------------------------
-- 8. Active pointer guard
-- ---------------------------------------------------------------------------
CREATE OR REPLACE FUNCTION wi_pub.fn_guard_active_snapshot_pointer()
RETURNS TRIGGER
LANGUAGE plpgsql
AS $$
BEGIN
    IF TG_OP = 'DELETE' THEN
        RAISE EXCEPTION 'Active snapshot pointer cannot be deleted';
    END IF;

    PERFORM wi_pub.fn_assert_publication_lock();

    IF TG_OP = 'UPDATE'
       AND NEW.pointer_id IS DISTINCT FROM OLD.pointer_id THEN
        RAISE EXCEPTION 'Active pointer identity cannot change';
    END IF;

    IF NOT EXISTS (
        SELECT 1
          FROM wi_pub.published_snapshot
         WHERE snapshot_id = NEW.active_snapshot_id
           AND is_eligible_for_reporting IS TRUE
    ) THEN
        RAISE EXCEPTION
            'Active pointer must reference an eligible snapshot';
    END IF;

    IF NULLIF(btrim(NEW.updated_by), '') IS NULL THEN
        RAISE EXCEPTION 'Pointer update actor is required';
    END IF;

    NEW.updated_at := clock_timestamp();

    RETURN NEW;
END;
$$;

CREATE TRIGGER trg_guard_active_snapshot_pointer
BEFORE INSERT OR UPDATE OR DELETE ON wi_pub.active_snapshot_pointer
FOR EACH ROW
EXECUTE FUNCTION wi_pub.fn_guard_active_snapshot_pointer();

-- ---------------------------------------------------------------------------
-- 9. Refresh lifecycle guard
-- ---------------------------------------------------------------------------
CREATE OR REPLACE FUNCTION wi_pub.fn_guard_refresh_control()
RETURNS TRIGGER
LANGUAGE plpgsql
AS $$
BEGIN
    IF TG_OP = 'DELETE' THEN
        RAISE EXCEPTION 'Refresh history cannot be deleted';
    END IF;

    IF TG_OP = 'INSERT' THEN
        IF NEW.refresh_status <> 'IN_PROGRESS'
           OR NEW.completed_at IS NOT NULL
           OR NEW.abandoned_reason IS NOT NULL
           OR NEW.pbi_refresh_request_id IS NOT NULL THEN
            RAISE EXCEPTION
                'New refresh records must start IN_PROGRESS';
        END IF;

        IF NOT EXISTS (
            SELECT 1
              FROM wi_pub.active_snapshot_pointer p
              JOIN wi_pub.published_snapshot s
                ON s.snapshot_id = p.active_snapshot_id
             WHERE p.active_snapshot_id = NEW.snapshot_id
               AND s.is_eligible_for_reporting IS TRUE
        ) THEN
            RAISE EXCEPTION
                'Refresh must pin the currently active eligible snapshot';
        END IF;

        RETURN NEW;
    END IF;

    IF OLD.refresh_status <> 'IN_PROGRESS' THEN
        RAISE EXCEPTION 'Terminal refresh records are immutable';
    END IF;

    IF NEW.refresh_id IS DISTINCT FROM OLD.refresh_id
       OR NEW.semantic_model_id IS DISTINCT FROM OLD.semantic_model_id
       OR NEW.snapshot_id IS DISTINCT FROM OLD.snapshot_id
       OR NEW.started_at IS DISTINCT FROM OLD.started_at THEN
        RAISE EXCEPTION 'Refresh identity and snapshot pin are immutable';
    END IF;

    -- Permit one request-ID update while the refresh remains in progress.
    IF NEW.refresh_status = 'IN_PROGRESS' THEN
        IF OLD.pbi_refresh_request_id IS NOT NULL
           OR NULLIF(btrim(NEW.pbi_refresh_request_id), '') IS NULL
           OR NEW.completed_at IS NOT NULL
           OR NEW.abandoned_reason IS NOT NULL THEN
            RAISE EXCEPTION
                'Only a one-time Power BI request-ID update is permitted';
        END IF;

        RETURN NEW;
    END IF;

    IF NEW.refresh_status NOT IN ('SUCCEEDED', 'FAILED', 'ABANDONED') THEN
        RAISE EXCEPTION 'Invalid refresh state transition';
    END IF;

    IF NEW.completed_at IS NULL THEN
        RAISE EXCEPTION 'Terminal refresh requires completed_at';
    END IF;

    IF NEW.refresh_status = 'ABANDONED'
       AND NULLIF(btrim(NEW.abandoned_reason), '') IS NULL THEN
        RAISE EXCEPTION
            'ABANDONED requires a reconciliation reason';
    END IF;

    IF NEW.refresh_status IN ('SUCCEEDED', 'FAILED')
       AND NEW.abandoned_reason IS NOT NULL THEN
        RAISE EXCEPTION
            'Only ABANDONED refreshes may have abandoned_reason';
    END IF;

    IF NEW.pbi_refresh_request_id
       IS DISTINCT FROM OLD.pbi_refresh_request_id THEN
        RAISE EXCEPTION
            'Power BI request ID cannot be changed during terminal transition';
    END IF;

    RETURN NEW;
END;
$$;

CREATE TRIGGER trg_guard_refresh_control
BEFORE INSERT OR UPDATE OR DELETE ON wi_pub.refresh_control
FOR EACH ROW
EXECUTE FUNCTION wi_pub.fn_guard_refresh_control();

-- ---------------------------------------------------------------------------
-- 10. Ownership and permissions
-- ---------------------------------------------------------------------------
ALTER TABLE wi_pub.published_snapshot OWNER TO wi_db_owner;
ALTER TABLE wi_pub.publication_manifest OWNER TO wi_db_owner;
ALTER TABLE wi_pub.active_snapshot_pointer OWNER TO wi_db_owner;
ALTER TABLE wi_pub.refresh_control OWNER TO wi_db_owner;

ALTER FUNCTION wi_pub.fn_assert_publication_lock() OWNER TO wi_db_owner;
ALTER FUNCTION wi_pub.fn_guard_published_snapshot() OWNER TO wi_db_owner;
ALTER FUNCTION wi_pub.fn_guard_publication_manifest() OWNER TO wi_db_owner;
ALTER FUNCTION wi_pub.fn_guard_active_snapshot_pointer() OWNER TO wi_db_owner;
ALTER FUNCTION wi_pub.fn_guard_refresh_control() OWNER TO wi_db_owner;

REVOKE ALL ON ALL TABLES IN SCHEMA wi_pub FROM PUBLIC;
REVOKE ALL ON ALL TABLES IN SCHEMA wi_pub FROM wi_report_reader;
REVOKE ALL ON ALL SEQUENCES IN SCHEMA wi_pub FROM PUBLIC;
REVOKE ALL ON ALL FUNCTIONS IN SCHEMA wi_pub FROM PUBLIC;

GRANT USAGE ON SCHEMA wi_pub TO wi_pub_svc;

GRANT SELECT, INSERT
    ON wi_pub.published_snapshot
    TO wi_pub_svc;

GRANT UPDATE (is_eligible_for_reporting)
    ON wi_pub.published_snapshot
    TO wi_pub_svc;

GRANT SELECT, INSERT
    ON wi_pub.publication_manifest
    TO wi_pub_svc;

GRANT SELECT, INSERT
    ON wi_pub.active_snapshot_pointer
    TO wi_pub_svc;

GRANT UPDATE (active_snapshot_id, updated_at, updated_by)
    ON wi_pub.active_snapshot_pointer
    TO wi_pub_svc;

GRANT SELECT, INSERT
    ON wi_pub.refresh_control
    TO wi_pub_svc;

GRANT UPDATE (
    refresh_status,
    completed_at,
    abandoned_reason,
    pbi_refresh_request_id
)
    ON wi_pub.refresh_control
    TO wi_pub_svc;

GRANT USAGE ON ALL SEQUENCES IN SCHEMA wi_pub TO wi_pub_svc;

-- Trigger helper is called by publication triggers under invoker rights.
GRANT EXECUTE ON FUNCTION wi_pub.fn_assert_publication_lock()
    TO wi_pub_svc;

COMMIT;

-- =============================================================================
-- M05 control-table foundation created.
-- Publication orchestration, aggregate tables, hash canonicalisation,
-- approval authority and Power BI API integration remain separate work.
-- =============================================================================
