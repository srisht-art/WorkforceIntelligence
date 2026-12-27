# OD-12: Role and Privilege Architecture Design

- **Document ID**: WI-DBD-001-OD12
- **Status**: **APPROVED (2026-12-22)** — Architecture approved; all 7 `OD-12` implementation conditions remain **OPEN** until SQL implementation and PostgreSQL verification are complete.
- **Governing Baselines**: `WI-DBD-001 v0.3 §8`, `WI-DBD-001_Decision_Addendum_OD12_DB11_OD13.md §1`, `TDD v0.1 §X.X`
- **Date**: 2026-12-22

---

## 1. Decision Summary
- **Already Approved**: Six-role model (`wi_db_owner`, `wi_ingest_svc`, `wi_process_svc`, `wi_pub_svc`, `wi_report_reader`, `wi_admin_op`) conditionally approved (`2026-12-22`).
- **New Recommendations (Pending Approval)**:
  1. Transfer all `M01`–`M04` objects to `wi_db_owner` (`NOLOGIN`) and execute all future migrations under `SET ROLE wi_db_owner;`.
  2. Use `SECURITY DEFINER` functions (owned by `wi_db_owner`) for `wi_admin_op` stale-lock recovery instead of direct `UPDATE` on `wi_audit.processing_lock`.
  3. Revoke `CONNECT`, `TEMP` on database and `CREATE` on `public` from `PUBLIC`, granting `CONNECT` explicitly to the 5 login roles.

---

## 2. Role Responsibility Definitions

| Role | Type | Responsibility |
|---|---|---|
| `wi_db_owner` | `NOLOGIN` | Owns all 5 schemas, tables, sequences, functions, and views; executes DDL via `SET ROLE wi_db_owner`. |
| `wi_ingest_svc` | `LOGIN` | Inserts batches and immutable `source_record` rows; acquires/releases `processing_lock`; writes `audit_log`. |
| `wi_process_svc` | `LOGIN` | Reads `wi_ingest`; writes `processing_job`, `duplicate_group`, `processing_outcome`; acquires/releases `processing_lock`; writes `audit_log`. |
| `wi_pub_svc` | `LOGIN` | Reads `wi_process`; writes `wi_pub` (`M05`) and `wi_report` aggregates; acquires/releases `processing_lock`; writes `audit_log`. |
| `wi_report_reader` | `LOGIN` | Read-only `SELECT` on approved `wi_report` views (`M06` / `WI-RVC-001`) only. |
| `wi_admin_op` | `LOGIN` | Operational maintenance (stale-lock recovery, retention execution under `OD-16`); no `SUPERUSER`, no `wi_db_owner` membership. |

---

## 3. Object Ownership Strategy
- **Existing `M01`–`M04` Objects**: Transfer ownership of all 5 schemas, all tables (`ingestion_batch`, `source_record`, `processing_job`, `duplicate_group`, `processing_outcome`, `processing_lock`, `audit_log`), all `IDENTITY` sequences, and all trigger functions (`fn_source_record_immutable`, `fn_prevent_terminal_job_reopen`, `fn_check_conflicting_group_quarantined`, `fn_audit_log_immutable`) to `wi_db_owner`.
- **Future Migrations (`M05`+)**: Migration runner connects as an admin/deployer role that is a member of `wi_db_owner` (or runs `SET ROLE wi_db_owner;` at the start of each migration) so every new object is owned by `wi_db_owner`.

---

