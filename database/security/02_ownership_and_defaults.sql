-- =============================================================================
-- OD-12 Step 2: 02_ownership_and_defaults.sql
-- Purpose:  Transfer M01-M04 objects to wi_db_owner, harden PUBLIC, and
--           configure global + schema-specific ALTER DEFAULT PRIVILEGES.
-- Status:   REVIEW DRAFT — NOT EXECUTED
-- =============================================================================

\set ON_ERROR_STOP on

BEGIN;

-- 1. Transfer M01-M04 schemas, tables (and owned IDENTITY sequences), and functions
ALTER SCHEMA wi_ingest  OWNER TO wi_db_owner;
ALTER SCHEMA wi_process OWNER TO wi_db_owner;
ALTER SCHEMA wi_pub     OWNER TO wi_db_owner;
ALTER SCHEMA wi_audit   OWNER TO wi_db_owner;
ALTER SCHEMA wi_report  OWNER TO wi_db_owner;

ALTER TABLE wi_ingest.ingestion_batch     OWNER TO wi_db_owner;
ALTER TABLE wi_ingest.source_record       OWNER TO wi_db_owner;
ALTER TABLE wi_process.processing_job     OWNER TO wi_db_owner;
ALTER TABLE wi_process.duplicate_group    OWNER TO wi_db_owner;
ALTER TABLE wi_process.processing_outcome OWNER TO wi_db_owner;
ALTER TABLE wi_audit.processing_lock      OWNER TO wi_db_owner;
ALTER TABLE wi_audit.audit_log            OWNER TO wi_db_owner;

ALTER FUNCTION wi_ingest.fn_source_record_immutable() OWNER TO wi_db_owner;
ALTER FUNCTION wi_process.fn_prevent_terminal_job_reopen() OWNER TO wi_db_owner;
ALTER FUNCTION wi_process.fn_check_conflicting_group_quarantined() OWNER TO wi_db_owner;
ALTER FUNCTION wi_audit.fn_audit_log_immutable() OWNER TO wi_db_owner;

-- 2. PUBLIC hardening
--    Note on database-level CONNECT / TEMPORARY: Preflight shows PUBLIC holds
--    CONNECT and TEMP on the database. Step 2 intentionally defers revoking
--    database-level PUBLIC CONNECT/TEMP to Step 3 (03_grants_and_admin_functions.sql),
--    where it is paired atomically with explicit CONNECT/TEMP grants to the
--    5 approved LOGIN roles.
REVOKE CREATE ON SCHEMA public FROM PUBLIC;
REVOKE EXECUTE ON ALL FUNCTIONS IN SCHEMA wi_ingest, wi_process, wi_pub, wi_audit, wi_report FROM PUBLIC;

-- 3. Global and schema-specific default privileges for wi_db_owner
ALTER DEFAULT PRIVILEGES FOR ROLE wi_db_owner
    REVOKE EXECUTE ON FUNCTIONS FROM PUBLIC;

ALTER DEFAULT PRIVILEGES FOR ROLE wi_db_owner IN SCHEMA wi_ingest, wi_process, wi_pub, wi_audit, wi_report
    REVOKE ALL ON TABLES FROM PUBLIC, wi_report_reader;
ALTER DEFAULT PRIVILEGES FOR ROLE wi_db_owner IN SCHEMA wi_ingest, wi_process, wi_pub, wi_audit, wi_report
    REVOKE ALL ON SEQUENCES FROM PUBLIC, wi_report_reader;
ALTER DEFAULT PRIVILEGES FOR ROLE wi_db_owner IN SCHEMA wi_ingest, wi_process, wi_pub, wi_audit, wi_report
    REVOKE ALL ON FUNCTIONS FROM PUBLIC, wi_report_reader;

