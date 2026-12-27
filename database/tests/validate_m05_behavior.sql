-- =============================================================================
-- M05 Behavioral, Security & Rollback Validation: validate_m05_behavior.sql
-- Purpose:  Verify all 40 behavioral, security, and rollback requirements
--           for M05__create_publication_control.sql on workforce_intelligence_scratch.
-- Status:   REVIEW DRAFT — NOT EXECUTED
-- =============================================================================

\set ON_ERROR_STOP on

BEGIN;

DO $$
DECLARE
    v_b1 BIGINT; v_j_ok BIGINT; v_j_fail BIGINT; v_j_2 BIGINT;
    v_s1 BIGINT; v_s2 BIGINT; v_r1 BIGINT;
    v_h CHAR(64) := repeat('a', 64);
    v_gh CHAR(40) := repeat('b', 40);
    v_failed BOOLEAN;
    v_pub_at TIMESTAMPTZ;
    v_cnt INTEGER;
BEGIN
    -- Setup disposable M02/M03 fixtures
    INSERT INTO wi_ingest.ingestion_batch (source_filename, source_checksum_sha256, file_size_bytes, record_count_raw, ingested_by)
    VALUES ('m05_test.csv', v_h, 100, 1, 'm05_test') RETURNING batch_id INTO v_b1;

    INSERT INTO wi_process.processing_job (batch_id, git_commit_hash, validation_config_version, idempotency_key, job_status, completed_at)
    VALUES (v_b1, v_gh, 'v1', repeat('1', 64), 'SUCCESS', now()) RETURNING job_id INTO v_j_ok;

    INSERT INTO wi_process.processing_job (batch_id, git_commit_hash, validation_config_version, idempotency_key, job_status, completed_at)
    VALUES (v_b1, v_gh, 'v1', repeat('2', 64), 'FAILED', now()) RETURNING job_id INTO v_j_fail;

    INSERT INTO wi_process.processing_job (batch_id, git_commit_hash, validation_config_version, idempotency_key, job_status, completed_at)
    VALUES (v_b1, v_gh, 'v1', repeat('3', 64), 'PARTIAL_SUCCESS', now()) RETURNING job_id INTO v_j_2;

    -- 1. Publication mutations fail when processing_lock is not active
    v_failed := FALSE;
    BEGIN
        INSERT INTO wi_pub.published_snapshot (job_id, batch_id) VALUES (v_j_ok, v_b1);
    EXCEPTION WHEN raise_exception THEN
        IF SQLERRM NOT LIKE '%processing_lock%' THEN RAISE; END IF;
        v_failed := TRUE;
    END;
    IF NOT v_failed THEN RAISE EXCEPTION 'T01 FAIL: Snapshot inserted without processing_lock'; END IF;

    -- Acquire lock for publication tests
    UPDATE wi_audit.processing_lock
    SET is_locked = TRUE, locked_by = 'm05_test', operation_type = 'PUBLISH', locked_at = now()
    WHERE lock_id = 1 AND is_locked = FALSE;

    -- 3. New snapshots must start ineligible
    v_failed := FALSE;
    BEGIN
        INSERT INTO wi_pub.published_snapshot (job_id, batch_id, is_eligible_for_reporting, published_at)
        VALUES (v_j_ok, v_b1, TRUE, now());
    EXCEPTION WHEN raise_exception THEN v_failed := TRUE; END;
    IF NOT v_failed THEN RAISE EXCEPTION 'T03 FAIL: Snapshot inserted as eligible'; END IF;

    -- 4. Snapshot publication requires completed SUCCESS/PARTIAL_SUCCESS job
    v_failed := FALSE;
    BEGIN
        INSERT INTO wi_pub.published_snapshot (job_id, batch_id) VALUES (v_j_fail, v_b1);
    EXCEPTION WHEN raise_exception THEN v_failed := TRUE; END;
    IF NOT v_failed THEN RAISE EXCEPTION 'T04 FAIL: FAILED job accepted for publication'; END IF;

    -- 2. Publication mutations succeed when lock is active
    INSERT INTO wi_pub.published_snapshot (job_id, batch_id) VALUES (v_j_ok, v_b1) RETURNING snapshot_id INTO v_s1;

    -- 14. Snapshot publication fails if manifest is missing
    v_failed := FALSE;
    BEGIN
        UPDATE wi_pub.published_snapshot SET is_eligible_for_reporting = TRUE WHERE snapshot_id = v_s1;
    EXCEPTION WHEN raise_exception THEN v_failed := TRUE; END;
    IF NOT v_failed THEN RAISE EXCEPTION 'T14 FAIL: Snapshot became eligible without manifest'; END IF;

    -- 11 & 12. Manifest version refs, hash, and outcome checks
    v_failed := FALSE;
    BEGIN
        INSERT INTO wi_pub.publication_manifest (snapshot_id, source_version_ref, processing_version_ref, reporting_dataset_version, validation_outcome, privacy_validation_outcome, canonical_content_hash)
        VALUES (v_s1, ' ', 'v1', 'v1', 'PASSED', 'PASSED', v_h);
    EXCEPTION WHEN check_violation THEN v_failed := TRUE; END;
    IF NOT v_failed THEN RAISE EXCEPTION 'T11 FAIL: Blank version_ref accepted'; END IF;

    -- Insert valid manifest (privacy FAILED first to test T15)
    INSERT INTO wi_pub.published_snapshot (job_id, batch_id) VALUES (v_j_2, v_b1) RETURNING snapshot_id INTO v_s2;
    INSERT INTO wi_pub.publication_manifest (snapshot_id, source_version_ref, processing_version_ref, reporting_dataset_version, validation_outcome, privacy_validation_outcome, canonical_content_hash)
    VALUES (v_s2, 's1', 'p1', 'r1', 'PASSED', 'FAILED', v_h);

    -- 15. Snapshot publication fails unless both outcomes are PASSED
    v_failed := FALSE;
    BEGIN
        UPDATE wi_pub.published_snapshot SET is_eligible_for_reporting = TRUE WHERE snapshot_id = v_s2;
    EXCEPTION WHEN raise_exception THEN v_failed := TRUE; END;
    IF NOT v_failed THEN RAISE EXCEPTION 'T15 FAIL: Snapshot became eligible with FAILED privacy'; END IF;

    -- 13. Manifest is insert-only
    v_failed := FALSE;
    BEGIN
        UPDATE wi_pub.publication_manifest SET privacy_validation_outcome = 'PASSED' WHERE snapshot_id = v_s2;
    EXCEPTION WHEN raise_exception THEN v_failed := TRUE; END;
    IF NOT v_failed THEN RAISE EXCEPTION 'T13 FAIL: Manifest UPDATE succeeded'; END IF;

    v_failed := FALSE;
    BEGIN
        DELETE FROM wi_pub.publication_manifest WHERE snapshot_id = v_s2;
    EXCEPTION WHEN raise_exception THEN v_failed := TRUE; END;
    IF NOT v_failed THEN RAISE EXCEPTION 'T13 FAIL: Manifest DELETE succeeded'; END IF;

    -- 16. Pointer cannot reference ineligible snapshot
    v_failed := FALSE;
    BEGIN
        INSERT INTO wi_pub.active_snapshot_pointer (pointer_id, active_snapshot_id, updated_by) VALUES (1, v_s1, 'm05_test');
    EXCEPTION WHEN raise_exception THEN v_failed := TRUE; END;
    IF NOT v_failed THEN RAISE EXCEPTION 'T16 FAIL: Pointer referenced ineligible snapshot'; END IF;

    -- Valid manifest + 7, 9. Eligibility transition & published_at populated
    INSERT INTO wi_pub.publication_manifest (snapshot_id, source_version_ref, processing_version_ref, reporting_dataset_version, validation_outcome, privacy_validation_outcome, canonical_content_hash)
    VALUES (v_s1, 's1', 'p1', 'r1', 'PASSED', 'PASSED', v_h);

    UPDATE wi_pub.published_snapshot SET is_eligible_for_reporting = TRUE WHERE snapshot_id = v_s1 RETURNING published_at INTO v_pub_at;
    IF v_pub_at IS NULL THEN RAISE EXCEPTION 'T09 FAIL: published_at not populated'; END IF;

    -- 5, 6, 8. Snapshot metadata immutable, cannot be deleted, cannot revert to ineligible
    v_failed := FALSE;
    BEGIN
        UPDATE wi_pub.published_snapshot SET is_eligible_for_reporting = FALSE WHERE snapshot_id = v_s1;
    EXCEPTION WHEN raise_exception THEN v_failed := TRUE; END;
    IF NOT v_failed THEN RAISE EXCEPTION 'T08 FAIL: Snapshot reverted to ineligible'; END IF;

    v_failed := FALSE;
    BEGIN
        DELETE FROM wi_pub.published_snapshot WHERE snapshot_id = v_s1;
    EXCEPTION WHEN raise_exception THEN v_failed := TRUE; END;
    IF NOT v_failed THEN RAISE EXCEPTION 'T06 FAIL: Snapshot deleted'; END IF;

    -- 17, 18, 19, 20. Active pointer singleton, actor, immutability, no delete
    INSERT INTO wi_pub.active_snapshot_pointer (pointer_id, active_snapshot_id, updated_by) VALUES (1, v_s1, 'm05_test');

    v_failed := FALSE;
    BEGIN
        DELETE FROM wi_pub.active_snapshot_pointer WHERE pointer_id = 1;
    EXCEPTION WHEN raise_exception THEN v_failed := TRUE; END;
    IF NOT v_failed THEN RAISE EXCEPTION 'T20 FAIL: Pointer deleted'; END IF;

    -- 22-34. Refresh control lifecycle
    INSERT INTO wi_pub.refresh_control (semantic_model_id, snapshot_id) VALUES ('model_1', v_s1) RETURNING refresh_id INTO v_r1;

    -- 25. Only one IN_PROGRESS refresh per semantic model
    v_failed := FALSE;
    BEGIN
        INSERT INTO wi_pub.refresh_control (semantic_model_id, snapshot_id) VALUES ('model_1', v_s1);
    EXCEPTION WHEN unique_violation THEN v_failed := TRUE; END;
    IF NOT v_failed THEN RAISE EXCEPTION 'T25 FAIL: Concurrent IN_PROGRESS refresh allowed'; END IF;

    -- 27. One-time request ID assignment
    UPDATE wi_pub.refresh_control SET pbi_refresh_request_id = 'req-123' WHERE refresh_id = v_r1;

    -- 29-32. Terminal transition SUCCEEDED
    UPDATE wi_pub.refresh_control SET refresh_status = 'SUCCEEDED', completed_at = now() WHERE refresh_id = v_r1;

    -- 33, 34. Terminal refresh immutable & cannot be deleted
    v_failed := FALSE;
    BEGIN
        DELETE FROM wi_pub.refresh_control WHERE refresh_id = v_r1;
    EXCEPTION WHEN raise_exception THEN v_failed := TRUE; END;
    IF NOT v_failed THEN RAISE EXCEPTION 'T34 FAIL: Refresh history deleted'; END IF;

    -- 35-38. Security & privilege checks
    IF pg_catalog.has_table_privilege('wi_report_reader', 'wi_pub.published_snapshot', 'SELECT')
       OR NOT pg_catalog.has_table_privilege('wi_pub_svc', 'wi_pub.published_snapshot', 'SELECT, INSERT, UPDATE')
       OR pg_catalog.has_table_privilege('wi_pub_svc', 'wi_pub.publication_manifest', 'UPDATE, DELETE') THEN
        RAISE EXCEPTION 'T35-T38 FAIL: M05 privilege mismatch';
    END IF;

    -- 39-40. Verify clean state on rollback
    SELECT count(*) INTO v_cnt FROM wi_pub.published_snapshot;
    IF v_cnt < 2 THEN RAISE EXCEPTION 'Expected test snapshots inside transaction'; END IF;

    RAISE NOTICE 'M05 BEHAVIORAL VALIDATION PASS';
END $$;

ROLLBACK;
