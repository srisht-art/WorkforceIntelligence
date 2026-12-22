# Technical Audit Report: PostgreSQL Migrations M01–M04

## 1. Executive Assessment

- **Target Package**: `M01`–`M04` (`database/migrations/`), `database/pending/`, `database/tests/validate_m01_m04.sql`, `docs/database/Migration_Implementation_Notes.md`
- **Governing Baselines**: `WI-DBD-001 v0.3`, `PRD v1.7`, `TDD v0.1`
- **Overall Migration Readiness Decision**: **REVISION REQUIRED**

While the five-schema architecture, composite foreign keys for batch consistency (`DB-01`), classification checks (`DB-05`), and pending isolation (`OD-12`, `DB-11`) are well-structured, **three High-severity defects** (`AUD-01`, `AUD-02`, `AUD-03`) and **three Medium-severity gaps** (`AUD-04`, `AUD-05`, `AUD-06`) must be corrected before controlled execution.

---

## 2. File-by-File Review

| File | Assessment | Key Observations |
|---|---|---|
| `M01__create_schemas.sql` | Sound | Creates all 5 schemas (`wi_ingest`, `wi_process`, `wi_pub`, `wi_audit`, `wi_report`), revokes `PUBLIC`, isolates roles for `OD-12`. |
| `M02__create_ingestion_tables.sql` | Sound | `ingestion_batch` and `source_record` match `WI-DBD-001 v0.3`; SHA-256 regex, `ON DELETE RESTRICT`, and `UNIQUE (source_record_id, batch_id)` are present. |
| `M03__create_processing_tables.sql` | **Needs Revision** | Composite FKs and terminal-state trigger are good, but `fk_outcome_duplicate_group` has a `MATCH SIMPLE` NULL-bypass risk (`AUD-01`), conflicting-group trigger misses `duplicate_group` updates (`AUD-02`), and `CREATE TRIGGER` is not idempotent (`AUD-04`). |
| `M04__create_audit_and_locks.sql` | **Needs Revision** | `audit_log` append-only trigger is sound, but `processing_lock` singleton row (`lock_id = 1`) is never seeded (`AUD-03`). |
| `M01_roles_pending.sql` | Sound | Properly isolated; preserves `OD-12`. |
| `M03_idempotency_index_pending.sql` | Sound | Properly isolated; preserves `DB-11`. |
| `validate_m01_m04.sql` | **Incomplete** | Contains schema/table `SELECT`s only; negative tests are comments rather than executable `DO $$` blocks, and multi-session lock tests are absent (`AUD-06`). |

---

## 3. Audit Findings

### AUD-01 | High | `M03__create_processing_tables.sql` (`processing_outcome.fk_outcome_duplicate_group`)
- **What it is**: `fk_outcome_duplicate_group` is `FOREIGN KEY (duplicate_group_id, job_id, employee_number)` using PostgreSQL's default `MATCH SIMPLE`.
- **Why it matters**: Under `MATCH SIMPLE`, if `duplicate_group_id IS NOT NULL` and `employee_number IS NULL` (possible for `QUARANTINED`), PostgreSQL skips the FK check completely, allowing an invalid `duplicate_group_id` to be inserted.
- **Recommended correction**: Add declarative `CHECK (duplicate_group_id IS NULL OR employee_number IS NOT NULL)` on `wi_process.processing_outcome`.
- **Enforcement**: Declarative (`CHECK`).

### AUD-02 | High | `M03__create_processing_tables.sql` (`trg_outcome_conflicting_group_quarantined`)
- **What it is**: The `DEFERRABLE` constraint trigger only fires `AFTER INSERT OR UPDATE ON wi_process.processing_outcome`.
- **Why it matters**: If `wi_process.duplicate_group.is_conflicting` is updated to `TRUE` after outcomes are inserted, the invariant is not re-checked.
- **Recommended correction**: Add a companion `AFTER UPDATE OF is_conflicting ON wi_process.duplicate_group` constraint trigger (or enforce via transactional application logic).
- **Enforcement**: Trigger / Transactional application logic.

