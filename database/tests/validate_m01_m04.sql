-- =============================================================================
-- Validation Script: validate_m01_m04.sql
-- Purpose:           Executable positive and negative assertion tests for M01-M04.
-- Applicable:        M01__create_schemas.sql through M04__create_audit_and_locks.sql
-- Environment:       PostgreSQL 14+ (disposable SCRATCH database ONLY)
-- WARNING:           Run ONLY against a disposable scratch database. Although
--                    wrapped in BEGIN ... ROLLBACK, PostgreSQL sequences (e.g.
--                    audit_log.audit_id) are not reset by ROLLBACK.
-- Exclusions / TODO:
--   TODO: wi_ingest.source_record row-level trigger does not prevent TRUNCATE.
--   TODO: wi_audit.audit_log row-level trigger does not prevent TRUNCATE.
--   TODO: wi_audit.processing_lock singleton row deletion protection is not implemented.
--   TODO: DB-11 idempotency index remains pending and is not tested here.
-- Execution Status:  NOT EXECUTED (statically reviewed only)
-- =============================================================================

\set ON_ERROR_STOP on

BEGIN;

-- =============================================================================
-- 1. M01: Schema Existence (pg_catalog.pg_namespace)
-- =============================================================================
DO $$
DECLARE v_count INTEGER;
BEGIN
    SELECT count(*) INTO v_count
    FROM pg_catalog.pg_namespace
    WHERE nspname IN ('wi_ingest', 'wi_process', 'wi_pub', 'wi_audit', 'wi_report');
    IF v_count <> 5 THEN
        RAISE EXCEPTION 'M01 FAIL: Expected 5 schemas in pg_namespace, found %', v_count;
    END IF;
    RAISE NOTICE 'M01 PASS';
END $$;

-- =============================================================================
-- 2. M02: Ingestion Foundation Tests
-- =============================================================================
DO $$
DECLARE
    v_batch_id BIGINT;
    v_src_id BIGINT;
    v_h CHAR(64) := repeat('a', 64);
    v_unexpected BOOLEAN;
    v_c TEXT;
