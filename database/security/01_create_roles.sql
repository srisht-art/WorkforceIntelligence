-- =============================================================================
-- OD-12 Step 1: 01_create_roles.sql
-- Purpose:  Idempotently create and validate the 6 approved PostgreSQL roles.
-- Status:   REVIEW DRAFT — NOT EXECUTED
--
-- Security Assumptions & Notes:
--   - Password provisioning for LOGIN roles is intentionally excluded from this
--     script and must be handled securely outside version-controlled SQL.
--   - No migration-runner role or membership in wi_db_owner is granted here.
--   - Existing roles are never silently altered; any attribute mismatch or
--     prohibited direct/indirect membership raises an exception and aborts.
-- =============================================================================

\set ON_ERROR_STOP on

BEGIN;

DO $$
DECLARE
    v_rec RECORD;
    v_roles CONSTANT TEXT[][] := ARRAY[
        ['wi_db_owner',      'false', 'true'],
        ['wi_ingest_svc',    'true',  'true'],
        ['wi_process_svc',   'true',  'true'],
        ['wi_pub_svc',       'true',  'true'],
        ['wi_report_reader', 'true',  'false'],
        ['wi_admin_op',      'true',  'false']
    ];
    v_i INTEGER;
    v_name TEXT;
    v_login BOOLEAN;
    v_inherit BOOLEAN;
    v_svc TEXT;
BEGIN
    -- 1. Create missing roles or strictly validate existing role attributes
    FOR v_i IN 1..array_length(v_roles, 1) LOOP
        v_name    := v_roles[v_i][1];
        v_login   := v_roles[v_i][2]::BOOLEAN;
        v_inherit := v_roles[v_i][3]::BOOLEAN;

        SELECT rolcanlogin, rolinherit, rolsuper, rolcreatedb, rolcreaterole, rolreplication, rolbypassrls
        INTO v_rec
        FROM pg_catalog.pg_roles
        WHERE rolname = v_name;

        IF NOT FOUND THEN
            EXECUTE format(
                'CREATE ROLE %I %s %s NOSUPERUSER NOCREATEDB NOCREATEROLE NOREPLICATION NOBYPASSRLS',
                v_name,
                CASE WHEN v_login THEN 'LOGIN' ELSE 'NOLOGIN' END,
                CASE WHEN v_inherit THEN 'INHERIT' ELSE 'NOINHERIT' END
            );
        ELSE
            IF v_rec.rolcanlogin IS DISTINCT FROM v_login
               OR v_rec.rolinherit IS DISTINCT FROM v_inherit
               OR v_rec.rolsuper IS TRUE
               OR v_rec.rolcreatedb IS TRUE
               OR v_rec.rolcreaterole IS TRUE
               OR v_rec.rolreplication IS TRUE
               OR v_rec.rolbypassrls IS TRUE THEN
                RAISE EXCEPTION
                    'Existing role % has unexpected attributes (login=%, inherit=%, super=%, createdb=%, createrole=%, replication=%, bypassrls=%)',
                    v_name, v_rec.rolcanlogin, v_rec.rolinherit, v_rec.rolsuper,
                    v_rec.rolcreatedb, v_rec.rolcreaterole, v_rec.rolreplication, v_rec.rolbypassrls;
            END IF;
        END IF;
    END LOOP;

    -- 2. Detect prohibited direct or indirect memberships via pg_auth_members
    --    a) wi_report_reader and wi_admin_op must not be members of any role,
    --       and no role may be a member of wi_report_reader or wi_admin_op.
    IF EXISTS (
        SELECT 1
        FROM pg_catalog.pg_auth_members am
        JOIN pg_catalog.pg_roles m ON m.oid = am.member
        JOIN pg_catalog.pg_roles r ON r.oid = am.roleid
        WHERE m.rolname IN ('wi_report_reader', 'wi_admin_op')
           OR r.rolname IN ('wi_report_reader', 'wi_admin_op')
    ) THEN
        RAISE EXCEPTION 'Prohibited role membership detected involving wi_report_reader or wi_admin_op';
    END IF;

    --    b) Service roles must not directly or indirectly inherit or assume wi_db_owner
    FOREACH v_svc IN ARRAY ARRAY['wi_ingest_svc', 'wi_process_svc', 'wi_pub_svc'] LOOP
        IF pg_catalog.pg_has_role(v_svc, 'wi_db_owner', 'MEMBER')
           OR pg_catalog.pg_has_role(v_svc, 'wi_db_owner', 'SET') THEN
            RAISE EXCEPTION 'Prohibited membership/SET path detected: % -> wi_db_owner', v_svc;
        END IF;
    END LOOP;

    --    c) No unexpected direct memberships involving any of the 6 approved roles
    IF EXISTS (
        SELECT 1
        FROM pg_catalog.pg_auth_members am
        JOIN pg_catalog.pg_roles m ON m.oid = am.member
        JOIN pg_catalog.pg_roles r ON r.oid = am.roleid
        WHERE m.rolname IN ('wi_db_owner', 'wi_ingest_svc', 'wi_process_svc', 'wi_pub_svc', 'wi_report_reader', 'wi_admin_op')
           OR r.rolname IN ('wi_db_owner', 'wi_ingest_svc', 'wi_process_svc', 'wi_pub_svc', 'wi_report_reader', 'wi_admin_op')
    ) THEN
        RAISE EXCEPTION 'Unexpected direct role membership detected involving one of the 6 approved roles';
    END IF;

    -- 3. Strict post-creation assertions: all 6 roles must exist with exact approved attributes
    FOR v_i IN 1..array_length(v_roles, 1) LOOP
        v_name    := v_roles[v_i][1];
        v_login   := v_roles[v_i][2]::BOOLEAN;
        v_inherit := v_roles[v_i][3]::BOOLEAN;

        SELECT rolcanlogin, rolinherit, rolsuper, rolcreatedb, rolcreaterole, rolreplication, rolbypassrls
        INTO v_rec
        FROM pg_catalog.pg_roles
        WHERE rolname = v_name;

        IF NOT FOUND THEN
            RAISE EXCEPTION 'Post-creation assertion failed: role % does not exist', v_name;
        END IF;

        IF v_rec.rolcanlogin IS DISTINCT FROM v_login
           OR v_rec.rolinherit IS DISTINCT FROM v_inherit
           OR v_rec.rolsuper IS TRUE
           OR v_rec.rolcreatedb IS TRUE
           OR v_rec.rolcreaterole IS TRUE
           OR v_rec.rolreplication IS TRUE
           OR v_rec.rolbypassrls IS TRUE THEN
            RAISE EXCEPTION 'Post-creation assertion failed for role %: unexpected attributes', v_name;
        END IF;
    END LOOP;
END $$;

COMMIT;

-- =============================================================================
-- Read-Only Post-Creation Verification Query
-- =============================================================================
SELECT
    rolname,
    rolcanlogin,
    rolinherit,
    rolsuper,
    rolcreatedb,
    rolcreaterole,
    rolreplication,
    rolbypassrls
FROM pg_catalog.pg_roles
WHERE rolname IN (
    'wi_db_owner',
    'wi_ingest_svc',
    'wi_process_svc',
    'wi_pub_svc',
    'wi_report_reader',
    'wi_admin_op'
)
ORDER BY rolname;
