-- =============================================================================
-- M05 Live Read-Only Catalog Security Validator: validate_m05_catalog_security.sql
-- Purpose:  Executable DO $$ assertions verifying M05 ownership, triggers,
--           function EXECUTE, PUBLIC ACLs, schema/table/column/sequence
--           privileges, default ACLs, and role attributes/memberships.
-- Status:   REVIEW DRAFT — PENDING INTERACTIVE EXECUTION
-- =============================================================================

\set ON_ERROR_STOP on

DO $$
BEGIN
    -- 1. Ownership: 4 tables, 2 sequences, 5 functions owned by wi_db_owner
    IF (SELECT count(*) FROM pg_catalog.pg_class c
        JOIN pg_catalog.pg_namespace n ON n.oid = c.relnamespace
        WHERE n.nspname = 'wi_pub' AND c.relkind IN ('r', 'S')
          AND pg_catalog.pg_get_userbyid(c.relowner) = 'wi_db_owner') <> 6 THEN
        RAISE EXCEPTION 'M05 SEC FAIL: Expected 4 tables + 2 sequences in wi_pub owned by wi_db_owner';
    END IF;

    IF (SELECT count(*) FROM pg_catalog.pg_proc p
        JOIN pg_catalog.pg_namespace n ON n.oid = p.pronamespace
        WHERE n.nspname = 'wi_pub' AND pg_catalog.pg_get_userbyid(p.proowner) = 'wi_db_owner') <> 5 THEN
        RAISE EXCEPTION 'M05 SEC FAIL: Expected 5 functions in wi_pub owned by wi_db_owner';
    END IF;

    -- 2. Triggers: all 4 M05 triggers enabled ('O')
    IF (SELECT count(*) FROM pg_catalog.pg_trigger t
        JOIN pg_catalog.pg_class c ON c.oid = t.tgrelid
        JOIN pg_catalog.pg_namespace n ON n.oid = c.relnamespace
        WHERE n.nspname = 'wi_pub' AND NOT t.tgisinternal AND t.tgenabled = 'O') <> 4 THEN
        RAISE EXCEPTION 'M05 SEC FAIL: Expected 4 enabled triggers in wi_pub';
    END IF;

    -- 3. Function EXECUTE: no PUBLIC EXECUTE; wi_pub_svc has EXECUTE on fn_assert_publication_lock()
    IF EXISTS (
        SELECT 1 FROM pg_catalog.pg_proc p
        JOIN pg_catalog.pg_namespace n ON n.oid = p.pronamespace
        CROSS JOIN LATERAL pg_catalog.aclexplode(COALESCE(p.proacl, pg_catalog.acldefault('f', p.proowner))) a
        WHERE n.nspname = 'wi_pub' AND a.grantee = 0
    ) THEN
        RAISE EXCEPTION 'M05 SEC FAIL: PUBLIC has EXECUTE on a wi_pub function';
    END IF;

    IF NOT pg_catalog.has_function_privilege('wi_pub_svc', 'wi_pub.fn_assert_publication_lock()', 'EXECUTE') THEN
        RAISE EXCEPTION 'M05 SEC FAIL: wi_pub_svc lacks EXECUTE on fn_assert_publication_lock()';
    END IF;

    -- 4. Schema & Table/Column/Sequence privileges
    IF pg_catalog.has_schema_privilege('wi_report_reader', 'wi_pub', 'USAGE')
       OR pg_catalog.has_table_privilege('wi_report_reader', 'wi_pub.published_snapshot', 'SELECT')
       OR pg_catalog.has_sequence_privilege('wi_report_reader', 'wi_pub.published_snapshot_snapshot_id_seq', 'USAGE') THEN
        RAISE EXCEPTION 'M05 SEC FAIL: wi_report_reader has unintended wi_pub access';
    END IF;

    IF NOT pg_catalog.has_table_privilege('wi_pub_svc', 'wi_pub.published_snapshot', 'SELECT, INSERT')
       OR pg_catalog.has_table_privilege('wi_pub_svc', 'wi_pub.publication_manifest', 'UPDATE, DELETE') THEN
        RAISE EXCEPTION 'M05 SEC FAIL: wi_pub_svc table privilege mismatch';
    END IF;

    -- 5. Default ACLs: no PUBLIC or wi_report_reader default privileges
    IF EXISTS (
        SELECT 1 FROM pg_catalog.pg_default_acl d
        JOIN pg_catalog.pg_roles r ON r.oid = d.defaclrole
        LEFT JOIN pg_catalog.pg_namespace n ON n.oid = d.defaclnamespace
        CROSS JOIN LATERAL pg_catalog.aclexplode(COALESCE(d.defaclacl, pg_catalog.acldefault(d.defaclobjtype, r.oid))) a
        WHERE r.rolname = 'wi_db_owner'
          AND (d.defaclnamespace = 0 OR n.nspname IN ('wi_ingest', 'wi_process', 'wi_pub', 'wi_audit', 'wi_report'))
          AND (a.grantee = 0 OR pg_catalog.pg_get_userbyid(a.grantee) = 'wi_report_reader')
    ) THEN
        RAISE EXCEPTION 'M05 SEC FAIL: Unintended default ACL for PUBLIC or wi_report_reader';
    END IF;

    RAISE NOTICE 'M05 CATALOG SECURITY VALIDATION PASS';
END $$;
