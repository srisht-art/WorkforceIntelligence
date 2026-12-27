# OD-12 Implementation Package Guide

- **Status**: **REVIEW DRAFT — NOT EXECUTED** (All 7 `OD-12` conditions remain **OPEN** until executed and verified against PostgreSQL 19).

## 1. Preconditions & Target Environment
- Target: Disposable `workforce_intelligence_scratch` (PostgreSQL 19, `127.0.0.1:5433`) or fresh `wi_scratch` with `M01`–`M04` applied.
- Operator privileges: Superuser / `CREATEROLE` for `00`–`03`; separate direct `psql -U wi_admin_op` session for `session_user` verification.

## 2. Execution Order & Evidence Preservation
1. `psql -v ON_ERROR_STOP=1 -f database/security/00_od12_preflight.sql | Tee-Object -FilePath preflight_inventory.log` (save as rollback evidence).
2. `psql -v ON_ERROR_STOP=1 -f database/security/01_create_roles.sql`
3. `psql -v ON_ERROR_STOP=1 -f database/security/02_ownership_and_defaults.sql`
4. `psql -v ON_ERROR_STOP=1 -f database/security/03_grants_and_admin_functions.sql`
5. `psql -v ON_ERROR_STOP=1 -f database/tests/validate_od12_security.sql`

## 3. Rollback Procedures (Inventory-Based)
- **Step 3**: Restore prior `fn_clear_stale_lock` definition/ACL from `preflight_inventory.log` (do not blindly `DROP FUNCTION` if it pre-existed); `REVOKE` Step 3 grants.
- **Step 2**: Restore original owners, ACLs, and `ALTER DEFAULT PRIVILEGES` for every schema, table, sequence, and function from `preflight_inventory.log`.
- **Step 1**: `DROP ROLE` only for newly created roles (not pre-existing roles) after all owned objects are restored.
- **Stop & Escalate**: Stop immediately on any `ON_ERROR_STOP` failure, `pg_auth_members` violation, or `pg_roles` attribute mismatch.
