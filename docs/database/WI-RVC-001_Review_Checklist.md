# WI-RVC-001 Review Checklist & M06 Structured Test Specifications (v1.0)

## Verified M01–M05 Evidence
- [x] `M01`–`M05` applied and validated on `workforce_intelligence_scratch` (`validate_m01_m04.sql`, `validate_od12_security.sql`, `validate_m05.sql`, `validate_m05_behavior.sql`, `test_m05_concurrency.ps1` [`23505`], `validate_m05_catalog_security.sql`).

## Project Owner Decisions (Approved 2026-12-25)
- [x] **OD-05**: **APPROVED (2026-12-25)** — Age bands `A1`–`A5` (`18–24`, `25–34`, `35–44`, `45–54`, `55–60`).
- [x] **OD-06**: **APPROVED (2026-12-25)** — `T = 10`, `T_income = 10`, iterative complementary suppression, `NULL` outputs, fail-closed publication; `T-PRIV-01`–`T-PRIV-07` mandatory release tests.
- [x] **TD-06**: **APPROVED (2026-12-25)** — Hybrid architecture (`wi_report` aggregate tables populated by `wi_pub_svc`, thin views owned by `wi_db_owner`, restricted `wi_report_reader`, Power BI Import mode).
- [x] **Design Docs Created**: `WI-TDC-001 v0.1`, `WI-AGG-001 v0.1`, `WI-PUB-001 v0.1`, `M06_Behavioral_Test_Plan.md`.
- [x] **M06 Applied & Structurally Validated**: `M06__create_reporting_layer.sql` + `validate_m06.sql` passed on `workforce_intelligence_scratch`.
- [x] **M06 Behavioral Validation (`validate_m06_behavior.sql`)**: `M06-BEH-01`–`M06-BEH-07` **PASSED**.
- [x] **M06 Two-Session Concurrency (`scripts\test_m06_concurrency.ps1`)**: **PASSED** (`2026-12-25`, clone `wi_m06_conc_20261225_032907` removed, `is_eligible_for_reporting = TRUE`, count = `1`).
- [ ] **Python Orchestration & `T-PRIV-01`–`T-PRIV-07` Privacy Validation**: Outstanding.

---

## Proposed Future M06 Executable Test Specifications (Not Executed)

| Test ID & Objective | Preconditions & Setup | Action / Simulated Failure | Expected DB / API Result | Pass Criterion | Fail Criterion | Cleanup / Rollback |
|---|---|---|---|---|---|---|
| **M06-T01**: Refresh initiation failure | Eligible snapshot + `refresh_control` `IN_PROGRESS` | Simulate Power BI refresh API failure | `refresh_control = 'FAILED'`, `completed_at` set; prior model intact | Status is `FAILED` & prior model preserved | Status remains `IN_PROGRESS` or model corrupted | `ROLLBACK` / delete test fixture |
| **M06-T02**: Lost API response & request-ID recovery | `IN_PROGRESS` row with `pbi_refresh_request_id = NULL` | Simulate lost HTTP response; query Power BI history | `pbi_refresh_request_id` recovered & polling resumes | Request ID persisted & polling continues | Duplicate refresh started or ID stays `NULL` | `ROLLBACK` |
| **M06-T03**: Unknown outcome hold & 2nd-refresh block | `IN_PROGRESS` row; Power BI API unavailable | Attempt to start a 2nd refresh for same `semantic_model_id` | 1st row stays `IN_PROGRESS`; 2nd rejected (`SQLSTATE 23505`) | 2nd refresh blocked with `23505` | 2nd refresh starts or 1st marked `ABANDONED` | `ROLLBACK` |
| **M06-T04**: PG persistence failure | Power BI refresh `SUCCEEDED`; PG unavailable | Simulate PG connection drop, then restore | Bounded retry updates `refresh_control = 'SUCCEEDED'` | Final DB status is `SUCCEEDED` | Status stuck `IN_PROGRESS` after recovery | `ROLLBACK` |
| **M06-T05**: Orchestrator restart recovery | `IN_PROGRESS` row exists in `refresh_control` | Restart orchestrator | Reconciles Power BI state before any new refresh | Reconciled to terminal state before new run | Starts new refresh without reconciling | `ROLLBACK` |
| **M06-T06**: Publication privacy gate | Manifest with `privacy_validation_outcome = 'FAILED'` | `UPDATE published_snapshot SET is_eligible_for_reporting = TRUE` | Trigger raises exception; `is_eligible_for_reporting = FALSE` | Exception raised; snapshot stays ineligible | Snapshot becomes `TRUE` | `ROLLBACK` |
| **M06-T07**: Duplicate & join cardinality | Batch with `ACCEPTED`, `DUPLICATE_IDENTICAL`, `QUARANTINED` | Query `wi_report` views for `snapshot_id` | 1:1 `job_id ↔ snapshot_id`; only `ACCEPTED`/`ACCEPTED_WITH_WARNING` counted | Counts match unique accepted `EmployeeNumber`s | Duplicates or quarantined rows counted | `ROLLBACK` |
| **M06-T08**: Missing/invalid `Attrition` | Outcome with missing/invalid `Attrition` quarantined | Query `vw_workforce_overview` & `vw_attrition_patterns` | Quarantined row excluded; `headcount = yes + no` | `headcount = yes + no` holds | Missing `Attrition` counted as `'No'` | `ROLLBACK` |
| **M06-T09**: Weighted mean & exact median | 2 departments with unequal sizes & `MonthlyIncome` | Roll up to total/subtotal grain | Mean uses `sum`/`count`; median computed at exact grain | Matches exact SQL `sum/count` & `percentile_cont(0.5)` | Unweighted average of means/medians | `ROLLBACK` |
| **M06-T10**: Cross-view & repeated-query reconstruction | Dataset triggering `0 < count < T` across overlapping views | Query overlapping views & repeated slicer/filter combinations | Complementary suppression sets reconstructible cells to `NULL` | No suppressed value derivable by subtraction | Any suppressed cell or `MonthlyIncome` unit derivable | `ROLLBACK` |
| **M06-T11**: Zero-count vs. small-count | Group with `0` rows and group with `1 <= count < T` | Query `wi_report` views | `0` stays `0` (unless needed for comp. suppression); `1..T-1` is `NULL` | Small-count cells are `NULL`, never `0` | `NULL` replaced by `0` | `ROLLBACK` |
| **M06-T12**: Reader security & schema/table denial | `wi_report_reader` role | Attempt `SELECT` on `wi_report` views vs. `wi_ingest`, `wi_process`, `wi_pub`, `wi_audit` | `wi_report` views succeed; all 4 private schemas & tables denied (`42501`) | Views allowed; all private schemas/tables denied | Any private schema/table readable | `ROLLBACK` |
