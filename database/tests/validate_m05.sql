-- =============================================================================
-- M05 Validation: validate_m05.sql
-- Purpose: Structural, ownership, trigger, index and privilege validation.
-- Read-only. Run only after M05 has been approved and executed in scratch.
-- Does not create test data or modify database objects.
-- =============================================================================

\set ON_ERROR_STOP on

DO $$
DECLARE
    v_count INTEGER;
    v_valid BOOLEAN;
    v_name TEXT;
    v_table TEXT;
BEGIN
    -- 1. Required tables and exact ownership
    SELECT COUNT(*) INTO v_count
    FROM information_schema.tables
    WHERE table_schema = 'wi_pub'
      AND table_name IN (
        'published_snapshot', 'publication_manifest',
        'active_snapshot_pointer', 'refresh_control'
      )
      AND table_type = 'BASE TABLE';

    IF v_count <> 4 THEN
        RAISE EXCEPTION 'M05 FAIL: expected 4 tables; found %', v_count;
    END IF;

    SELECT COUNT(*) INTO v_count
    FROM pg_class c
    JOIN pg_namespace n ON n.oid = c.relnamespace
    WHERE n.nspname = 'wi_pub'
      AND c.relname IN (
        'published_snapshot', 'publication_manifest',
        'active_snapshot_pointer', 'refresh_control'
      )
      AND c.relkind = 'r'
      AND pg_get_userbyid(c.relowner) = 'wi_db_owner';

    IF v_count <> 4 THEN
        RAISE EXCEPTION 'M05 FAIL: not all four tables are owned by wi_db_owner';
    END IF;

    -- 2. Required constraints
    SELECT COUNT(*) INTO v_count
    FROM pg_constraint c
    JOIN pg_class t ON t.oid = c.conrelid
    JOIN pg_namespace n ON n.oid = t.relnamespace
    WHERE n.nspname = 'wi_pub'
      AND c.conname IN (
        'uq_published_snapshot_job',
        'fk_published_snapshot_job_batch',
        'chk_snapshot_partial_approval',
        'chk_snapshot_publication_timestamp',
        'fk_manifest_snapshot',
        'chk_manifest_validation',
        'chk_manifest_privacy',
        'chk_manifest_hash',
        'chk_manifest_version_refs',
        'chk_active_pointer_singleton',
        'fk_active_pointer_snapshot',
        'chk_active_pointer_actor',
        'fk_refresh_snapshot',
        'chk_refresh_status',
        'chk_refresh_lifecycle',
        'chk_refresh_model_id'
      );

    IF v_count <> 16 THEN
        RAISE EXCEPTION 'M05 FAIL: expected 16 named constraints; found %', v_count;
    END IF;

    -- 3. Single-flight unique partial index and predicate
    SELECT i.indisunique
       AND i.indisvalid
       AND i.indisready
       AND i.indrelid = 'wi_pub.refresh_control'::regclass
       AND x.relkind = 'i'
       AND pg_get_expr(i.indpred, i.indrelid) ILIKE '%refresh_status%'
       AND pg_get_expr(i.indpred, i.indrelid) ILIKE '%IN_PROGRESS%'
    INTO v_valid
    FROM pg_index i
    JOIN pg_class x ON x.oid = i.indexrelid
    JOIN pg_namespace n ON n.oid = x.relnamespace
    WHERE n.nspname = 'wi_pub'
      AND x.relname = 'uq_refresh_one_in_progress_per_model';

    IF v_valid IS DISTINCT FROM TRUE THEN
        RAISE EXCEPTION 'M05 FAIL: single-flight index missing or invalid';
    END IF;

    -- 4. Protection triggers: correct table and enabled state
    FOR v_name, v_table IN
        SELECT * FROM (VALUES
          ('trg_guard_published_snapshot', 'published_snapshot'),
          ('trg_guard_publication_manifest', 'publication_manifest'),
          ('trg_guard_active_snapshot_pointer', 'active_snapshot_pointer'),
          ('trg_guard_refresh_control', 'refresh_control')
        ) AS expected(trigger_name, table_name)
    LOOP
        SELECT COUNT(*) = 1 INTO v_valid
        FROM pg_trigger t
        JOIN pg_class r ON r.oid = t.tgrelid
        JOIN pg_namespace n ON n.oid = r.relnamespace
        WHERE n.nspname = 'wi_pub'
          AND r.relname = v_table
          AND t.tgname = v_name
          AND NOT t.tgisinternal
          AND t.tgenabled IN ('O', 'A');

        IF v_valid IS DISTINCT FROM TRUE THEN
            RAISE EXCEPTION
              'M05 FAIL: trigger % missing, disabled or attached incorrectly',
              v_name;
        END IF;
    END LOOP;

    -- 5. Required functions and ownership
    SELECT COUNT(*) INTO v_count
    FROM pg_proc p
    JOIN pg_namespace n ON n.oid = p.pronamespace
    WHERE n.nspname = 'wi_pub'
      AND p.proname IN (
        'fn_assert_publication_lock',
        'fn_guard_published_snapshot',
        'fn_guard_publication_manifest',
        'fn_guard_active_snapshot_pointer',
        'fn_guard_refresh_control'
      )
      AND pg_get_userbyid(p.proowner) = 'wi_db_owner';

    IF v_count <> 5 THEN
        RAISE EXCEPTION 'M05 FAIL: expected 5 correctly owned functions; found %', v_count;
    END IF;

    -- 6. Schema access boundaries
    IF NOT has_schema_privilege('wi_pub_svc', 'wi_pub', 'USAGE') THEN
        RAISE EXCEPTION 'M05 FAIL: wi_pub_svc lacks schema USAGE';
    END IF;

    IF has_schema_privilege('wi_report_reader', 'wi_pub', 'USAGE') THEN
        RAISE EXCEPTION 'M05 FAIL: report reader must not access wi_pub schema';
    END IF;

    -- 7. Required table SELECT and INSERT privileges
    FOREACH v_name IN ARRAY ARRAY[
      'published_snapshot',
      'publication_manifest',
      'active_snapshot_pointer',
      'refresh_control'
    ]
    LOOP
        IF NOT has_table_privilege(
          'wi_pub_svc', 'wi_pub.' || v_name, 'SELECT'
        ) OR NOT has_table_privilege(
          'wi_pub_svc', 'wi_pub.' || v_name, 'INSERT'
        ) THEN
            RAISE EXCEPTION
              'M05 FAIL: required SELECT/INSERT privileges missing on %',
              v_name;
        END IF;

        IF has_table_privilege(
          'wi_pub_svc', 'wi_pub.' || v_name, 'DELETE'
        ) OR EXISTS (
          SELECT 1
          FROM information_schema.table_privileges p
          WHERE p.grantee = 'wi_pub_svc'
            AND p.table_schema = 'wi_pub'
            AND p.table_name = v_name
            AND p.privilege_type IN ('UPDATE', 'DELETE')
        ) THEN
            RAISE EXCEPTION
              'M05 FAIL: unexpected table-level UPDATE or DELETE on %',
              v_name;
        END IF;

        IF EXISTS (
          SELECT 1
          FROM information_schema.table_privileges p
          WHERE p.grantee = 'wi_report_reader'
            AND p.table_schema = 'wi_pub'
            AND p.table_name = v_name
        ) THEN
            RAISE EXCEPTION
              'M05 FAIL: report reader has unexpected table privileges on %',
              v_name;
        END IF;
    END LOOP;

    -- 8. Allowed column-level UPDATE privileges
    IF NOT has_column_privilege(
      'wi_pub_svc', 'wi_pub.published_snapshot',
      'is_eligible_for_reporting', 'UPDATE'
    ) THEN
        RAISE EXCEPTION 'M05 FAIL: snapshot eligibility UPDATE missing';
    END IF;

    IF NOT has_column_privilege(
      'wi_pub_svc', 'wi_pub.active_snapshot_pointer',
      'active_snapshot_id', 'UPDATE'
    ) OR NOT has_column_privilege(
      'wi_pub_svc', 'wi_pub.active_snapshot_pointer',
      'updated_at', 'UPDATE'
    ) OR NOT has_column_privilege(
      'wi_pub_svc', 'wi_pub.active_snapshot_pointer',
      'updated_by', 'UPDATE'
    ) THEN
        RAISE EXCEPTION 'M05 FAIL: active pointer column UPDATE grants missing';
    END IF;

    IF NOT has_column_privilege(
      'wi_pub_svc', 'wi_pub.refresh_control',
      'refresh_status', 'UPDATE'
    ) OR NOT has_column_privilege(
      'wi_pub_svc', 'wi_pub.refresh_control',
      'completed_at', 'UPDATE'
    ) OR NOT has_column_privilege(
      'wi_pub_svc', 'wi_pub.refresh_control',
      'abandoned_reason', 'UPDATE'
    ) OR NOT has_column_privilege(
      'wi_pub_svc', 'wi_pub.refresh_control',
      'pbi_refresh_request_id', 'UPDATE'
    ) THEN
        RAISE EXCEPTION 'M05 FAIL: refresh column UPDATE grants missing';
    END IF;

    -- 9. Identity sequence privileges
    IF NOT has_sequence_privilege(
      'wi_pub_svc',
      'wi_pub.published_snapshot_snapshot_id_seq', 'USAGE'
    ) OR NOT has_sequence_privilege(
      'wi_pub_svc',
      'wi_pub.refresh_control_refresh_id_seq', 'USAGE'
    ) THEN
        RAISE EXCEPTION 'M05 FAIL: identity sequence USAGE missing';
    END IF;

    -- 10. Publication lock helper permission
    IF NOT has_function_privilege(
      'wi_pub_svc',
      'wi_pub.fn_assert_publication_lock()', 'EXECUTE'
    ) THEN
        RAISE EXCEPTION 'M05 FAIL: lock helper EXECUTE missing';
    END IF;

    RAISE NOTICE 'M05 STRUCTURAL VALIDATION PASS';
    RAISE NOTICE 'Tables, ownership, constraints, index and triggers verified.';
    RAISE NOTICE 'Service privileges, column updates and sequences verified.';
    RAISE NOTICE 'This validation does not prove concurrency or rollback behavior.';
END;
$$;

-- End of read-only structural validation.
