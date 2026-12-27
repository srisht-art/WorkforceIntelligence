# WI-RVC-001: Reporting-View Contracts Specification

- **Document ID**: WI-RVC-001
- **Version**: 1.0 – Complete Pre-Approval Baseline
- **Previous Versions**: 0.1–0.9 (preserved unchanged)
- **Status**: **Proposed — Pending Project Owner Approval (M06 remains BLOCKED)**
- **Governing Baselines**: `PRD v1.7`, `FRD v0.8`, `UI/UX v0.1`, `TDD v0.1`, `M01`–`M05`
- **Date**: 2026-12-25

---

## 1. Decision Register Alignment
- **TD-05 (Orchestrated `snapshot_id` Refresh)**: **APPROVED (2026-12-22)** — preserved.
- **OD-13 (PostgreSQL 19 Local Dev)**: **APPROVED (2026-12-22)** — Power BI capacity/service-principal hosting assumptions remain **OPEN**.
- **OD-05 (Age Bands)**, **OD-06 (Suppression Thresholds & Policy)**, **TD-06 (Hybrid Reporting Architecture)**: **PENDING** (block `M06`).

---

## 2. Complete Orchestration Recovery (`TD-05`)
`M05` `refresh_control` (`IN_PROGRESS`, `SUCCEEDED`, `FAILED`, `ABANDONED`) is unmodified. The `IN_PROGRESS` hold (`uq_refresh_one_in_progress_per_model`) is **never** released while the original refresh could still be active:
- **Zero Power BI History Matches**: Keep `IN_PROGRESS` hold; retry history query with backoff; escalate to operator if still 0 matches after bounded retries.
- **Multiple Matches**: Keep `IN_PROGRESS` hold; do not guess; escalate to operator to inspect Power BI request IDs.
- **External Refreshes (Bypass)**: Disabled in Power BI service; if detected in history, log audit event and keep `IN_PROGRESS` hold until external refresh reaches terminal state.
- **Lost API Response / Duplicate Initiation**: Reconcile `pbi_refresh_request_id` from Power BI history before any retry; `uq_refresh_one_in_progress_per_model` (`23505`) prevents duplicate initiation.
- **Confirmed Power BI Success, PostgreSQL Unavailable**: Retry `UPDATE wi_pub.refresh_control` with exponential backoff; on orchestrator restart, reconcile `IN_PROGRESS` rows before starting new work.
- **Operator Resolution**: Only after confirming no active Power BI refresh is running may an operator transition `refresh_control` to `ABANDONED` with `abandoned_reason`.

---

## 3. Complementary Suppression (`OD-06` Pending)
- **Canonical Cell Identity**: `(view_name, snapshot_id, dimension_tuple)`.
- **Equations & Tie-Breaking**: Linear sum equations `Total = Sum(Cells)` across all 4 views, overlapping dimensions, and repeated filter slices. Primary pass suppresses `0 < count < T` (`T = 10`, `T_income = 10` provisional) to `NULL`. Iterative pass suppresses the next-smallest non-zero cell (tie-breaker: lexicographical `dimension_tuple`) whenever an equation has 1 `SUPPRESSED` term, re-evaluating all affected equations.
- **Zero-Count & Non-Additive Protection**: Zero-count cells (`0`) are not small-count cells unless required for complementary suppression. Percentages, means, medians, and denominators are `NULL` whenever their underlying count is `SUPPRESSED`.
- **Fail-Closed**: Any unresolved reconstruction sets `privacy_validation_outcome = 'FAILED'` (no privacy guarantee claimed until `T-PRIV-01`–`T-PRIV-07` pass).

---

## 4. Complete Reporting Contracts (`M06` Proposed)
Existing verified sources: `wi_pub.published_snapshot` (`is_eligible_for_reporting = TRUE`), `wi_process.processing_job`, `wi_process.processing_outcome` (`ACCEPTED`, `ACCEPTED_WITH_WARNING`; `uq_outcome_accepted_emp_per_job`; missing/invalid `Attrition` quarantined). Proposed `M06` objects: `wi_report` aggregate tables + thin `wi_report` views. *(JSONB key names in `transformed_payload` remain `UNRESOLVED` until Python ingestion is implemented.)*

| View (`wi_report`) | Grain | Dimensions | Measures (`BIGINT` counts, `NUMERIC` metrics) & Rollup |
|---|---|---|---|
| `vw_workforce_overview` | `(snapshot_id, department, job_level, gender, age_band)` | `snapshot_id`, `department`, `job_level` *(Page 1 slicers)*, `gender`, `age_band` *(OD-05)* | `headcount`, `attrition_yes_count`, `attrition_no_count` (additive), `attrition_share_pct` (recalculated) |
| `vw_attrition_patterns` | `(snapshot_id, department, job_role, gender, age_band, tenure_band)` | `snapshot_id`, `department`, `job_role`, `gender`, `age_band`, `tenure_band` (`T1`–`T4`) | `headcount`, `attrition_yes_count`, `attrition_no_count`, `attrition_share_pct` (denominator independent of `Attrition` filter) |
| `vw_compensation_performance` | `(snapshot_id, department, job_role, performance_rating)` | `snapshot_id`, `department`, `job_role`, `performance_rating` | `eligible_employee_count` *(non-null `MonthlyIncome`)*, `mean_monthly_income` (`sum`/`count`), `median_monthly_income` (exact grain only) |
| `vw_tenure_career_development` | `(snapshot_id, department, job_role, tenure_band)` | `snapshot_id`, `department`, `job_role`, `tenure_band` (`T1`–`T4`) | `headcount`, `mean_years_at_company` (`sum`/`count`), `mean_years_since_last_promotion` (`sum`/`count`) |