BEGIN
    INSERT INTO wi_ingest.ingestion_batch (source_filename, source_checksum_sha256, file_size_bytes, record_count_raw, ingested_by)
    VALUES ('test.csv', v_h, 100, 1, 'test_runner') RETURNING batch_id INTO v_batch_id;

    -- Invalid checksum
    v_unexpected := FALSE;
    BEGIN
        INSERT INTO wi_ingest.ingestion_batch (source_filename, source_checksum_sha256, file_size_bytes, record_count_raw, ingested_by)
        VALUES ('bad.csv', 'not_a_hash', 100, 1, 'test_runner');
        v_unexpected := TRUE;
    EXCEPTION WHEN check_violation THEN
        GET STACKED DIAGNOSTICS v_c = CONSTRAINT_NAME;
        IF v_c IS DISTINCT FROM 'chk_ingestion_batch_checksum_hex' THEN RAISE EXCEPTION 'Expected chk_ingestion_batch_checksum_hex, got %', v_c; END IF;
    END;
    IF v_unexpected THEN RAISE EXCEPTION 'M02 FAIL: invalid checksum accepted'; END IF;

    -- Negative file_size
    v_unexpected := FALSE;
    BEGIN
        INSERT INTO wi_ingest.ingestion_batch (source_filename, source_checksum_sha256, file_size_bytes, record_count_raw, ingested_by)
        VALUES ('neg_size.csv', v_h, -1, 1, 'test_runner');
        v_unexpected := TRUE;
    EXCEPTION WHEN check_violation THEN
        GET STACKED DIAGNOSTICS v_c = CONSTRAINT_NAME;
        IF v_c IS DISTINCT FROM 'chk_ingestion_batch_file_size' THEN RAISE EXCEPTION 'Expected chk_ingestion_batch_file_size, got %', v_c; END IF;
    END;
    IF v_unexpected THEN RAISE EXCEPTION 'M02 FAIL: negative file_size accepted'; END IF;

    -- Negative record_count
    v_unexpected := FALSE;
    BEGIN
        INSERT INTO wi_ingest.ingestion_batch (source_filename, source_checksum_sha256, file_size_bytes, record_count_raw, ingested_by)
        VALUES ('neg_cnt.csv', v_h, 100, -1, 'test_runner');
        v_unexpected := TRUE;
    EXCEPTION WHEN check_violation THEN
        GET STACKED DIAGNOSTICS v_c = CONSTRAINT_NAME;
        IF v_c IS DISTINCT FROM 'chk_ingestion_batch_record_count' THEN RAISE EXCEPTION 'Expected chk_ingestion_batch_record_count, got %', v_c; END IF;
    END;
    IF v_unexpected THEN RAISE EXCEPTION 'M02 FAIL: negative record_count accepted'; END IF;

    -- Valid source_record
    INSERT INTO wi_ingest.source_record (batch_id, source_row_number, employee_number, raw_payload, row_hash_sha256)
    VALUES (v_batch_id, 1, '1001', '{"EmployeeNumber":"1001"}'::jsonb, v_h) RETURNING source_record_id INTO v_src_id;

    -- source_row_number = 0
    v_unexpected := FALSE;
    BEGIN
        INSERT INTO wi_ingest.source_record (batch_id, source_row_number, employee_number, raw_payload, row_hash_sha256)
        VALUES (v_batch_id, 0, '1002', '{}'::jsonb, v_h);
        v_unexpected := TRUE;
    EXCEPTION WHEN check_violation THEN
        GET STACKED DIAGNOSTICS v_c = CONSTRAINT_NAME;
        IF v_c IS DISTINCT FROM 'chk_source_record_row_number' THEN RAISE EXCEPTION 'Expected chk_source_record_row_number, got %', v_c; END IF;
    END;
    IF v_unexpected THEN RAISE EXCEPTION 'M02 FAIL: source_row_number=0 accepted'; END IF;

    -- Invalid row_hash_sha256
    v_unexpected := FALSE;
    BEGIN
        INSERT INTO wi_ingest.source_record (batch_id, source_row_number, employee_number, raw_payload, row_hash_sha256)
        VALUES (v_batch_id, 2, '1002', '{}'::jsonb, 'bad_hash');
        v_unexpected := TRUE;
    EXCEPTION WHEN check_violation THEN
        GET STACKED DIAGNOSTICS v_c = CONSTRAINT_NAME;
        IF v_c IS DISTINCT FROM 'chk_source_record_row_hash_hex' THEN RAISE EXCEPTION 'Expected chk_source_record_row_hash_hex, got %', v_c; END IF;
    END;
    IF v_unexpected THEN RAISE EXCEPTION 'M02 FAIL: invalid row_hash_sha256 accepted'; END IF;

    -- Duplicate source_row_number
    v_unexpected := FALSE;
    BEGIN
        INSERT INTO wi_ingest.source_record (batch_id, source_row_number, employee_number, raw_payload, row_hash_sha256)
        VALUES (v_batch_id, 1, '1002', '{}'::jsonb, v_h);
        v_unexpected := TRUE;
    EXCEPTION WHEN unique_violation THEN
        GET STACKED DIAGNOSTICS v_c = CONSTRAINT_NAME;
        IF v_c IS DISTINCT FROM 'uq_source_record_batch_row' THEN RAISE EXCEPTION 'Expected uq_source_record_batch_row, got %', v_c; END IF;
    END;
    IF v_unexpected THEN RAISE EXCEPTION 'M02 FAIL: duplicate source_row_number accepted'; END IF;

    -- Nonexistent batch_id
    v_unexpected := FALSE;
    BEGIN
        INSERT INTO wi_ingest.source_record (batch_id, source_row_number, employee_number, raw_payload, row_hash_sha256)
        VALUES (-999, 1, '1003', '{}'::jsonb, v_h);
        v_unexpected := TRUE;
    EXCEPTION WHEN foreign_key_violation THEN
        GET STACKED DIAGNOSTICS v_c = CONSTRAINT_NAME;
        IF v_c IS DISTINCT FROM 'fk_source_record_batch' THEN RAISE EXCEPTION 'Expected fk_source_record_batch, got %', v_c; END IF;
    END;
    IF v_unexpected THEN RAISE EXCEPTION 'M02 FAIL: nonexistent batch_id accepted'; END IF;

    -- source_record UPDATE rejected
    v_unexpected := FALSE;
    BEGIN
        UPDATE wi_ingest.source_record SET employee_number = '9999' WHERE source_record_id = v_src_id;
        v_unexpected := TRUE;
    EXCEPTION WHEN raise_exception THEN
        IF SQLERRM NOT LIKE '%immutable%' THEN RAISE; END IF;
    END;
    IF v_unexpected THEN RAISE EXCEPTION 'M02 FAIL: source_record UPDATE succeeded'; END IF;

    -- source_record DELETE rejected
    v_unexpected := FALSE;
    BEGIN
        DELETE FROM wi_ingest.source_record WHERE source_record_id = v_src_id;
        v_unexpected := TRUE;
    EXCEPTION WHEN raise_exception THEN
        IF SQLERRM NOT LIKE '%immutable%' THEN RAISE; END IF;
    END;
    IF v_unexpected THEN RAISE EXCEPTION 'M02 FAIL: source_record DELETE succeeded'; END IF;

    RAISE NOTICE 'M02 PASS';
