# WI-PY-001: Python Orchestration Architecture Proposal (Final P1 Baseline)

- **Document ID**: WI-PY-001
- **Version**: 1.1 – Final Review Corrections
- **Previous Versions**: 0.1–1.0 (preserved unchanged)
- **Status**: **APPROVED P1 (2026-12-25)** — Architecture approved for `P1` implementation; no Python code written yet.
- **Governing Baselines**: `PRD v1.7`, `FRD v0.8`, `TDD v0.1`, `WI-DBD-001 v0.3`, `WI-RVC-001 v1.0`, `WI-TDC-001 v0.1`, `WI-AGG-001 v0.1`, `WI-PUB-001 v0.1`, `M01`–`M06`
- **Date**: 2026-12-25

---

## 1. Correction 1 — `T-PRIV-05` Reproducible Synthetic Fixtures

### Fixture A: Primary Suppression (`eligible_employee_count = 8 < 10`)
10 synthetic records in `R&D / Research Scientist / PerformanceRating = 3`:
- `R01`: `R&D`, `Research Scientist`, `3`, `NULL`
- `R02`: `R&D`, `Research Scientist`, `3`, `NULL`
- `R03`–`R10` (8 records): `R&D`, `Research Scientist`, `3`, `5000.00`

- **Unsuppressed Calculations**: `headcount = 10`, `eligible_employee_count = 8`, `sum_monthly_income = 40000.00`, `mean_monthly_income = 5000.00`, `median_monthly_income = 5000.00`.
- **Expected Suppressed Outputs**: `eligible_employee_count = NULL`, `mean_monthly_income = NULL`, `median_monthly_income = NULL`.
- **Assertions**: Assert all 3 (`eligible_employee_count`, `mean_monthly_income`, `median_monthly_income`) are `NULL` (never `0`).

### Fixture B: Complementary Suppression (`eligible_employee_count = 12 >= 10`)
- Department `Sales` total `eligible_employee_count = 20`:
  - `Sales / Sales Executive / Rating=3`: `eligible_employee_count = 12`, `mean = 6000.00`, `median = 5900.00`.
  - `Sales / Sales Representative / Rating=3`: `eligible_employee_count = 8`, `mean = 3000.00`, `median = 2900.00`.
- **Expected Suppressed Outputs**: `Sales Representative` (`8 < 10`) is primary-suppressed (`count/mean/median = NULL`); `Sales Executive` (`12 >= 10`) is **complementary-suppressed** (`eligible_employee_count = NULL`, `mean_monthly_income = NULL`, `median_monthly_income = NULL`) so `20 - 12` cannot reveal `8`.

---

## 2. Correction 2 — Safe Lock-Release Recovery (`M04` & `fn_clear_stale_lock`)
For every recovery path that releases `wi_audit.processing_lock` (`lock_id = 1`):
1. **Fresh Connection**: Open a fresh connection to the authoritative database and reconcile `published_snapshot`, `publication_manifest`, `active_snapshot_pointer`, and `processing_job`.
2. **Owner & Identity Verification**: Verify `locked_by = :actor` (never clear another worker's valid lock).
3. **Active-Session Check**: Query `pg_stat_activity WHERE application_name = '<locked_by>'` to confirm the previous worker's database session/transaction is no longer active.
4. **Release / Stale Clearance**:
   - Own worker release: `UPDATE wi_audit.processing_lock SET is_locked = FALSE, locked_by = NULL, operation_type = NULL, locked_at = NULL, expires_at = NULL WHERE lock_id = 1 AND is_locked = TRUE AND locked_by = :actor;` asserting `ROW_COUNT = 1`.
   - Stale recovery (after `expires_at <= clock_timestamp()`): `wi_admin_op` calls `wi_audit.fn_clear_stale_lock(p_reason)` (`SELECT ... FOR UPDATE`, `ROW_COUNT = 1`, atomic `audit_log` insert).
5. **Post-Release Verification**: Verify `is_locked = FALSE` before allowing another worker to acquire `lock_id = 1`.

---

## 3. Recommendation
**APPROVE P1** *(No Python code was written, no SQL was executed, and no database or Git state was modified.)*
