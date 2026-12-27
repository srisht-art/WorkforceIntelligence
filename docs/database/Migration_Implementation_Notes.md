# Migration Implementation Notes (M01–M04)

## 1. Status
- **Migrations Prepared**: `M01`–`M04` (SQL files written; **not executed**; no live database connection).
- **Validation Scripts**: `database/tests/validate_m01_m04.sql` (**written only; not executed**).

## 2. Lock Protocol & Concurrency (PRD §7.5, DB-12, AUD-12)
- `wi_audit.processing_lock` (`lock_id = 1`) serialises ingestion, retry, forced rerun, partial approval, publication, and baseline re-pinning.
- **Acquire**: `UPDATE wi_audit.processing_lock SET is_locked = TRUE, locked_by = :actor, operation_type = :op, locked_at = now(), expires_at = :exp WHERE lock_id = 1 AND is_locked = FALSE RETURNING lock_id;`
- **Busy detection**: If 0 rows are returned, another operation holds the lock; the caller must reject and log the conflict.
- **Release**: `UPDATE wi_audit.processing_lock SET is_locked = FALSE, locked_by = NULL, operation_type = NULL, locked_at = NULL, expires_at = NULL WHERE lock_id = 1;`
- **Stale recovery**: Authorised owner clears with `cleared_by` and `stale_clear_reason`.
- *Note*: Serialisation depends on application compliance acquiring `processing_lock` before starting work.

## 3. Canonical Duplicate Policy (PRD §6.3, AUD-10)
- Canonical selection (first identical record in `source_row_number` order → `ACCEPTED_WITH_WARNING`; subsequent copies → `DUPLICATE_IDENTICAL`) is **application-level transactional logic** executed while holding `processing_lock`, supported by `uq_source_record_batch_row`, `uq_outcome_accepted_emp_per_job`, and `chk_outcome_duplicate_group_required`.

## 3. Multi-Session Concurrency Validation Plan
Single-session SQL scripts cannot prove concurrency safety. Before production execution, run the following 2-session `psql` tests:
1. **Processing Lock Contention**: Session A runs `BEGIN; UPDATE wi_audit.processing_lock SET is_locked = TRUE, locked_by = 'A', operation_type = 'INGEST', locked_at = now() WHERE lock_id = 1 AND is_locked = FALSE;`. Session B runs the same `UPDATE` and must block until Session A commits/rolls back, then affect 0 rows if Session A committed.
2. **Duplicate-Group & Conflict-State Ordering**: Session A inserts `duplicate_group(is_conflicting = FALSE)` and `ACCEPTED` outcome; Session B attempts to update `is_conflicting = TRUE` concurrently. With `processing_lock` held, Session B is blocked from starting. Without `processing_lock`, `trg_duplicate_group_conflicting_quarantined` raises an exception at `COMMIT` if non-quarantined outcomes remain.

## 3. Implementation Issue Register

| ID | Area | Status | Impact |
|---|---|---|---|
| **DB-11** | Idempotency key scope | **Approved** (SQL pending) | See `WI-DBD-001_Decision_Addendum_OD12_DB11_OD13.md`; isolated in `database/pending/M03_idempotency_index_pending.sql` |
| **DB-12** | Lock protocol & concurrency | Documented | Application-level lock acquisition + DB `processing_lock` |
| **DB-13** | Duplicate-group invariants | Implemented in `M03` | Composite FK + `DEFERRABLE` constraint trigger |
| **DB-14** | Manifest lifecycle | Deferred to `M05` | Not in M01–M04 scope |
| **DI-02** | `TD-04` publication strategy | Open | Blocks `M05` |
| **DI-03** | `TD-05` refresh orchestration | Open | Blocks `M05` |
| **DI-04** | `OD-16` retention & deletion | Open (Release blocker) | Blocks deletion jobs |
| **DI-05** | `OD-12` role naming & governance | Open | Isolated in `database/pending/M01_roles_pending.sql` |