## 4. Default-Privilege Strategy
- `ALTER DEFAULT PRIVILEGES FOR ROLE wi_db_owner` must be configured for `TABLES`, `SEQUENCES`, and `FUNCTIONS` in `wi_ingest`, `wi_process`, `wi_pub`, and `wi_audit` to `REVOKE ALL ON ... FROM PUBLIC, wi_report_reader;` (preventing PostgreSQL's default `PUBLIC` `EXECUTE` grant on future functions).
- **Existing vs. Future Functions**: Existing `M02`–`M04` trigger functions require explicit `REVOKE EXECUTE ON ALL FUNCTIONS IN SCHEMA ... FROM PUBLIC;`, whereas future functions are governed by `ALTER DEFAULT PRIVILEGES FOR ROLE wi_db_owner`.
- **Why creator role matters**: PostgreSQL `ALTER DEFAULT PRIVILEGES` applies *only* to objects created by the specified `FOR ROLE` (`wi_db_owner`). If a migration runs as `postgres` without `SET ROLE wi_db_owner`, `wi_db_owner` default privileges will **not** apply.

---

## 5. Least-Privilege Grant Matrix

| Role | DB `CONNECT` / `TEMP` | `wi_ingest` | `wi_process` | `wi_pub` (`M05`) | `wi_audit` | `wi_report` |
|---|---|---|---|---|---|---|
| `wi_db_owner` | N/A (`NOLOGIN`) | `OWNER` | `OWNER` | `OWNER` | `OWNER` | `OWNER` |
| `wi_ingest_svc` | `CONNECT`, `TEMP` | `USAGE`; `SELECT, INSERT` tables; `USAGE` seq | None | None | `USAGE`; `SELECT, UPDATE` `processing_lock`; `INSERT` `audit_log` | None |
| `wi_process_svc` | `CONNECT`, `TEMP` | `USAGE`; `SELECT` tables | `USAGE`; `SELECT, INSERT, UPDATE` tables; `USAGE` seq | None | `USAGE`; `SELECT, UPDATE` `processing_lock`; `INSERT` `audit_log` | None |
| `wi_pub_svc` | `CONNECT`, `TEMP` | None | `USAGE`; `SELECT` tables | `USAGE`; `SELECT, INSERT, UPDATE` tables; `USAGE` seq | `USAGE`; `SELECT, UPDATE` `processing_lock`; `INSERT` `audit_log` | `USAGE`; `SELECT, INSERT, UPDATE` on aggregate tables only (if used by `WI-RVC-001`; no `CREATE`/DDL, no view ownership) |
| `wi_report_reader` | `CONNECT` (no `TEMP`) | **None** | **None** | **None** | **None** | `USAGE`; `SELECT` on approved views (`M06`) |
| `wi_admin_op` | `CONNECT` | **None** | **None** | `USAGE`; `SELECT` `refresh_control` (read-only) | `USAGE`; `EXECUTE` on `SECURITY DEFINER` stale-lock/retention procs | **None** |

*Note*: `DELETE` and `TRUNCATE` are **not** granted to any service role on any table.

---

## 6. PUBLIC Privilege Policy
- `REVOKE ALL ON DATABASE workforce_intelligence FROM PUBLIC;` (paired with explicit `GRANT CONNECT ON DATABASE ... TO wi_ingest_svc, wi_process_svc, wi_pub_svc, wi_report_reader, wi_admin_op;`).
- `REVOKE CREATE ON SCHEMA public FROM PUBLIC;`
- `REVOKE ALL ON SCHEMA wi_ingest, wi_process, wi_pub, wi_audit, wi_report FROM PUBLIC;` (already in `M01`).
- `REVOKE EXECUTE ON ALL FUNCTIONS IN SCHEMA wi_ingest, wi_process, wi_pub, wi_audit FROM PUBLIC;`.

---

## 7. Reporting-Reader Isolation (`wi_report_reader`)
- **Current State (pre-M06)**: `wi_report_reader` has `USAGE` on `wi_report` only and **zero** privileges on `wi_ingest`, `wi_process`, `wi_pub`, and `wi_audit`.
- **Future M06 State**: `wi_report_reader` receives `SELECT` **only** on explicitly approved `WI-RVC-001` views owned by `wi_db_owner` (with `security_barrier = true` where appropriate). `wi_report_reader` has no `TEMP` privilege, no `CREATE` privilege, and no membership in any other role.

---

## 8. Administrative Role Recommendation (`wi_admin_op`)
- **Operating Model**: `LOGIN` role, **no** `SUPERUSER`, **no** membership in `wi_db_owner`.
- **Stale-Lock Recovery & Audit (`SECURITY DEFINER` Hardening)**: Instead of granting direct `UPDATE` on `wi_audit.processing_lock` or `INSERT` on `wi_audit.audit_log`, `wi_admin_op` should execute restricted `SECURITY DEFINER` functions owned by `wi_db_owner` (e.g., `wi_audit.fn_clear_stale_lock(p_reason TEXT, p_actor TEXT)`), which:
  - Set `SET search_path = pg_catalog, wi_audit` and schema-qualify all object references.
  - Validate inputs and atomically clear `processing_lock` + insert the mandatory `audit_log` entry.
  - Explicitly `REVOKE EXECUTE ... FROM PUBLIC;` and `GRANT EXECUTE ... TO wi_admin_op;` only.
  - Are owned by `wi_db_owner` so untrusted roles cannot replace referenced objects.
- **Retention Administration**: Deferred until `OD-16` is resolved.

---

## 9. Security Acceptance-Test Plan
Execute as each role via `SET ROLE`:
1. **`wi_report_reader` (`T-TDD-03`, `T-TDD-04`)**: Verify `SELECT` fails with `permission denied` on `wi_ingest.source_record`, `wi_process.processing_outcome`, `wi_audit.audit_log`, and `wi_pub.*`.
2. **Service Roles**: Verify `wi_ingest_svc` cannot read `wi_process`; `wi_process_svc` cannot write `wi_ingest`; no service role can `DELETE` or `TRUNCATE` `audit_log` or `source_record`.
3. **`wi_admin_op`**: Verify `wi_admin_op` cannot `SELECT` `wi_ingest.source_record` or `wi_process.processing_outcome`, and can only clear stale locks via the `SECURITY DEFINER` function.
4. **`PUBLIC`, Ownership & Membership (`pg_auth_members`)**: Verify `pg_catalog` shows `wi_db_owner` owns all objects, `PUBLIC` has no `CONNECT`/`CREATE`/`EXECUTE` on private schemas, and `pg_auth_members` + `pg_roles` confirm `wi_report_reader` and `wi_admin_op` have `NOINHERIT` and **zero** direct or indirect membership in `wi_db_owner` or any service role.

---

## 10. Implementation Sequence (Later SQL Work)
1. **Create roles (`M01a`)**: Use guarded `DO $$` blocks checking `pg_roles` (since `CREATE ROLE IF NOT EXISTS` is unsupported). Validate existing role attributes (`rolcanlogin`, `rolinherit`, `rolsuper`) and memberships; fail immediately if an existing role differs from the approved architecture.
2. **Pre-transfer inventory & ownership transfer (`M04a`)**: Capture a pre-transfer ownership inventory from `pg_catalog` (`pg_namespace`, `pg_class`, `pg_proc`) recording each schema, table, sequence, and function and its original owner. Transfer `M01`–`M04` objects to `wi_db_owner`; rollback must restore original owners from the recorded inventory rather than assuming `REASSIGN OWNED BY ... TO postgres`.
3. **Apply `PUBLIC` hardening & default privileges**: Revoke `CONNECT`/`TEMP`/`CREATE ON SCHEMA public` and private `EXECUTE` from `PUBLIC`; configure `ALTER DEFAULT PRIVILEGES FOR ROLE wi_db_owner`.
4. **Apply grants & `SECURITY DEFINER` functions (`M04b`)**: Apply least-privilege `GRANT`s and `wi_audit.fn_clear_stale_lock`.
5. **Run security acceptance tests (`validate_od12_security.sql`)**: Execute `T-TDD-03`, `T-TDD-04`, `pg_auth_members`, and `NOINHERIT` checks.
