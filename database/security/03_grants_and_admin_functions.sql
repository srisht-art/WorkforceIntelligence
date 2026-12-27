-- =============================================================================
-- OD-12 Step 3: 03_grants_and_admin_functions.sql
-- Purpose:  Apply least-privilege grants and create hardened 1-argument
--           SECURITY DEFINER stale-lock recovery function for wi_admin_op.
-- Status:   REVIEW DRAFT — NOT EXECUTED
-- =============================================================================

\set ON_ERROR_STOP on

BEGIN;

-- 0. Database-level CONNECT & TEMP hardening (environment-independent)
DO $$
DECLARE v_db TEXT := current_database();
BEGIN
    EXECUTE format('REVOKE ALL ON DATABASE %I FROM PUBLIC', v_db);
    EXECUTE format('GRANT CONNECT ON DATABASE %I TO wi_ingest_svc, wi_process_svc, wi_pub_svc, wi_report_reader, wi_admin_op', v_db);
    EXECUTE format('GRANT TEMP ON DATABASE %I TO wi_ingest_svc, wi_process_svc, wi_pub_svc', v_db);
END $$;

-- 1. Service & admin schema/table/sequence grants
GRANT USAGE ON SCHEMA wi_ingest, wi_audit TO wi_ingest_svc;
GRANT SELECT, INSERT ON wi_ingest.ingestion_batch, wi_ingest.source_record TO wi_ingest_svc;
GRANT USAGE ON ALL SEQUENCES IN SCHEMA wi_ingest TO wi_ingest_svc;

GRANT USAGE ON SCHEMA wi_ingest, wi_process, wi_audit TO wi_process_svc;
GRANT SELECT ON wi_ingest.ingestion_batch, wi_ingest.source_record TO wi_process_svc;
GRANT SELECT, INSERT, UPDATE ON wi_process.processing_job, wi_process.duplicate_group, wi_process.processing_outcome TO wi_process_svc;
GRANT USAGE ON ALL SEQUENCES IN SCHEMA wi_process TO wi_process_svc;

GRANT USAGE ON SCHEMA wi_process, wi_pub, wi_audit, wi_report TO wi_pub_svc;
GRANT SELECT ON wi_process.processing_job, wi_process.duplicate_group, wi_process.processing_outcome TO wi_pub_svc;

-- Shared lock & audit_log INSERT for service roles
GRANT SELECT, UPDATE ON wi_audit.processing_lock TO wi_ingest_svc, wi_process_svc, wi_pub_svc;
GRANT INSERT ON wi_audit.audit_log TO wi_ingest_svc, wi_process_svc, wi_pub_svc;
GRANT USAGE ON ALL SEQUENCES IN SCHEMA wi_audit TO wi_ingest_svc, wi_process_svc, wi_pub_svc;

-- 2. Reporting reader isolation (M06 views not yet created)
GRANT USAGE ON SCHEMA wi_report TO wi_report_reader;

-- 3. Administrative role: hardened 1-argument SECURITY DEFINER stale-lock recovery
GRANT USAGE ON SCHEMA wi_audit TO wi_admin_op;

CREATE OR REPLACE FUNCTION wi_audit.fn_clear_stale_lock(p_reason TEXT)
RETURNS VOID
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = pg_catalog, wi_audit, pg_temp
AS $$
DECLARE
    v_actor        TEXT := session_user;
    v_lock         RECORD;
    v_updated_rows INTEGER;
BEGIN
    IF p_reason IS NULL OR btrim(p_reason) = '' THEN
        RAISE EXCEPTION 'stale_clear_reason is required';
    END IF;

    SELECT lock_id, is_locked, locked_by, operation_type, locked_at, expires_at
    INTO v_lock
    FROM wi_audit.processing_lock
    WHERE lock_id = 1
    FOR UPDATE;

    IF NOT FOUND THEN
        RAISE EXCEPTION 'Singleton processing_lock row (lock_id=1) not found';
    END IF;
    IF v_lock.is_locked IS NOT TRUE THEN
        RAISE EXCEPTION 'processing_lock is not currently locked';
    END IF;
    IF v_lock.expires_at IS NULL OR v_lock.expires_at > clock_timestamp() THEN
        RAISE EXCEPTION 'processing_lock has not expired yet (expires_at=%)', v_lock.expires_at;
    END IF;

    UPDATE wi_audit.processing_lock
    SET is_locked = FALSE,
        locked_by = NULL,
        operation_type = NULL,
        locked_at = NULL,
        expires_at = NULL,
        cleared_by = v_actor,
        stale_clear_reason = p_reason
    WHERE lock_id = 1;

    GET DIAGNOSTICS v_updated_rows = ROW_COUNT;
    IF v_updated_rows <> 1 THEN
        RAISE EXCEPTION 'Expected 1 processing_lock row updated, updated %', v_updated_rows;
    END IF;

    INSERT INTO wi_audit.audit_log (event_type, actor, target_entity, target_id, details)
    VALUES (
        'STALE_LOCK_CLEARED',
        v_actor,
        'processing_lock',
        1,
        jsonb_build_object(
            'reason', p_reason,
            'prior_locked_by', v_lock.locked_by,
            'prior_operation_type', v_lock.operation_type,
            'prior_locked_at', v_lock.locked_at,
            'prior_expires_at', v_lock.expires_at
        )
    );
END;
$$;

ALTER FUNCTION wi_audit.fn_clear_stale_lock(TEXT) OWNER TO wi_db_owner;
REVOKE ALL ON FUNCTION wi_audit.fn_clear_stale_lock(TEXT) FROM PUBLIC;
GRANT EXECUTE ON FUNCTION wi_audit.fn_clear_stale_lock(TEXT) TO wi_admin_op;

COMMIT;