-- 4. Post-transfer ownership assertions
DO $$
BEGIN
    IF EXISTS (
        SELECT 1 FROM pg_catalog.pg_namespace
        WHERE nspname IN ('wi_ingest', 'wi_process', 'wi_pub', 'wi_audit', 'wi_report')
          AND pg_catalog.pg_get_userbyid(nspowner) <> 'wi_db_owner'
    ) THEN
        RAISE EXCEPTION 'Step 2 FAIL: Not all 5 schemas are owned by wi_db_owner';
    END IF;

    -- Verify all 7 expected M01-M04 tables are owned by wi_db_owner
    IF (
        SELECT count(*) FROM pg_catalog.pg_class c
        JOIN pg_catalog.pg_namespace n ON n.oid = c.relnamespace
        WHERE (n.nspname, c.relname) IN (
            ('wi_ingest',  'ingestion_batch'),
            ('wi_ingest',  'source_record'),
            ('wi_process', 'processing_job'),
            ('wi_process', 'duplicate_group'),
            ('wi_process', 'processing_outcome'),
            ('wi_audit',   'processing_lock'),
            ('wi_audit',   'audit_log')
        )
          AND c.relkind = 'r'
          AND pg_catalog.pg_get_userbyid(c.relowner) = 'wi_db_owner'
    ) <> 7 THEN
        RAISE EXCEPTION 'Step 2 FAIL: Not all 7 expected M01-M04 tables are owned by wi_db_owner';
    END IF;

    -- Verify all 6 expected IDENTITY sequences exist, have relkind='S', deptype='i' on expected table, and owner='wi_db_owner'
    IF EXISTS (
        WITH expected_seqs(seq_schema, seq_name, tbl_schema, tbl_name) AS (
            VALUES
                ('wi_audit',   'audit_log_audit_id_seq',                 'wi_audit',   'audit_log'),
                ('wi_ingest',  'ingestion_batch_batch_id_seq',           'wi_ingest',  'ingestion_batch'),
                ('wi_ingest',  'source_record_source_record_id_seq',     'wi_ingest',  'source_record'),
                ('wi_process', 'duplicate_group_duplicate_group_id_seq', 'wi_process', 'duplicate_group'),
                ('wi_process', 'processing_job_job_id_seq',              'wi_process', 'processing_job'),
                ('wi_process', 'processing_outcome_outcome_id_seq',      'wi_process', 'processing_outcome')
        )
        SELECT 1
        FROM expected_seqs e
        LEFT JOIN pg_catalog.pg_namespace sn ON sn.nspname = e.seq_schema
        LEFT JOIN pg_catalog.pg_class seq ON seq.relnamespace = sn.oid AND seq.relname = e.seq_name AND seq.relkind = 'S'
        LEFT JOIN pg_catalog.pg_namespace tn ON tn.nspname = e.tbl_schema
        LEFT JOIN pg_catalog.pg_class tbl ON tbl.relnamespace = tn.oid AND tbl.relname = e.tbl_name
        LEFT JOIN pg_catalog.pg_depend dep
               ON dep.objid = seq.oid
              AND dep.classid = 'pg_catalog.pg_class'::regclass
              AND dep.refobjid = tbl.oid
              AND dep.refclassid = 'pg_catalog.pg_class'::regclass
              AND dep.deptype = 'i'
        WHERE seq.oid IS NULL
           OR dep.objid IS NULL
           OR pg_catalog.pg_get_userbyid(seq.relowner) <> 'wi_db_owner'
    ) THEN
        RAISE EXCEPTION 'Step 2 FAIL: One or more of the 6 expected IDENTITY sequences is missing, unlinked, or not owned by wi_db_owner';
    END IF;

    -- Verify all 4 M01-M04 trigger functions are owned by wi_db_owner
    IF (
        SELECT count(*) FROM pg_catalog.pg_proc p
        JOIN pg_catalog.pg_namespace n ON n.oid = p.pronamespace
        WHERE (n.nspname, p.proname) IN (
            ('wi_ingest',  'fn_source_record_immutable'),
            ('wi_process', 'fn_prevent_terminal_job_reopen'),
            ('wi_process', 'fn_check_conflicting_group_quarantined'),
            ('wi_audit',   'fn_audit_log_immutable')
        )
          AND pg_catalog.pg_get_userbyid(p.proowner) = 'wi_db_owner'
    ) <> 4 THEN
        RAISE EXCEPTION 'Step 2 FAIL: Not all 4 M01-M04 trigger functions are owned by wi_db_owner';
    END IF;

    -- Verify PUBLIC no longer has EXECUTE on any function in the 5 app schemas
    IF EXISTS (
        SELECT 1 FROM pg_catalog.pg_proc p
        JOIN pg_catalog.pg_namespace n ON n.oid = p.pronamespace
        CROSS JOIN LATERAL pg_catalog.aclexplode(COALESCE(p.proacl, pg_catalog.acldefault('f', p.proowner))) a
        WHERE n.nspname IN ('wi_ingest', 'wi_process', 'wi_pub', 'wi_audit', 'wi_report')
          AND a.grantee = 0
          AND a.privilege_type = 'EXECUTE'
    ) THEN
        RAISE EXCEPTION 'Step 2 FAIL: PUBLIC still has EXECUTE on an application function';
    END IF;

    -- Verify effective default ACLs for wi_db_owner (global & schema-specific):
    -- neither PUBLIC (0) nor wi_report_reader may receive default privileges on tables, sequences, or functions.
    IF EXISTS (
        SELECT 1
        FROM pg_catalog.pg_default_acl d
        JOIN pg_catalog.pg_roles r ON r.oid = d.defaclrole
        LEFT JOIN pg_catalog.pg_namespace n ON n.oid = d.defaclnamespace
        CROSS JOIN LATERAL pg_catalog.aclexplode(
            COALESCE(d.defaclacl, pg_catalog.acldefault(d.defaclobjtype, r.oid))
        ) a
        WHERE r.rolname = 'wi_db_owner'
          AND (d.defaclnamespace = 0 OR n.nspname IN ('wi_ingest', 'wi_process', 'wi_pub', 'wi_audit', 'wi_report'))
          AND (a.grantee = 0 OR pg_catalog.pg_get_userbyid(a.grantee) = 'wi_report_reader')
    ) THEN
        RAISE EXCEPTION 'Step 2 FAIL: Unintended default ACL privilege found for PUBLIC or wi_report_reader under wi_db_owner';
    END IF;
END $$;

COMMIT;
