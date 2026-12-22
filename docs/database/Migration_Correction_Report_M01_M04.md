# Migration Correction Report: M01–M04

## 1. Disposition of Audit Findings (AUD-01 through AUD-07)

| ID | Severity | Disposition | Summary of Action |
|---|---|---|---|
| **AUD-01** | High | **Corrected** | Added `chk_outcome_dup_group_requires_emp` (`duplicate_group_id IS NULL OR employee_number IS NOT NULL`) in `M03` to close the `MATCH SIMPLE` composite-FK NULL bypass. |
| **AUD-02** | High | **Corrected** | Added companion `DEFERRABLE INITIALLY DEFERRED` constraint trigger `trg_duplicate_group_conflicting_quarantined` on `wi_process.duplicate_group` (`AFTER UPDATE OF is_conflicting`) in `M03`. |
| **AUD-03** | High | **Corrected** | Seeded singleton row `(lock_id = 1, is_locked = FALSE)` in `M04` with `ON CONFLICT (lock_id) DO NOTHING`. |
| **AUD-04** | Medium | **Corrected** | Added `DROP TRIGGER IF EXISTS` before every `CREATE TRIGGER` / `CREATE CONSTRAINT TRIGGER` in `M03` and `M04`. |
| **AUD-05** | Medium | **Corrected** | Added `chk_outcome_accepted_no_dup_group` (`classification <> 'ACCEPTED' OR duplicate_group_id IS NULL`) in `M03`. |
| **AUD-06** | Medium | **Corrected** | Replaced comment-only tests in `database/tests/validate_m01_m04.sql` with executable `DO $$` positive/negative assertion blocks and added a multi-session concurrency plan to `Migration_Implementation_Notes.md`. |
| **AUD-07** | Low | **Documented** | Minimum PostgreSQL version requirement (PostgreSQL 14+ / 15+ for `M06`) remains an open deployment item under `OD-13`. |

---

## 2. Modified Files
- [M03__create_processing_tables.sql](file:///c:/Workforce%20Intelligence/database/migrations/M03__create_processing_tables.sql)
- [M04__create_audit_and_locks.sql](file:///c:/Workforce%20Intelligence/database/migrations/M04__create_audit_and_locks.sql)
- [validate_m01_m04.sql](file:///c:/Workforce%20Intelligence/database/tests/validate_m01_m04.sql)
- [Migration_Implementation_Notes.md](file:///c:/Workforce%20Intelligence/docs/database/Migration_Implementation_Notes.md)

---

## 3. Remaining Limitations & Open Decisions
- `OD-12` (role names/governance) remains isolated in `database/pending/M01_roles_pending.sql`.
- `DB-11` (idempotency key scope) remains isolated in `database/pending/M03_idempotency_index_pending.sql`.
- `OD-13` (target PostgreSQL version) is not yet formally pinned.

---

## 4. Updated Migration Readiness Assessment
- **Status**: **APPROVED WITH CONDITIONS** — `M01`–`M04` are technically sound for controlled execution in a non-production/dev PostgreSQL instance, subject to `OD-12` and `DB-11` remaining pending and multi-session concurrency tests being executed once PostgreSQL is available.
