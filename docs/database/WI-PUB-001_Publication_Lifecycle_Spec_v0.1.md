# WI-PUB-001: M06 Publication Lifecycle Specification

- **Document ID**: WI-PUB-001
- **Version**: 0.1 – Proposed Draft
- **Governing Baselines**: `TD-04`, `OD-06`, `TD-06`, `M05__create_publication_control.sql`
- **Date**: 2026-12-25

## 1. Atomic Publication Sequence
1. **Stage 1 (Python)**: Compute aggregates, run iterative complementary suppression (`T = 10`, `T_income = 10`), and run `T-PRIV-01`–`T-PRIV-07`.
2. **Stage 2 (Single ACID Transaction as `wi_pub_svc`)**:
   - Acquire `wi_audit.processing_lock` (`lock_id = 1`).
   - Insert `wi_pub.published_snapshot` (`is_eligible_for_reporting = FALSE`) and `wi_pub.publication_manifest`.
   - Insert prepared rows into the 4 `wi_report.agg_*` tables for `snapshot_id`.
   - Set `is_eligible_for_reporting = TRUE` (enforced by `M05` `fn_guard_published_snapshot()` requiring `PASSED`/`PASSED`), update `wi_pub.active_snapshot_pointer`, release lock, and `COMMIT`.
   - **Rollback & Retries**: Any failure rolls back all 4 `agg_*` tables and `published_snapshot`; retries for an already-published `job_id` recognise the existing `snapshot_id` without duplicating rows.
   - **Immutability**: `BEFORE UPDATE OR DELETE` trigger on `wi_report.agg_*` blocks mutation once `published_snapshot.is_eligible_for_reporting = TRUE`.
   - **Grant Model**: `wi_pub_svc` receives `SELECT, INSERT` on `wi_report.agg_*` (no `UPDATE`/`DELETE` needed).
