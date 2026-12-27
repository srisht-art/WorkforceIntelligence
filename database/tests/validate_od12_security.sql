
-- =============================================================================
-- I & J. Default ACLs & fn_clear_stale_lock security
-- =============================================================================

DO $$
BEGIN
    -- I. Verify global default function ACL retains owner EXECUTE.
    IF NOT EXISTS (
        SELECT 1
        FROM pg_catalog.pg_default_acl d
        JOIN pg_catalog.pg_roles r
          ON r.oid = d.defaclrole
        CROSS JOIN LATERAL pg_catalog.aclexplode(
            COALESCE(d.defaclacl, pg_catalog.acldefault('f', r.oid))
        ) a
        WHERE r.rolname = 'wi_db_owner'
          AND d.defaclnamespace = 0
          AND d.defaclobjtype = 'f'
          AND pg_catalog.pg_get_userbyid(a.grantee) = 'wi_db_owner'
          AND a.privilege_type = 'EXECUTE'
    ) THEN
        RAISE EXCEPTION
            'OD12 FAIL (I): Global default function ACL for wi_db_owner missing or lacks owner EXECUTE';
    END IF;

    -- I. Verify no explicit default ACL grants PUBLIC or
    -- wi_report_reader privileges in global or application schemas.
    IF EXISTS (
        SELECT 1
        FROM pg_catalog.pg_default_acl d
        JOIN pg_catalog.pg_roles r
          ON r.oid = d.defaclrole
        LEFT JOIN pg_catalog.pg_namespace n
          ON n.oid = d.defaclnamespace
        CROSS JOIN LATERAL pg_catalog.aclexplode(d.defaclacl) a
        WHERE r.rolname = 'wi_db_owner'
          AND (
              d.defaclnamespace = 0
              OR n.nspname IN (
                  'wi_ingest',
                  'wi_process',
                  'wi_pub',
                  'wi_audit',
                  'wi_report'
              )
          )
          AND (
              a.grantee = 0
              OR pg_catalog.pg_get_userbyid(a.grantee) = 'wi_report_reader'
          )
    ) THEN
        RAISE EXCEPTION
            'OD12 FAIL (I): Unintended default ACL for PUBLIC or wi_report_reader';
    END IF;

    -- J. Verify SECURITY DEFINER, ownership and fixed search_path.
    IF NOT EXISTS (
        SELECT 1
        FROM pg_catalog.pg_proc p
        JOIN pg_catalog.pg_namespace n
          ON n.oid = p.pronamespace
        WHERE n.nspname = 'wi_audit'
          AND p.proname = 'fn_clear_stale_lock'
          AND p.prosecdef IS TRUE
          AND pg_catalog.pg_get_userbyid(p.proowner) = 'wi_db_owner'
          AND 'search_path=pg_catalog, wi_audit, pg_temp' = ANY(p.proconfig)
    ) THEN
        RAISE EXCEPTION
            'OD12 FAIL (J): fn_clear_stale_lock security properties invalid';
    END IF;

    -- J. Verify the intended admin role has function EXECUTE.
    IF NOT pg_catalog.has_function_privilege(
        'wi_admin_op',
        'wi_audit.fn_clear_stale_lock(text)',
        'EXECUTE'
    ) THEN
        RAISE EXCEPTION
            'OD12 FAIL (J): wi_admin_op lacks EXECUTE on fn_clear_stale_lock';
    END IF;

    RAISE NOTICE 'OD12 I/J DEFAULT ACL & FUNCTION SECURITY PASS';
END $$;
