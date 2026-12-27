-- =============================================================================
-- OD-12 Step 0: 00_od12_preflight.sql
-- Purpose:  Read-only environment and security inventory before OD-12 execution.
-- Status:   REVIEW DRAFT — NOT EXECUTED
--
-- How to save complete output as pre-execution security inventory evidence:
--   $pgExit = 0
--   & "C:\Program Files\PostgreSQL\19\bin\psql.exe" -h 127.0.0.1 -p 5432 `
--     -U postgres -W -d workforce_intelligence_scratch -v ON_ERROR_STOP=1 `
--     -f "database\security\00_od12_preflight.sql" *>&1 | `
--     Tee-Object -FilePath "od12_preflight_inventory.log"
--   $pgExit = $LASTEXITCODE
--   if ($pgExit -ne 0) { throw "Preflight failed with exit code $pgExit" }
-- =============================================================================

\set ON_ERROR_STOP on

-- 1. Environment & Session Identity
SELECT
    version()                              AS pg_version,
    current_setting('server_version_num')  AS server_version_num,
    inet_server_addr()                     AS server_addr,
    inet_server_port()                     AS server_port,
    d.oid                                  AS database_oid,
    current_database()                     AS database_name,
    current_user                           AS current_role,
    session_user                           AS session_role,
    clock_timestamp()                      AS captured_at
FROM pg_catalog.pg_database d
WHERE d.datname = current_database();

-- 2. Existing Roles & Security Attributes (missing roles reported via LEFT JOIN)
WITH expected_roles(rolname) AS (
    VALUES ('wi_db_owner'), ('wi_ingest_svc'), ('wi_process_svc'),
           ('wi_pub_svc'), ('wi_report_reader'), ('wi_admin_op')
)
SELECT
    e.rolname AS expected_role,
    (r.oid IS NOT NULL) AS exists_in_cluster,
    r.rolcanlogin, r.rolinherit, r.rolsuper,
    r.rolcreatedb, r.rolcreaterole, r.rolreplication, r.rolbypassrls
FROM expected_roles e
LEFT JOIN pg_catalog.pg_roles r ON r.rolname = e.rolname
ORDER BY e.rolname;

-- 3. Direct Role Memberships Only (PG 16-19: admin_option, inherit_option, set_option)
--    Note: This query lists direct memberships only; nested/indirect paths are evaluated via pg_has_role(..., 'MEMBER'/'SET').
SELECT
    r.rolname AS role_name,
    m.rolname AS member_name,
    am.admin_option,
    am.inherit_option,
    am.set_option
FROM pg_catalog.pg_auth_members am
JOIN pg_catalog.pg_roles r ON r.oid = am.roleid
JOIN pg_catalog.pg_roles m ON m.oid = am.member
WHERE r.rolname LIKE 'wi\_%' ESCAPE '\'
   OR m.rolname LIKE 'wi\_%' ESCAPE '\'
ORDER BY 1, 2;

-- 4. Schema Ownership & Expanded ACLs (public + 5 application schemas)
SELECT
    n.nspname AS schema_name,
    pg_catalog.pg_get_userbyid(n.nspowner) AS owner,
    (n.nspacl IS NULL) AS acl_is_null_uses_builtin_default,
    CASE WHEN a.grantee = 0 THEN 'PUBLIC' ELSE pg_catalog.pg_get_userbyid(a.grantee) END AS grantee,
    a.privilege_type,
    a.is_grantable
FROM pg_catalog.pg_namespace n
LEFT JOIN LATERAL pg_catalog.aclexplode(COALESCE(n.nspacl, pg_catalog.acldefault('n', n.nspowner))) a ON TRUE
WHERE n.nspname IN ('public', 'wi_ingest', 'wi_process', 'wi_pub', 'wi_audit', 'wi_report')
ORDER BY 1, 3, 4;

-- 5a. Relations (Tables, Partitioned, Views, Matviews, Foreign, Sequences) & ACLs
SELECT
    n.nspname AS schema_name,
    c.relname AS object_name,
    c.relkind,
    pg_catalog.pg_get_userbyid(c.relowner) AS owner,
    (c.relacl IS NULL) AS acl_is_null_uses_builtin_default,
    CASE WHEN a.grantee = 0 THEN 'PUBLIC' ELSE pg_catalog.pg_get_userbyid(a.grantee) END AS grantee,
    a.privilege_type
FROM pg_catalog.pg_class c
JOIN pg_catalog.pg_namespace n ON n.oid = c.relnamespace
LEFT JOIN LATERAL pg_catalog.aclexplode(
    CASE
        WHEN c.relkind = 'S' THEN COALESCE(c.relacl, pg_catalog.acldefault('s', c.relowner))
        ELSE COALESCE(c.relacl, pg_catalog.acldefault('r', c.relowner))
    END
) a ON TRUE
WHERE n.nspname IN ('wi_ingest', 'wi_process', 'wi_pub', 'wi_audit', 'wi_report')
  AND c.relkind IN ('r', 'p', 'v', 'm', 'f', 'S')
ORDER BY 1, 3, 2, 6, 7;

-- 5b. Sequence Dependencies (Identity vs. Serial)
SELECT DISTINCT
    sn.nspname AS sequence_schema,
    seq.relname AS sequence_name,
    CASE dep.deptype WHEN 'i' THEN 'IDENTITY' WHEN 'a' THEN 'SERIAL' END AS sequence_dep_kind,
    tn.nspname AS owning_schema,
    tbl.relname AS owning_table,
    att.attname AS owning_column
FROM pg_catalog.pg_depend dep
JOIN pg_catalog.pg_class seq ON seq.oid = dep.objid AND seq.relkind = 'S'
JOIN pg_catalog.pg_namespace sn ON sn.oid = seq.relnamespace
JOIN pg_catalog.pg_class tbl ON tbl.oid = dep.refobjid AND tbl.relkind IN ('r', 'p')
JOIN pg_catalog.pg_namespace tn ON tn.oid = tbl.relnamespace
JOIN pg_catalog.pg_attribute att
  ON att.attrelid = dep.refobjid AND att.attnum = dep.refobjsubid AND att.attisdropped = FALSE
WHERE dep.classid = 'pg_catalog.pg_class'::regclass
  AND dep.refclassid = 'pg_catalog.pg_class'::regclass
  AND dep.deptype IN ('a', 'i')
  AND sn.nspname IN ('wi_ingest', 'wi_process', 'wi_pub', 'wi_audit', 'wi_report')
ORDER BY 1, 2;

-- 6. Functions & Procedures: Signature, Kind, Owner, Language, Volatility, SECURITY DEFINER, Config, Definition & Effective ACL
SELECT
    n.nspname AS schema_name,
    p.proname AS function_name,
    p.prokind,
    pg_catalog.pg_get_function_identity_arguments(p.oid) AS identity_args,
    pg_catalog.pg_get_userbyid(p.proowner) AS owner,
    l.lanname AS language,
    p.provolatile AS volatility,
    p.proparallel AS parallel_safety,
    p.proleakproof AS is_leakproof,
    p.prosecdef AS is_security_definer,
    p.proconfig AS config,
    (p.proacl IS NULL) AS acl_is_null_uses_builtin_default,
    CASE
        WHEN p.prokind IN ('f', 'p') THEN pg_catalog.pg_get_functiondef(p.oid)
        ELSE format('<UNSUPPORTED prokind=%s: pg_get_functiondef skipped>', p.prokind)
    END AS function_def,
    CASE WHEN a.grantee = 0 THEN 'PUBLIC' ELSE pg_catalog.pg_get_userbyid(a.grantee) END AS grantee,
    a.privilege_type
FROM pg_catalog.pg_proc p
JOIN pg_catalog.pg_namespace n ON n.oid = p.pronamespace
JOIN pg_catalog.pg_language l ON l.oid = p.prolang
LEFT JOIN LATERAL pg_catalog.aclexplode(COALESCE(p.proacl, pg_catalog.acldefault('f', p.proowner))) a ON TRUE
WHERE n.nspname IN ('wi_ingest', 'wi_process', 'wi_pub', 'wi_audit', 'wi_report')
ORDER BY 1, 2, 14, 15;

-- 7. Database ACLs & Default ACLs (Global vs. Schema-Specific)
SELECT
    d.datname,
    CASE WHEN a.grantee = 0 THEN 'PUBLIC' ELSE pg_catalog.pg_get_userbyid(a.grantee) END AS grantee,
    a.privilege_type,
    a.is_grantable
FROM pg_catalog.pg_database d
LEFT JOIN LATERAL pg_catalog.aclexplode(COALESCE(d.datacl, pg_catalog.acldefault('d', d.datdba))) a ON TRUE
WHERE d.datname = current_database()
ORDER BY 2, 3;

SELECT
    pg_catalog.pg_get_userbyid(d.defaclrole) AS for_role,
    COALESCE(n.nspname, '<GLOBAL>') AS schema_name,
    d.defaclobjtype AS obj_type,
    CASE WHEN a.grantee = 0 THEN 'PUBLIC' ELSE pg_catalog.pg_get_userbyid(a.grantee) END AS grantee,
    a.privilege_type,
    a.is_grantable
FROM pg_catalog.pg_default_acl d
LEFT JOIN pg_catalog.pg_namespace n ON n.oid = d.defaclnamespace
LEFT JOIN LATERAL pg_catalog.aclexplode(d.defaclacl) a ON TRUE
ORDER BY 1, 2, 3, 4;

-- 8. Column-Level ACL Inventory (non-null attacl only; user columns, non-dropped)
SELECT
    n.nspname AS schema_name,
    c.relname AS relation_name,
    att.attname AS column_name,
    CASE WHEN a.grantee = 0 THEN 'PUBLIC' ELSE pg_catalog.pg_get_userbyid(a.grantee) END AS grantee,
    a.privilege_type,
    a.is_grantable
FROM pg_catalog.pg_attribute att
JOIN pg_catalog.pg_class c ON c.oid = att.attrelid
JOIN pg_catalog.pg_namespace n ON n.oid = c.relnamespace
CROSS JOIN LATERAL pg_catalog.aclexplode(att.attacl) a
WHERE n.nspname IN ('wi_ingest', 'wi_process', 'wi_pub', 'wi_audit', 'wi_report')
  AND att.attnum > 0
  AND att.attisdropped = FALSE
  AND att.attacl IS NOT NULL
ORDER BY 1, 2, 3, 4, 5;

-- 9. Trigger Inventory (non-internal triggers)
SELECT
    tn.nspname AS trigger_schema,
    tbl.relname AS trigger_table,
    t.tgname AS trigger_name,
    CASE t.tgenabled
        WHEN 'O' THEN 'ORIGIN'
        WHEN 'D' THEN 'DISABLED'
        WHEN 'R' THEN 'REPLICA'
        WHEN 'A' THEN 'ALWAYS'
        ELSE t.tgenabled::TEXT
    END AS enabled_state,
    pg_catalog.pg_get_triggerdef(t.oid) AS trigger_def,
    fn.nspname AS function_schema,
    p.proname AS function_name,
    pg_catalog.pg_get_function_identity_arguments(p.oid) AS function_args,
    pg_catalog.pg_get_userbyid(p.proowner) AS function_owner,
    p.prosecdef AS function_is_security_definer
FROM pg_catalog.pg_trigger t
JOIN pg_catalog.pg_class tbl ON tbl.oid = t.tgrelid
JOIN pg_catalog.pg_namespace tn ON tn.oid = tbl.relnamespace
JOIN pg_catalog.pg_proc p ON p.oid = t.tgfoid
JOIN pg_catalog.pg_namespace fn ON fn.oid = p.pronamespace
WHERE tn.nspname IN ('wi_ingest', 'wi_process', 'wi_pub', 'wi_audit', 'wi_report')
  AND NOT t.tgisinternal
ORDER BY 1, 2, 3;
