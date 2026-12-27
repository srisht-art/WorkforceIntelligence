# Workforce Intelligence — TD-04 & TD-05 Design Review Addendum

- **Document ID**: WI-DBD-001-TD04-TD05
- **Status**: **APPROVED (2026-12-22)** — `TD-04` (Two-stage preparation and single ACID publication transaction) and `TD-05` (Orchestrated snapshot-parameter Power BI refresh)
- **Implementation Status**: `M05` implementation **NOT STARTED**; Power BI capacity, licensing, service-principal, and deployment assumptions remain **OPEN**.
- **Governing Baselines**: `PRD v1.7`, `FRD v0.8`, `TDD v0.1 (§10.X, §13.X)`, `WI-DBD-001 v0.3`
- **Date**: 2026-12-22

---

## 1. TD-04 — Publication Transaction Strategy

### Decision Statement
Define the exact PostgreSQL transaction boundary, concurrency control, and failure/rollback behaviour for publishing a `published_snapshot`, its `publication_manifest`, and updating `active_snapshot_pointer`.

### Recommended Architecture: Two-Stage Preparation + Single ACID Final Publication Transaction
1. **Stage 1 — Aggregate Preparation & Validation (Pre-Publication)**:
   - Aggregates are computed and validated (data-quality + privacy suppression) from immutable `wi_process.processing_outcome` data *before* the final publication transaction opens.
   - Prepared aggregates are written only inside the final transaction (or staged privately) and remain invisible to `wi_report` until `published_snapshot.is_eligible_for_reporting = TRUE` and `active_snapshot_pointer` is updated.
2. **Stage 2 — Final Atomic Publication Transaction**:
   - **Atomic Lock Acquisition**: Inside the final ACID transaction, acquire `wi_audit.processing_lock` (`lock_id = 1`) via `UPDATE wi_audit.processing_lock SET is_locked = TRUE, ... WHERE lock_id = 1 AND is_locked = FALSE RETURNING lock_id;` (or `SELECT ... FOR UPDATE` on `lock_id = 1` for database row locking).
     - *Row Locking vs. Logical Flag*: PostgreSQL `FOR UPDATE` / `UPDATE` row locks serialise concurrent transactions for the duration of the transaction, whereas `is_locked` is a logical application-visible flag that persists across transactions until explicitly released. Both are held/released cleanly at transaction completion.
   - **Unique Publication Constraints**:
     - `UNIQUE (job_id)` on `wi_pub.published_snapshot` (one publication per eligible processing job).
     - `UNIQUE (snapshot_id)` on `wi_pub.publication_manifest` (1:1 manifest per snapshot).
     - **Idempotent Retry**: If a retry detects an existing `published_snapshot` for `job_id`, it returns/recognises the existing publication rather than creating a duplicate.
   - **Atomic Commit**: Insert `published_snapshot` (`is_eligible_for_reporting = FALSE`), insert `publication_manifest` (`PASSED` / `PASSED`), attach prepared aggregates, set `is_eligible_for_reporting = TRUE`, update `active_snapshot_pointer`, release `processing_lock`, and insert `audit_log`.
   - **Rollback**: Any failure rolls back the entire transaction, preserving the previous `active_snapshot_pointer` and leaving zero partially visible snapshots.

### Required Acceptance Tests
- `T-TDD-01`, `T-TDD-02`, `T-TDD-09`, `T-TDD-10`
- **Rollback test**: Simulate failure mid-transaction; verify `active_snapshot_pointer` is unchanged and no partial snapshot is visible.
- **Duplicate retry test**: Retry publication for an already-published `job_id`; verify existing `snapshot_id` is returned without duplicate rows.
- **Concurrent publication test**: Two concurrent publication transactions; verify `processing_lock` serialises/rejects the second.

---

## 2. TD-05 — Power BI Refresh Orchestration & Snapshot Pinning

### Decision Statement
Define how a Power BI Import refresh pins one immutable `snapshot_id` across all reporting queries, enforces single-flight execution per semantic model, reconciles refresh state, and preserves the prior model on failure.

### Recommended Architecture: Atomic Single-Flight `refresh_control` + Orchestrated `snapshot_id` Parameter
1. **Atomic Single-Flight Claiming**:
   - Replace check-then-insert with a partial unique index on `wi_pub.refresh_control (semantic_model_id) WHERE refresh_status = 'IN_PROGRESS'` (or `INSERT ... ON CONFLICT DO NOTHING RETURNING refresh_id`).
   - Only one `IN_PROGRESS` refresh per semantic model is permitted at a time.
2. **Pin & Persist Request ID**:
   - Read `active_snapshot_pointer.active_snapshot_id`, claim the single-flight `refresh_control` row (`IN_PROGRESS`, `snapshot_id`, `started_at`), update the Power BI `snapshot_id` parameter, trigger the refresh, and persist `pbi_refresh_request_id`.
3. **Transactional Refresh & Bypass Prevention**:
   - Require **transactional enhanced refresh** (`commitMode: transactional`) where supported by Power BI REST API.
   - Scheduled/manual Power BI refreshes that bypass the orchestrator must be disabled in the Power BI service (or detected via `refresh_control` mismatch / `snapshot_id` audit).
4. **Reconciliation Before Recovery (No Blind Timeout Abandonment)**:
   - **Never** mark a refresh `ABANDONED` or release its single-flight lock solely because an orchestrator timeout elapsed.
   - Before allowing another parameter update or refresh, the orchestrator must **reconcile the actual Power BI refresh state** via the Power BI REST API (`pbi_refresh_request_id`) and record the true terminal outcome (`SUCCEEDED`, `FAILED`, or `ABANDONED` with `abandoned_reason` only after confirming no active Power BI refresh is running).
5. **Failure Preservation**:
   - Power BI Import mode retains the last successful semantic model if a refresh fails.

### Confirmed Capabilities vs. Unresolved Deployment Assumptions
- **Confirmed**: `TDD v0.1 §10.X.4–10.X.6` and `§13.X.1` require `snapshot_id` pinning and `refresh_control` tracking.
- **Shared-Capacity Limitations & Unresolved Assumptions**: Power BI Shared capacity has daily refresh limits and may not support enhanced transactional refresh REST APIs (`commitMode: transactional`). Licensing tier (Pro vs. Premium/Fabric), service-principal permissions, and REST API capabilities remain **unresolved under `OD-13` / deployment design**.

### Required Acceptance Tests
- **Concurrent refreshes**: Second refresh attempt while `IN_PROGRESS` is rejected by the partial unique index.
- **Stale refresh recovery**: Orchestrator timeout triggers Power BI REST API reconciliation before marking `ABANDONED`.
- **Snapshot consistency**: All imported tables match the pinned `snapshot_id` (`T-TDD-01`, `T-TDD-02`).
- **Failed refresh preservation**: Failed refresh marks `refresh_control = 'FAILED'` while Power BI retains the prior model (`T-TDD-09`).

---

## 3. M05 Prerequisites
1. User approval of **TD-04** and **TD-05** recommendations.
2. Closure of **OD-12**'s 7 implementation conditions.