### AUD-03 | High | `M04__create_audit_and_locks.sql` (`wi_audit.processing_lock`)
- **What it is**: `processing_lock` defines `lock_id SMALLINT PRIMARY KEY CHECK (lock_id = 1)` but does not seed the singleton row.
- **Why it matters**: Application lock acquisition (`UPDATE wi_audit.processing_lock SET is_locked = TRUE WHERE lock_id = 1 AND is_locked = FALSE`) will match 0 rows on a fresh database.
- **Recommended correction**: Add `INSERT INTO wi_audit.processing_lock (lock_id, is_locked) VALUES (1, FALSE) ON CONFLICT (lock_id) DO NOTHING;`.
- **Enforcement**: Declarative (`PK` + `CHECK`) + seed DML.

### AUD-04 | Medium | `M03__create_processing_tables.sql` & `M04__create_audit_and_locks.sql` (Triggers)
- **What it is**: Bare `CREATE TRIGGER` statements without `DROP TRIGGER IF EXISTS`.
- **Why it matters**: Rerunning `M03` or `M04` in a non-fresh environment will fail with `trigger already exists`.
- **Recommended correction**: Precede each `CREATE TRIGGER` with `DROP TRIGGER IF EXISTS ... ON ...;`.
- **Enforcement**: Migration DDL safety.

### AUD-05 | Medium | `M03__create_processing_tables.sql` (`processing_outcome` matrix)
- **What it is**: `ACCEPTED` does not explicitly forbid `duplicate_group_id IS NOT NULL`.
- **Why it matters**: Per `WI-DBD-001 v0.3 §6`, `ACCEPTED` records must have `duplicate_group_id IS NULL`.
- **Recommended correction**: Add `CHECK (classification <> 'ACCEPTED' OR duplicate_group_id IS NULL)`.
- **Enforcement**: Declarative (`CHECK`).

### AUD-06 | Medium | `database/tests/validate_m01_m04.sql`
- **What it is**: Negative tests are comments only; no positive tests or multi-session concurrency test plan.
- **Why it matters**: Cannot be executed as an automated validation suite.
- **Recommended correction**: Convert negative/positive tests into executable `DO $$ BEGIN ... EXCEPTION ... END $$;` blocks inside a rolled-back transaction, and document a 2-session `psql` test for `processing_lock`.
- **Enforcement**: Validation suite.

### AUD-07 | Low | Project-wide (PostgreSQL Version)
- **What it is**: Target PostgreSQL version is not specified in PRD v1.7, TDD v0.1, or `WI-DBD-001 v0.3`.
- **Why it matters**: `GENERATED ALWAYS AS IDENTITY` requires PostgreSQL 10+; future `M06` view options (e.g., `security_invoker`) require PostgreSQL 15+.
- **Recommended correction**: Record minimum PostgreSQL version (e.g., PostgreSQL 15+) under `OD-13`.

---

## 4. Pending Fragments & Open Decisions

- **`M01_roles_pending.sql` (`OD-12`)**: Correctly isolated. Final role names and `wi_db_owner` ownership must be resolved before production deployment.
- **`M03_idempotency_index_pending.sql` (`DB-11`)**: Correctly isolated. Global `idempotency_key` uniqueness prevents re-ingesting the exact same file+code+config across batches; batch-scoped uniqueness would allow duplicate batches. Scope must be confirmed against PRD §7.2 before enabling.

---

## 5. Missing Validation Tests

1. Executable positive tests for `M02`–`M04` (valid batch, job, duplicate group, outcomes, lock, audit insert).
2. Executable negative tests (`DO $$` exception assertions) for `AUD-01`, `AUD-05`, `DB-01`, `DB-03`, `DB-19`, and `DB-10`.
3. **Multi-session concurrency test** (2+ `psql` sessions): Session A acquires `processing_lock` (`is_locked = TRUE`); Session B attempts acquisition and receives 0 rows / lock-busy rejection; Session A releases; Session B succeeds.
