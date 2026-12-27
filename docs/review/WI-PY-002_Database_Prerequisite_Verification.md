# WI-PY-002: Database Prerequisite Verification (Pre-Execution Review)

- **Document ID**: WI-PY-002
- **Status**: **Proposed — Pending Owner Approval (No SQL executed)**
- **Target Scratch Database**: `workforce_intelligence_scratch` (`127.0.0.1:5432`, PostgreSQL 19)
- **Date**: 2026-12-25

---

## 1. DB-11 — `wi_process.processing_job` Idempotency Index
- **Evidence**: `database/pending/M03_idempotency_index_pending.sql`, `docs/database/WI-DBD-001_Decision_Addendum_OD12_DB11_OD13.md §2`, `database/migrations/M03__create_processing_tables.sql`.
- **Findings**: `uq_processing_job_idempotency` (`UNIQUE (idempotency_key) WHERE is_forced_rerun = FALSE AND job_status <> 'FAILED'`) is **approved** but **not yet executed** on `workforce_intelligence_scratch`.
- **Proposed Remediation SQL (Requires Approval)**:
  ```sql
  \set ON_ERROR_STOP on
  BEGIN;
  CREATE UNIQUE INDEX IF NOT EXISTS uq_processing_job_idempotency
      ON wi_process.processing_job (idempotency_key)
      WHERE is_forced_rerun = FALSE AND job_status <> 'FAILED';
  COMMIT;
  ```

---

## 2. `wi_pub` Sequence `USAGE` (`wi_pub_svc`)
- **Evidence**: `database/migrations/M05__create_publication_control.sql` (`published_snapshot.snapshot_id` → `wi_pub.published_snapshot_snapshot_id_seq`; `refresh_control.refresh_id` → `wi_pub.refresh_control_refresh_id_seq`).
- **Findings**: `GENERATED ALWAYS AS IDENTITY` still requires `USAGE` on the underlying sequence for `INSERT` / `currval` / `nextval` by `wi_pub_svc` (unless `INSERT`s only use `DEFAULT` without sequence calls, though `pg_get_serial_sequence` / `currval` requires `USAGE`). Minimum required grant is explicit `USAGE` on the two sequences, not a broad schema-wide grant.
- **Proposed Remediation SQL (Requires Approval)**:
  ```sql
  GRANT USAGE ON SEQUENCE
      wi_pub.published_snapshot_snapshot_id_seq,
      wi_pub.refresh_control_refresh_id_seq
  TO wi_pub_svc;
  ```

---

## 3. M04 Lock Security (`wi_audit.processing_lock`)
- **Evidence**: `database/migrations/M04__create_audit_and_locks.sql`, `database/security/03_grants_and_admin_functions.sql`, `database/tests/validate_od12_security.sql`.
- **Findings**:
  - `wi_ingest_svc`, `wi_process_svc`, and `wi_pub_svc` have `SELECT, UPDATE` on `wi_audit.processing_lock` (required for `locked_write_transaction` `FOR SHARE` and lock acquire/renew/release).
  - `wi_admin_op` has **zero** direct table privileges and is the **only** role with `EXECUTE` on `wi_audit.fn_clear_stale_lock(TEXT)`.
  - **No remediation required**; `locked_write_transaction` is fully compatible with `OD-12` grants.

---

## 4. Validation Commands (`workforce_intelligence_scratch` — Not Executed)
```powershell
$pgBin = "C:\Program Files\PostgreSQL\19\bin"
$db    = "workforce_intelligence_scratch"
& "$pgBin\psql.exe" -h 127.0.0.1 -p 5432 -U postgres -W -d $db -c "SELECT indexname FROM pg_indexes WHERE schemaname='wi_process' AND indexname='uq_processing_job_idempotency';"
& "$pgBin\psql.exe" -h 127.0.0.1 -p 5432 -U postgres -W -d $db -c "SELECT has_sequence_privilege('wi_pub_svc','wi_pub.published_snapshot_snapshot_id_seq','USAGE'), has_sequence_privilege('wi_pub_svc','wi_pub.refresh_control_refresh_id_seq','USAGE');"
```

---

## 5. Explicit Approval Requests
1. `[ ]` Approve executing `DB-11` (`uq_processing_job_idempotency`) on `workforce_intelligence_scratch`.
2. `[ ]` Approve granting `USAGE` on `wi_pub.published_snapshot_snapshot_id_seq` and `wi_pub.refresh_control_refresh_id_seq` to `wi_pub_svc`.