END $$;

-- =============================================================================
-- 3. M03: Processing Foundation Tests
-- =============================================================================
DO $$
DECLARE
    v_b1 BIGINT; v_b2 BIGINT;
    v_s1 BIGINT; v_s2 BIGINT; v_s3 BIGINT; v_s4 BIGINT; v_s5 BIGINT; v_s_b2 BIGINT;
    v_sn BIGINT;
    v_j1 BIGINT;
    v_dg_ok BIGINT; v_dg_conf BIGINT;
    v_h CHAR(64) := repeat('b', 64);
    v_gh CHAR(40) := repeat('c', 40);
    v_unexpected BOOLEAN;
    v_c TEXT;
    v_cnt INTEGER;
BEGIN
    INSERT INTO wi_ingest.ingestion_batch (source_filename, source_checksum_sha256, file_size_bytes, record_count_raw, ingested_by)
    VALUES ('b1.csv', v_h, 100, 4, 't') RETURNING batch_id INTO v_b1;
    INSERT INTO wi_ingest.ingestion_batch (source_filename, source_checksum_sha256, file_size_bytes, record_count_raw, ingested_by)
    VALUES ('b2.csv', v_h, 100, 1, 't') RETURNING batch_id INTO v_b2;

    INSERT INTO wi_ingest.source_record (batch_id, source_row_number, employee_number, raw_payload, row_hash_sha256)
    VALUES (v_b1, 1, '101', '{}'::jsonb, v_h) RETURNING source_record_id INTO v_s1;
    INSERT INTO wi_ingest.source_record (batch_id, source_row_number, employee_number, raw_payload, row_hash_sha256)
    VALUES (v_b1, 2, '102', '{}'::jsonb, v_h) RETURNING source_record_id INTO v_s2;
    INSERT INTO wi_ingest.source_record (batch_id, source_row_number, employee_number, raw_payload, row_hash_sha256)
    VALUES (v_b1, 3, '102', '{}'::jsonb, v_h) RETURNING source_record_id INTO v_s3;
    INSERT INTO wi_ingest.source_record (batch_id, source_row_number, employee_number, raw_payload, row_hash_sha256)
    VALUES (v_b1, 4, '103', '{}'::jsonb, v_h) RETURNING source_record_id INTO v_s4;
    INSERT INTO wi_ingest.source_record (batch_id, source_row_number, employee_number, raw_payload, row_hash_sha256)
    VALUES (v_b2, 1, '201', '{}'::jsonb, v_h) RETURNING source_record_id INTO v_s_b2;

    -- Job negative tests: invalid git_commit_hash, invalid job_status, RUNNING+completed_at, SUCCESS without completed_at
    v_unexpected := FALSE;
    BEGIN
        INSERT INTO wi_process.processing_job (batch_id, git_commit_hash, validation_config_version, idempotency_key, job_status)
        VALUES (v_b1, 'bad_git', 'v1', v_h, 'RUNNING');
        v_unexpected := TRUE;
    EXCEPTION WHEN check_violation THEN
        GET STACKED DIAGNOSTICS v_c = CONSTRAINT_NAME;
        IF v_c IS DISTINCT FROM 'chk_processing_job_git_hash_hex' THEN RAISE EXCEPTION 'Expected chk_processing_job_git_hash_hex, got %', v_c; END IF;
    END;
    IF v_unexpected THEN RAISE EXCEPTION 'M03 FAIL: invalid git_commit_hash accepted'; END IF;

    v_unexpected := FALSE;
    BEGIN
        INSERT INTO wi_process.processing_job (batch_id, git_commit_hash, validation_config_version, idempotency_key, job_status)
        VALUES (v_b1, v_gh, 'v1', v_h, 'INVALID_STATUS');
        v_unexpected := TRUE;
    EXCEPTION WHEN check_violation THEN
        GET STACKED DIAGNOSTICS v_c = CONSTRAINT_NAME;

        -- Any invalid status also violates chk_processing_job_lifecycle_ts.
        -- PostgreSQL checks CHECK constraints in name order, so lifecycle_ts
        -- may be reported first. These two constraints cannot be isolated.
        IF v_c IS DISTINCT FROM 'chk_processing_job_lifecycle_ts'
           AND v_c IS DISTINCT FROM 'chk_processing_job_status' THEN
            RAISE EXCEPTION
                'Expected lifecycle_ts or status constraint, got %', v_c;
        END IF;
    END;
    IF v_unexpected THEN RAISE EXCEPTION 'M03 FAIL: invalid job_status accepted'; END IF;

    v_unexpected := FALSE;
    BEGIN
        INSERT INTO wi_process.processing_job (batch_id, git_commit_hash, validation_config_version, idempotency_key, job_status, completed_at)
        VALUES (v_b1, v_gh, 'v1', v_h, 'RUNNING', now());
        v_unexpected := TRUE;
    EXCEPTION WHEN check_violation THEN
        GET STACKED DIAGNOSTICS v_c = CONSTRAINT_NAME;
        IF v_c IS DISTINCT FROM 'chk_processing_job_lifecycle_ts' THEN RAISE EXCEPTION 'Expected chk_processing_job_lifecycle_ts, got %', v_c; END IF;
    END;
    IF v_unexpected THEN RAISE EXCEPTION 'M03 FAIL: RUNNING with completed_at accepted'; END IF;

    v_unexpected := FALSE;
    BEGIN
        INSERT INTO wi_process.processing_job (batch_id, git_commit_hash, validation_config_version, idempotency_key, job_status, completed_at)
        VALUES (v_b1, v_gh, 'v1', v_h, 'SUCCESS', NULL);
        v_unexpected := TRUE;
    EXCEPTION WHEN check_violation THEN
        GET STACKED DIAGNOSTICS v_c = CONSTRAINT_NAME;
        IF v_c IS DISTINCT FROM 'chk_processing_job_lifecycle_ts' THEN RAISE EXCEPTION 'Expected chk_processing_job_lifecycle_ts, got %', v_c; END IF;
    END;
    IF v_unexpected THEN RAISE EXCEPTION 'M03 FAIL: SUCCESS without completed_at accepted'; END IF;

    -- Positive: valid processing_job & duplicate_groups
    INSERT INTO wi_process.processing_job (batch_id, git_commit_hash, validation_config_version, idempotency_key, job_status)
    VALUES (v_b1, v_gh, 'v1', v_h, 'RUNNING') RETURNING job_id INTO v_j1;

    INSERT INTO wi_process.duplicate_group (job_id, employee_number, is_conflicting)
    VALUES (v_j1, '102', FALSE) RETURNING duplicate_group_id INTO v_dg_ok;
    INSERT INTO wi_process.duplicate_group (job_id, employee_number, is_conflicting)
    VALUES (v_j1, '103', TRUE) RETURNING duplicate_group_id INTO v_dg_conf;

    -- Duplicate (job_id, employee_number) in duplicate_group
    v_unexpected := FALSE;
    BEGIN
        INSERT INTO wi_process.duplicate_group (job_id, employee_number, is_conflicting)
        VALUES (v_j1, '102', FALSE);
        v_unexpected := TRUE;
    EXCEPTION WHEN unique_violation THEN
        GET STACKED DIAGNOSTICS v_c = CONSTRAINT_NAME;
        IF v_c IS DISTINCT FROM 'uq_duplicate_group_job_emp' THEN RAISE EXCEPTION 'Expected uq_duplicate_group_job_emp, got %', v_c; END IF;
    END;
    IF v_unexpected THEN RAISE EXCEPTION 'M03 FAIL: duplicate (job_id, employee_number) in duplicate_group accepted'; END IF;

    -- Positive: 4 outcomes
    INSERT INTO wi_process.processing_outcome (job_id, batch_id, source_record_id, classification, employee_number, transformed_payload, canonical_business_hash)
    VALUES (v_j1, v_b1, v_s1, 'ACCEPTED', '101', '{}'::jsonb, v_h);
    INSERT INTO wi_process.processing_outcome (job_id, batch_id, source_record_id, duplicate_group_id, classification, employee_number, warning_flags, transformed_payload, canonical_business_hash)
    VALUES (v_j1, v_b1, v_s2, v_dg_ok, 'ACCEPTED_WITH_WARNING', '102', '{"dup":true}'::jsonb, '{}'::jsonb, v_h);
    INSERT INTO wi_process.processing_outcome (job_id, batch_id, source_record_id, duplicate_group_id, classification, employee_number, transformed_payload, canonical_business_hash)
    VALUES (v_j1, v_b1, v_s3, v_dg_ok, 'DUPLICATE_IDENTICAL', '102', '{}'::jsonb, v_h);
    INSERT INTO wi_process.processing_outcome (job_id, batch_id, source_record_id, duplicate_group_id, classification, employee_number, quarantine_reason)
    VALUES (v_j1, v_b1, v_s4, v_dg_conf, 'QUARANTINED', '103', 'CONFLICTING_GROUP');

    -- Positive fixture assertions
    SELECT count(*) INTO v_cnt FROM wi_process.processing_outcome WHERE job_id = v_j1;
    IF v_cnt <> 4 THEN RAISE EXCEPTION 'M03 FAIL: Expected 4 outcomes, found %', v_cnt; END IF;
    IF (SELECT count(*) FROM wi_process.processing_outcome WHERE job_id = v_j1 AND classification = 'ACCEPTED') <> 1
       OR (SELECT count(*) FROM wi_process.processing_outcome WHERE job_id = v_j1 AND classification = 'ACCEPTED_WITH_WARNING') <> 1
       OR (SELECT count(*) FROM wi_process.processing_outcome WHERE job_id = v_j1 AND classification = 'DUPLICATE_IDENTICAL') <> 1
       OR (SELECT count(*) FROM wi_process.processing_outcome WHERE job_id = v_j1 AND classification = 'QUARANTINED') <> 1 THEN
        RAISE EXCEPTION 'M03 FAIL: Positive classification counts do not match 1 each';
    END IF;

    -- Flush positive deferred-trigger fixtures before negative tests
    SET CONSTRAINTS ALL IMMEDIATE;
    SET CONSTRAINTS ALL DEFERRED;

    -- Negative outcome tests (each with fresh source_record)
    INSERT INTO wi_ingest.source_record (batch_id, source_row_number, employee_number, raw_payload, row_hash_sha256)
    VALUES (v_b1, 5, '105', '{}'::jsonb, v_h) RETURNING source_record_id INTO v_sn;

    -- Invalid classification
    v_unexpected := FALSE;
    BEGIN
        INSERT INTO wi_process.processing_outcome (job_id, batch_id, source_record_id, classification, employee_number, transformed_payload, canonical_business_hash)
        VALUES (v_j1, v_b1, v_sn, 'BAD_CLASS', '105', '{}'::jsonb, v_h);
        v_unexpected := TRUE;
    EXCEPTION WHEN check_violation THEN
        GET STACKED DIAGNOSTICS v_c = CONSTRAINT_NAME;
        IF v_c IS DISTINCT FROM 'chk_outcome_classification' THEN RAISE EXCEPTION 'Expected chk_outcome_classification, got %', v_c; END IF;
    END;
    IF v_unexpected THEN RAISE EXCEPTION 'M03 FAIL: invalid classification accepted'; END IF;

    -- QUARANTINED without quarantine_reason
    v_unexpected := FALSE;
    BEGIN
        INSERT INTO wi_process.processing_outcome (job_id, batch_id, source_record_id, classification, employee_number)
        VALUES (v_j1, v_b1, v_sn, 'QUARANTINED', '105');
        v_unexpected := TRUE;
    EXCEPTION WHEN check_violation THEN
        GET STACKED DIAGNOSTICS v_c = CONSTRAINT_NAME;
        IF v_c IS DISTINCT FROM 'chk_outcome_quarantined_fields' THEN RAISE EXCEPTION 'Expected chk_outcome_quarantined_fields, got %', v_c; END IF;
    END;
    IF v_unexpected THEN RAISE EXCEPTION 'M03 FAIL: QUARANTINED without reason accepted'; END IF;

    -- QUARANTINED with transformed_payload populated
    v_unexpected := FALSE;
    BEGIN
        INSERT INTO wi_process.processing_outcome (job_id, batch_id, source_record_id, classification, employee_number, quarantine_reason, transformed_payload)
        VALUES (v_j1, v_b1, v_sn, 'QUARANTINED', '105', 'BAD', '{}'::jsonb);
        v_unexpected := TRUE;
    EXCEPTION WHEN check_violation THEN
        GET STACKED DIAGNOSTICS v_c = CONSTRAINT_NAME;
        IF v_c IS DISTINCT FROM 'chk_outcome_quarantined_fields' THEN RAISE EXCEPTION 'Expected chk_outcome_quarantined_fields, got %', v_c; END IF;
    END;
    IF v_unexpected THEN RAISE EXCEPTION 'M03 FAIL: QUARANTINED with payload accepted'; END IF;

    -- ACCEPTED_WITH_WARNING without warning_flags
    v_unexpected := FALSE;
    BEGIN
        INSERT INTO wi_process.processing_outcome (job_id, batch_id, source_record_id, classification, employee_number, transformed_payload, canonical_business_hash)
        VALUES (v_j1, v_b1, v_sn, 'ACCEPTED_WITH_WARNING', '105', '{}'::jsonb, v_h);
        v_unexpected := TRUE;
    EXCEPTION WHEN check_violation THEN
        GET STACKED DIAGNOSTICS v_c = CONSTRAINT_NAME;
        IF v_c IS DISTINCT FROM 'chk_outcome_warning_flags_required' THEN RAISE EXCEPTION 'Expected chk_outcome_warning_flags_required, got %', v_c; END IF;
    END;
    IF v_unexpected THEN RAISE EXCEPTION 'M03 FAIL: ACCEPTED_WITH_WARNING without warning_flags accepted'; END IF;

    -- DUPLICATE_IDENTICAL without duplicate_group_id
    v_unexpected := FALSE;
    BEGIN
        INSERT INTO wi_process.processing_outcome (job_id, batch_id, source_record_id, classification, employee_number, transformed_payload, canonical_business_hash)
        VALUES (v_j1, v_b1, v_sn, 'DUPLICATE_IDENTICAL', '105', '{}'::jsonb, v_h);
        v_unexpected := TRUE;
    EXCEPTION WHEN check_violation THEN
        GET STACKED DIAGNOSTICS v_c = CONSTRAINT_NAME;
        IF v_c IS DISTINCT FROM 'chk_outcome_duplicate_group_required' THEN RAISE EXCEPTION 'Expected chk_outcome_duplicate_group_required, got %', v_c; END IF;
    END;
    IF v_unexpected THEN RAISE EXCEPTION 'M03 FAIL: DUPLICATE_IDENTICAL without duplicate_group_id accepted'; END IF;

    -- ACCEPTED with NULL employee_number
    v_unexpected := FALSE;
    BEGIN
        INSERT INTO wi_process.processing_outcome (job_id, batch_id, source_record_id, classification, employee_number, transformed_payload, canonical_business_hash)
        VALUES (v_j1, v_b1, v_sn, 'ACCEPTED', NULL, '{}'::jsonb, v_h);
        v_unexpected := TRUE;
    EXCEPTION WHEN check_violation THEN
        GET STACKED DIAGNOSTICS v_c = CONSTRAINT_NAME;
        IF v_c IS DISTINCT FROM 'chk_outcome_accepted_emp_not_null' THEN RAISE EXCEPTION 'Expected chk_outcome_accepted_emp_not_null, got %', v_c; END IF;
    END;
    IF v_unexpected THEN RAISE EXCEPTION 'M03 FAIL: ACCEPTED with NULL employee_number accepted'; END IF;

    -- Duplicate accepted employee_number in same job
    v_unexpected := FALSE;
    BEGIN
        INSERT INTO wi_process.processing_outcome (job_id, batch_id, source_record_id, classification, employee_number, transformed_payload, canonical_business_hash)
        VALUES (v_j1, v_b1, v_sn, 'ACCEPTED', '101', '{}'::jsonb, v_h);
        v_unexpected := TRUE;
    EXCEPTION WHEN unique_violation THEN
        GET STACKED DIAGNOSTICS v_c = CONSTRAINT_NAME;
        IF v_c IS DISTINCT FROM 'uq_outcome_accepted_emp_per_job' THEN RAISE EXCEPTION 'Expected uq_outcome_accepted_emp_per_job, got %', v_c; END IF;
    END;
    IF v_unexpected THEN RAISE EXCEPTION 'M03 FAIL: duplicate accepted employee_number accepted'; END IF;

    -- ACCEPTED with duplicate_group_id
    v_unexpected := FALSE;
    BEGIN
        INSERT INTO wi_process.processing_outcome (job_id, batch_id, source_record_id, duplicate_group_id, classification, employee_number, transformed_payload, canonical_business_hash)
        VALUES (v_j1, v_b1, v_sn, v_dg_ok, 'ACCEPTED', '102', '{}'::jsonb, v_h);
        v_unexpected := TRUE;
    EXCEPTION WHEN check_violation THEN
        GET STACKED DIAGNOSTICS v_c = CONSTRAINT_NAME;
        IF v_c IS DISTINCT FROM 'chk_outcome_accepted_no_dup_group' THEN RAISE EXCEPTION 'Expected chk_outcome_accepted_no_dup_group, got %', v_c; END IF;
    END;
    IF v_unexpected THEN RAISE EXCEPTION 'M03 FAIL: ACCEPTED with duplicate_group_id accepted'; END IF;

    -- NULL employee_number with duplicate_group_id (AUD-01)
    v_unexpected := FALSE;
    BEGIN
        INSERT INTO wi_process.processing_outcome (job_id, batch_id, source_record_id, duplicate_group_id, classification, employee_number, quarantine_reason)
        VALUES (v_j1, v_b1, v_sn, v_dg_conf, 'QUARANTINED', NULL, 'TEST');
        v_unexpected := TRUE;
    EXCEPTION WHEN check_violation THEN
        GET STACKED DIAGNOSTICS v_c = CONSTRAINT_NAME;
        IF v_c IS DISTINCT FROM 'chk_outcome_dup_group_requires_emp' THEN RAISE EXCEPTION 'Expected chk_outcome_dup_group_requires_emp, got %', v_c; END IF;
    END;
    IF v_unexpected THEN RAISE EXCEPTION 'M03 FAIL: NULL employee_number with duplicate_group_id accepted'; END IF;

    -- Outcome referencing duplicate_group with mismatched employee_number
    v_unexpected := FALSE;
    BEGIN
        INSERT INTO wi_process.processing_outcome (job_id, batch_id, source_record_id, duplicate_group_id, classification, employee_number, quarantine_reason)
        VALUES (v_j1, v_b1, v_sn, v_dg_conf, 'QUARANTINED', '999', 'MISMATCH');
        v_unexpected := TRUE;
    EXCEPTION WHEN foreign_key_violation THEN
        GET STACKED DIAGNOSTICS v_c = CONSTRAINT_NAME;
        IF v_c IS DISTINCT FROM 'fk_outcome_duplicate_group' THEN RAISE EXCEPTION 'Expected fk_outcome_duplicate_group, got %', v_c; END IF;
    END;
    IF v_unexpected THEN RAISE EXCEPTION 'M03 FAIL: mismatched employee_number in duplicate_group accepted'; END IF;

    -- Cross-batch source_record rejected
    v_unexpected := FALSE;
    BEGIN
        INSERT INTO wi_process.processing_outcome (job_id, batch_id, source_record_id, classification, employee_number, transformed_payload, canonical_business_hash)
        VALUES (v_j1, v_b1, v_s_b2, 'ACCEPTED', '201', '{}'::jsonb, v_h);
        v_unexpected := TRUE;
    EXCEPTION WHEN foreign_key_violation THEN
        GET STACKED DIAGNOSTICS v_c = CONSTRAINT_NAME;
        IF v_c IS DISTINCT FROM 'fk_outcome_source_batch' THEN RAISE EXCEPTION 'Expected fk_outcome_source_batch, got %', v_c; END IF;
    END;
    IF v_unexpected THEN RAISE EXCEPTION 'M03 FAIL: cross-batch source_record accepted'; END IF;

    -- Outcome with batch_id not matching its processing_job
    v_unexpected := FALSE;
    BEGIN
        INSERT INTO wi_process.processing_outcome (job_id, batch_id, source_record_id, classification, employee_number, transformed_payload, canonical_business_hash)
        VALUES (v_j1, v_b2, v_s_b2, 'ACCEPTED', '201', '{}'::jsonb, v_h);
        v_unexpected := TRUE;
    EXCEPTION WHEN foreign_key_violation THEN
        GET STACKED DIAGNOSTICS v_c = CONSTRAINT_NAME;
        IF v_c IS DISTINCT FROM 'fk_outcome_job_batch' THEN RAISE EXCEPTION 'Expected fk_outcome_job_batch, got %', v_c; END IF;
    END;
    IF v_unexpected THEN RAISE EXCEPTION 'M03 FAIL: mismatched job batch_id accepted'; END IF;

    -- AUD-02 Test A: Changing existing non-conflicting group to conflicting when non-quarantined outcomes exist
    v_unexpected := FALSE;
    BEGIN
        UPDATE wi_process.duplicate_group SET is_conflicting = TRUE WHERE duplicate_group_id = v_dg_ok;
        SET CONSTRAINTS ALL IMMEDIATE;
        v_unexpected := TRUE;
    EXCEPTION WHEN raise_exception THEN
        IF SQLERRM NOT LIKE '%Conflicting duplicate_group%' THEN RAISE; END IF;
    END;
    IF v_unexpected THEN RAISE EXCEPTION 'M03 FAIL (AUD-02 Test A): conflicting group update with non-quarantined outcomes succeeded'; END IF;

    -- AUD-02 Test B: Inserting non-quarantined outcome into already-conflicting group (distinct source_record v_s5)
    INSERT INTO wi_ingest.source_record (batch_id, source_row_number, employee_number, raw_payload, row_hash_sha256)
    VALUES (v_b1, 6, '103', '{}'::jsonb, v_h) RETURNING source_record_id INTO v_s5;

    v_unexpected := FALSE;
    BEGIN
        INSERT INTO wi_process.processing_outcome (job_id, batch_id, source_record_id, duplicate_group_id, classification, employee_number, warning_flags, transformed_payload, canonical_business_hash)
        VALUES (v_j1, v_b1, v_s5, v_dg_conf, 'ACCEPTED_WITH_WARNING', '103', '{"dup":true}'::jsonb, '{}'::jsonb, v_h);
        SET CONSTRAINTS ALL IMMEDIATE;
        v_unexpected := TRUE;
    EXCEPTION WHEN raise_exception THEN
        IF SQLERRM NOT LIKE '%Conflicting duplicate_group%' THEN RAISE; END IF;
    END;
    IF v_unexpected THEN RAISE EXCEPTION 'M03 FAIL (AUD-02 Test B): non-quarantined outcome in conflicting group succeeded'; END IF;

    -- Terminal job_status reopen rejected
    UPDATE wi_process.processing_job SET job_status = 'SUCCESS', completed_at = now() WHERE job_id = v_j1;
    v_unexpected := FALSE;
    BEGIN
        UPDATE wi_process.processing_job SET job_status = 'RUNNING', completed_at = NULL WHERE job_id = v_j1;
        v_unexpected := TRUE;
    EXCEPTION WHEN raise_exception THEN
        IF SQLERRM NOT LIKE '%Terminal job_status%' THEN RAISE; END IF;
    END;
    IF v_unexpected THEN RAISE EXCEPTION 'M03 FAIL: terminal job_status reopened'; END IF;

    RAISE NOTICE 'M03 PASS';
