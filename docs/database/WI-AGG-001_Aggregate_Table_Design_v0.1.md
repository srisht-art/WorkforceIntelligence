# WI-AGG-001: M06 Aggregate-Table Design Specification

- **Document ID**: WI-AGG-001
- **Version**: 0.1 – Proposed Draft (No M06 DDL created)
- **Governing Baselines**: `WI-RVC-001 v1.0`, `OD-05`, `OD-06`, `TD-06` (Approved 2026-12-25)
- **Date**: 2026-12-25

All 4 tables reside in `wi_report`, are owned by `wi_db_owner`, include `snapshot_id BIGINT NOT NULL REFERENCES wi_pub.published_snapshot(snapshot_id) ON DELETE RESTRICT`, are **immutable after publication** (`BEFORE UPDATE OR DELETE` trigger once `is_eligible_for_reporting = TRUE`), and store `NULL` for suppressed cells (`T = 10`, `T_income = 10`).

1. **`wi_report.agg_workforce_overview`**:
   - **Unique Key**: `(snapshot_id, department, job_level, gender, age_band)`
   - **Measures**: `headcount BIGINT`, `attrition_yes_count BIGINT`, `attrition_no_count BIGINT`, `attrition_share_pct NUMERIC(5,2)`.
2. **`wi_report.agg_attrition_patterns`**:
   - **Unique Key**: `(snapshot_id, department, job_role, gender, age_band, tenure_band)`
   - **Measures**: `headcount BIGINT`, `attrition_yes_count BIGINT`, `attrition_no_count BIGINT`, `attrition_share_pct NUMERIC(5,2)`.
3. **`wi_report.agg_compensation_performance`**:
   - **Unique Key**: `(snapshot_id, department, job_role, performance_rating)`
   - **Measures**: `eligible_employee_count BIGINT`, `sum_monthly_income NUMERIC(14,2)`, `mean_monthly_income NUMERIC(12,2)`, `median_monthly_income NUMERIC(12,2)`.
4. **`wi_report.agg_tenure_career_development`**:
   - **Unique Key**: `(snapshot_id, department, job_role, tenure_band)`
   - **Measures**: `headcount BIGINT`, `sum_years_at_company BIGINT`, `mean_years_at_company NUMERIC(12,2)`, `sum_years_since_last_promotion BIGINT`, `mean_years_since_last_promotion NUMERIC(12,2)`.
