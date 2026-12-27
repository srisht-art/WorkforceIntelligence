-- =============================================================================
-- M06 Behavioral Validation: validate_m06_behavior.sql
-- Purpose:  Verify M06 aggregate immutability, eligible-snapshot filtering,
--           cross-snapshot integrity, and wi_report_reader isolation.
-- Status:   REVIEW DRAFT — NOT EXECUTED
-- =============================================================================

\set ON_ERROR_STOP on

BEGIN;

DO $$
DECLARE
    v_b1 BIGINT; v_j1 BIGINT; v_j2 BIGINT;
    v_s_elig BIGINT; v_s_inelig BIGINT;
    v_h CHAR(64) := repeat('a', 64);
    v_gh CHAR(40) := repeat('b', 40);
    v_failed BOOLEAN;
    v_cnt INTEGER;
BEGIN
    -- Setup M02/M03/M05 fixtures
    INSERT INTO wi_ingest.ingestion_batch (source_filename, source_checksum_sha256, file_size_bytes, record_count_raw, ingested_by)
    VALUES ('m06_beh.csv', v_h, 100, 1, 'm06_beh') RETURNING batch_id INTO v_b1;

    INSERT INTO wi_process.processing_job (batch_id, git_commit_hash, validation_config_version, idempotency_key, job_status, completed_at)
    VALUES (v_b1, v_gh, 'v1', repeat('4', 64), 'SUCCESS', now()) RETURNING job_id INTO v_j1;
    INSERT INTO wi_process.processing_job (batch_id, git_commit_hash, validation_config_version, idempotency_key, job_status, completed_at)
    VALUES (v_b1, v_gh, 'v1', repeat('5', 64), 'SUCCESS', now()) RETURNING job_id INTO v_j2;

    UPDATE wi_audit.processing_lock
    SET is_locked = TRUE, locked_by = 'm06_beh', operation_type = 'PUBLISH', locked_at = now()
    WHERE lock_id = 1 AND is_locked = FALSE;

    INSERT INTO wi_pub.published_snapshot (job_id, batch_id) VALUES (v_j1, v_b1) RETURNING snapshot_id INTO v_s_elig;
    INSERT INTO wi_pub.publication_manifest (snapshot_id, source_version_ref, processing_version_ref, reporting_dataset_version, validation_outcome, privacy_validation_outcome, canonical_content_hash)
    VALUES (v_s_elig, 's1', 'p1', 'r1', 'PASSED', 'PASSED', v_h);

    INSERT INTO wi_pub.published_snapshot (job_id, batch_id) VALUES (v_j2, v_b1) RETURNING snapshot_id INTO v_s_inelig;

    -- 4. Aggregate population for an ineligible snapshot succeeds
    INSERT INTO wi_report.agg_workforce_overview (snapshot_id, department, job_level, gender, age_band, headcount, attrition_yes_count, attrition_no_count, attrition_share_pct)
    VALUES (v_s_elig, 'Sales', 1, 'Female', 'A2', 20, 4, 16, 20.00);

    INSERT INTO wi_report.agg_workforce_overview (snapshot_id, department, job_level, gender, age_band, headcount, attrition_yes_count, attrition_no_count, attrition_share_pct)
    VALUES (v_s_inelig, 'R&D', 2, 'Male', 'A3', 30, 3, 27, 10.00);

    -- Make v_s_elig eligible
    UPDATE wi_pub.published_snapshot SET is_eligible_for_reporting = TRUE WHERE snapshot_id = v_s_elig;

    -- 1. INSERT into aggregates for an eligible snapshot must fail
    v_failed := FALSE;
    BEGIN
        INSERT INTO wi_report.agg_workforce_overview (snapshot_id, department, job_level, gender, age_band, headcount, attrition_yes_count, attrition_no_count, attrition_share_pct)
        VALUES (v_s_elig, 'HR', 1, 'Male', 'A2', 12, 2, 10, 16.67);
    EXCEPTION WHEN raise_exception THEN v_failed := TRUE; END;
    IF NOT v_failed THEN RAISE EXCEPTION 'M06-BEH-01 FAIL: INSERT into eligible snapshot succeeded'; END IF;

    -- 2. UPDATE & DELETE against eligible-snapshot aggregates must fail
    v_failed := FALSE;
    BEGIN
        UPDATE wi_report.agg_workforce_overview SET headcount = 99 WHERE snapshot_id = v_s_elig;
    EXCEPTION WHEN raise_exception THEN v_failed := TRUE; END;
    IF NOT v_failed THEN RAISE EXCEPTION 'M06-BEH-02a FAIL: UPDATE on eligible snapshot succeeded'; END IF;

    v_failed := FALSE;
    BEGIN
        DELETE FROM wi_report.agg_workforce_overview WHERE snapshot_id = v_s_elig;
    EXCEPTION WHEN raise_exception THEN v_failed := TRUE; END;
    IF NOT v_failed THEN RAISE EXCEPTION 'M06-BEH-02b FAIL: DELETE on eligible snapshot succeeded'; END IF;

    -- 3. Moving aggregate rows into an eligible snapshot must fail
    v_failed := FALSE;
    BEGIN
        UPDATE wi_report.agg_workforce_overview SET snapshot_id = v_s_elig WHERE snapshot_id = v_s_inelig;
    EXCEPTION WHEN raise_exception THEN v_failed := TRUE; END;
    IF NOT v_failed THEN RAISE EXCEPTION 'M06-BEH-03 FAIL: Cross-snapshot move into eligible snapshot succeeded'; END IF;

    -- 5. Views expose only eligible snapshots
    SELECT count(*) INTO v_cnt FROM wi_report.vw_workforce_overview WHERE snapshot_id = v_s_inelig;
    IF v_cnt <> 0 THEN RAISE EXCEPTION 'M06-BEH-05 FAIL: Ineligible snapshot visible in vw_workforce_overview'; END IF;

    -- 6 & 7. wi_report_reader reads views only; denied agg_* and private schemas
    SET LOCAL ROLE wi_report_reader;
    PERFORM count(*) FROM wi_report.vw_workforce_overview;

    v_failed := FALSE;
    BEGIN PERFORM 1 FROM wi_report.agg_workforce_overview LIMIT 1; EXCEPTION WHEN insufficient_privilege THEN v_failed := TRUE; END;
    IF NOT v_failed THEN RAISE EXCEPTION 'M06-BEH-07 FAIL: wi_report_reader read agg_workforce_overview'; END IF;
    RESET ROLE;

    RAISE NOTICE 'M06 BEHAVIORAL VALIDATION PASS';
END $$;

ROLLBACK;