END $$;

-- =============================================================================
-- 4. M04: Audit and Lock Foundation Tests
-- =============================================================================
DO $$
DECLARE
    v_lock_count INTEGER;
    v_audit_id BIGINT;
    v_unexpected BOOLEAN;
    v_c TEXT;
BEGIN
    SELECT count(*) INTO v_lock_count FROM wi_audit.processing_lock WHERE lock_id = 1;
    IF v_lock_count <> 1 THEN
        RAISE EXCEPTION 'M04 FAIL: Expected singleton processing_lock row, found %', v_lock_count;
    END IF;

    v_unexpected := FALSE;
    BEGIN
        INSERT INTO wi_audit.processing_lock (lock_id, is_locked) VALUES (2, FALSE);
        v_unexpected := TRUE;
    EXCEPTION WHEN check_violation THEN
        GET STACKED DIAGNOSTICS v_c = CONSTRAINT_NAME;
        IF v_c IS DISTINCT FROM 'chk_processing_lock_singleton' THEN RAISE EXCEPTION 'Expected chk_processing_lock_singleton, got %', v_c; END IF;
    END;
    IF v_unexpected THEN RAISE EXCEPTION 'M04 FAIL: lock_id=2 accepted'; END IF;

    v_unexpected := FALSE;
    BEGIN
        UPDATE wi_audit.processing_lock SET is_locked = TRUE, locked_by = NULL WHERE lock_id = 1;
        v_unexpected := TRUE;
    EXCEPTION WHEN check_violation THEN
        GET STACKED DIAGNOSTICS v_c = CONSTRAINT_NAME;
        IF v_c IS DISTINCT FROM 'chk_processing_lock_state' THEN RAISE EXCEPTION 'Expected chk_processing_lock_state, got %', v_c; END IF;
    END;
    IF v_unexpected THEN RAISE EXCEPTION 'M04 FAIL: is_locked=TRUE with locked_by=NULL accepted'; END IF;

    INSERT INTO wi_audit.audit_log (event_type, actor, target_entity, target_id)
    VALUES ('TEST_EVENT', 'test_runner', 'processing_lock', 1)
    RETURNING audit_id INTO v_audit_id;

    v_unexpected := FALSE;
    BEGIN
        UPDATE wi_audit.audit_log SET actor = 'tamper' WHERE audit_id = v_audit_id;
        v_unexpected := TRUE;
    EXCEPTION WHEN raise_exception THEN
        IF SQLERRM NOT LIKE '%append-only%' THEN RAISE; END IF;
    END;
    IF v_unexpected THEN RAISE EXCEPTION 'M04 FAIL: audit_log UPDATE succeeded'; END IF;

    v_unexpected := FALSE;
    BEGIN
        DELETE FROM wi_audit.audit_log WHERE audit_id = v_audit_id;
        v_unexpected := TRUE;
    EXCEPTION WHEN raise_exception THEN
        IF SQLERRM NOT LIKE '%append-only%' THEN RAISE; END IF;
    END;
    IF v_unexpected THEN RAISE EXCEPTION 'M04 FAIL: audit_log DELETE succeeded'; END IF;

    RAISE NOTICE 'M04 PASS';
END $$;

DO $$
BEGIN
    RAISE NOTICE 'ALL IMPLEMENTED VALIDATION SECTIONS PASSED (M01-M04)';
END $$;

ROLLBACK;
