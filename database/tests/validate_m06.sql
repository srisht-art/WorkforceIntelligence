-- =============================================================================
-- M06 Structural & Security Validation: validate_m06.sql
-- Purpose:  Verify M06 tables, views, ownership, triggers, and OD-12 grants.
-- Status:   REVIEW DRAFT — NOT EXECUTED
-- =============================================================================

\set ON_ERROR_STOP on

DO $$
BEGIN
    -- 1. Verify 4 aggregate tables & 4 views exist and are owned by wi_db_owner
    IF (SELECT count(*) FROM pg_catalog.pg_class c
        JOIN pg_catalog.pg_namespace n ON n.oid = c.relnamespace
        WHERE n.nspname = 'wi_report' AND c.relkind = 'r'
          AND pg_catalog.pg_get_userbyid(c.relowner) = 'wi_db_owner') <> 4 THEN
        RAISE EXCEPTION 'M06 FAIL: Expected 4 aggregate tables in wi_report owned by wi_db_owner';
    END IF;

    IF (SELECT count(*) FROM pg_catalog.pg_class c
        JOIN pg_catalog.pg_namespace n ON n.oid = c.relnamespace
        WHERE n.nspname = 'wi_report' AND c.relkind = 'v'
          AND pg_catalog.pg_get_userbyid(c.relowner) = 'wi_db_owner') <> 4 THEN
        RAISE EXCEPTION 'M06 FAIL: Expected 4 views in wi_report owned by wi_db_owner';
    END IF;

    -- 2. Verify 4 immutability triggers are enabled
    IF (SELECT count(*) FROM pg_catalog.pg_trigger t
        JOIN pg_catalog.pg_class c ON c.oid = t.tgrelid
        JOIN pg_catalog.pg_namespace n ON n.oid = c.relnamespace
        WHERE n.nspname = 'wi_report' AND NOT t.tgisinternal AND t.tgenabled = 'O') <> 4 THEN
        RAISE EXCEPTION 'M06 FAIL: Expected 4 enabled immutability triggers in wi_report';
    END IF;

    -- 3. Verify least-privilege grants & PUBLIC function EXECUTE revocation
    IF NOT pg_catalog.has_table_privilege('wi_report_reader', 'wi_report.vw_workforce_overview', 'SELECT')
       OR NOT pg_catalog.has_table_privilege('wi_report_reader', 'wi_report.vw_attrition_patterns', 'SELECT')
       OR NOT pg_catalog.has_table_privilege('wi_report_reader', 'wi_report.vw_compensation_performance', 'SELECT')
       OR NOT pg_catalog.has_table_privilege('wi_report_reader', 'wi_report.vw_tenure_career_development', 'SELECT')
       OR pg_catalog.has_table_privilege('wi_report_reader', 'wi_report.agg_workforce_overview', 'SELECT')
       OR pg_catalog.has_table_privilege('wi_pub_svc', 'wi_report.agg_workforce_overview', 'UPDATE, DELETE') THEN
        RAISE EXCEPTION 'M06 FAIL: Role privilege mismatch on wi_report';
    END IF;

    IF EXISTS (
        SELECT 1 FROM pg_catalog.pg_proc p
        JOIN pg_catalog.pg_namespace n ON n.oid = p.pronamespace
        CROSS JOIN LATERAL pg_catalog.aclexplode(COALESCE(p.proacl, pg_catalog.acldefault('f', p.proowner))) a
        WHERE n.nspname = 'wi_report' AND a.grantee = 0
    ) THEN
        RAISE EXCEPTION 'M06 FAIL: PUBLIC has EXECUTE on wi_report function';
    END IF;

    IF NOT EXISTS (
        SELECT 1 FROM pg_catalog.pg_proc p
        JOIN pg_catalog.pg_namespace n ON n.oid = p.pronamespace
        WHERE n.nspname = 'wi_report' AND p.proname = 'fn_guard_reporting_aggregates'
          AND p.prosecdef IS TRUE
          AND pg_catalog.pg_get_userbyid(p.proowner) = 'wi_db_owner'
          AND 'search_path=pg_catalog, wi_report, wi_pub, pg_temp' = ANY(p.proconfig)
    ) THEN
        RAISE EXCEPTION 'M06 FAIL: fn_guard_reporting_aggregates security properties invalid';
    END IF;

    RAISE NOTICE 'M06 STRUCTURAL & SECURITY VALIDATION PASS';
END $$;
