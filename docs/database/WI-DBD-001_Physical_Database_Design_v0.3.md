# Workforce Intelligence – Physical Database Design Specification

## 1. Document Control

| Field | Details |
|---|---|
| **Document ID** | WI-DBD-001 |
| **Title** | Workforce Intelligence – Physical Database Design Specification |
| **Version** | 0.3 – Final Technical Review Revision |
| **Date** | 20 December 2026 |
| **Previous Versions** | 0.1 (Initial Draft), 0.2 (Technical Review Revision) — both preserved unchanged |
| **Product** | Workforce Intelligence – HR Analytics Platform |
| **Case-Study Organisation** | Nexora Technologies (fictional) |
| **Governing Baselines** | PRD v1.7, FRD v0.8, UI/UX Specification v0.1, TDD v0.1 |
| **Approval Status** | Final Technical Review Draft – Pending Sign-off |
| **Implementation Status** | Not Started (No SQL migrations or database objects created) |

---

## 2. DB-11 through DB-20 Correction Traceability

| Finding ID | Area | Correction Applied in v0.3 |
|---|---|---|
| **DB-11** | Idempotency | Scoped `uq_processing_job_idempotency` on `(idempotency_key) WHERE is_forced_rerun = FALSE AND job_status <> 'FAILED'`; documented failed-job retries and forced reruns. |
| **DB-12** | Duplicate-group concurrency | Documented `wi_audit.processing_lock` serialisation, single-transaction boundary, and `DEFERRABLE INITIALLY DEFERRED` constraint trigger for conflicting groups. |
| **DB-13** | Outcome classification | Added explicit valid-combination matrix for `classification`, `duplicate_group_id`, `employee_number`, `warning_flags`, `quarantine_reason`, and `transformed_payload`. |
| **DB-14** | Publication integrity | Enforced immutable `publication_manifest`, `PASSED` validation/privacy gates for `is_eligible_for_reporting = TRUE`, and eligible-only `active_snapshot_pointer`. |
| **DB-15** | Refresh deletion | Replaced unconditional `ON DELETE RESTRICT` on `refresh_control` with `BEFORE DELETE` trigger blocking deletion only when `refresh_status = 'IN_PROGRESS'`, preserving refresh history. |
| **DB-16** | Canonical duplicate handling | Documented PRD §6.3 rule: first identical record in source-row order → `ACCEPTED_WITH_WARNING`; subsequent copies → `DUPLICATE_IDENTICAL`; conflicting group → all `QUARANTINED`. |
| **DB-17** | Manifest lifecycle | Defined step-by-step snapshot/manifest creation, validation, eligibility, activation, and failure handling. |
| **DB-18** | Reporting security | Clarified `wi_db_owner` ownership, `wi_report_reader` grants, `security_barrier` limitations, and mandatory `wi_report_reader` execution tests (`T-TDD-03`, `T-TDD-04`). |
| **DB-19** | Job lifecycle | Clarified `job_status` (`RUNNING` → `SUCCESS` \| `PARTIAL_SUCCESS` \| `FAILED`) vs. PRD batch outcome, with terminal-state immutability. |
| **DB-20** | Refresh lifecycle | Added conditional timestamp/reason `CHECK`s, valid transitions (`IN_PROGRESS` → `SUCCEEDED` \| `FAILED` \| `ABANDONED`), and stale-refresh recovery. |

---

## 3. Five-Schema Architecture & Data Model

The five-schema architecture (`wi_ingest`, `wi_process`, `wi_pub`, `wi_audit`, `wi_report`) and the ER relationships from v0.2 are preserved.

---

## 4. Processing Job & Idempotency (DB-11, DB-19)

- **`job_status` vs. Batch Outcome**: `wi_process.processing_job.job_status` tracks the execution lifecycle (`RUNNING`, `SUCCESS`, `PARTIAL_SUCCESS`, `FAILED`). Once a job reaches a terminal state (`SUCCESS`, `PARTIAL_SUCCESS`, `FAILED`), it cannot transition back to `RUNNING` (enforced by `BEFORE UPDATE` trigger or transactional logic).
- **Idempotency Uniqueness**:
  ```sql
  -- Proposed partial unique index (not executed):
  -- UNIQUE (idempotency_key) WHERE is_forced_rerun = FALSE AND job_status <> 'FAILED'
  ```
  - Normal runs (`is_forced_rerun = FALSE`) cannot duplicate an active or completed `idempotency_key`.
  - `FAILED` jobs do not block retries of the same `idempotency_key`.
  - Forced reruns (`is_forced_rerun = TRUE`) bypass the uniqueness index and are recorded separately (PRD §6.5, §7.2).

---

## 5. Duplicate-Group Concurrency & Canonical Policy (DB-12, DB-16)

- **Concurrency Assumption**: `wi_audit.processing_lock` (`lock_id = 1`) serialises all ingestion, retry, forced rerun, partial approval, publication, and baseline re-pinning operations (PRD §7.5).
- **Transaction Boundary**: Duplicate-group creation and `processing_outcome` writes for a `processing_job` execute within a single database transaction while holding `processing_lock`. A `DEFERRABLE INITIALLY DEFERRED` constraint trigger verifies that if `duplicate_group.is_conflicting = TRUE`, all member `processing_outcome` rows have `classification = 'QUARANTINED'`.
- **Canonical Duplicate Policy (PRD §6.3)**:
  - **Conflicting `EmployeeNumber` group**: All records in the group are `QUARANTINED`, including otherwise identical copies.
  - **Non-conflicting identical group**: The first identical record in `source_row_number` order is `ACCEPTED_WITH_WARNING`; subsequent identical copies are `DUPLICATE_IDENTICAL`.

---

## 6. Outcome Classification Matrix (DB-13)

| `classification` | `employee_number` | `duplicate_group_id` | `warning_flags` | `quarantine_reason` | `transformed_payload` & `canonical_business_hash` |
|---|---|---|---|---|---|
| `ACCEPTED` | `NOT NULL` | `NULL` | `NULL` | `NULL` | `NOT NULL` |
| `ACCEPTED_WITH_WARNING` | `NOT NULL` | Optional (`NULL` or group ID) | `NOT NULL` | `NULL` | `NOT NULL` |
| `DUPLICATE_IDENTICAL` | `NOT NULL` | `NOT NULL` | Optional | `NULL` | `NOT NULL` |
| `QUARANTINED` | Nullable | Optional | Optional | `NOT NULL` | `NULL` |

Enforced declaratively via `CHECK` constraints on `wi_process.processing_outcome`.

---

## 7. Publication, Manifest & Refresh Lifecycle (DB-14, DB-15, DB-17, DB-20)

- **Manifest Lifecycle (DB-17)**:
  1. Create `wi_pub.published_snapshot` with `is_eligible_for_reporting = FALSE`.
  2. Create `wi_pub.publication_manifest` (`REVOKE UPDATE, DELETE` + `BEFORE UPDATE OR DELETE` immutability trigger).
  3. Run data-quality and privacy validation; record `validation_outcome` and `privacy_validation_outcome`.
  4. **Activation Gate**: `is_eligible_for_reporting` may be set to `TRUE` only when both outcomes are `'PASSED'`.
  5. **Pointer Flip**: `wi_pub.active_snapshot_pointer` may only reference a `published_snapshot` with `is_eligible_for_reporting = TRUE` (enforced via trigger/transactional logic; exact transaction strategy remains open under `TD-04`).
  6. **Failure Handling**: On any validation or commit failure, `is_eligible_for_reporting` remains `FALSE` and `active_snapshot_pointer` is unchanged.
- **Refresh Lifecycle (DB-20)**:
  - `refresh_status`: `IN_PROGRESS` → `SUCCEEDED` | `FAILED` | `ABANDONED`.
  - Conditional `CHECK`:
    - `IN_PROGRESS`: `completed_at IS NULL AND abandoned_reason IS NULL`
    - `SUCCEEDED` / `FAILED`: `completed_at IS NOT NULL AND completed_at >= started_at AND abandoned_reason IS NULL`
    - `ABANDONED`: `completed_at IS NOT NULL AND completed_at >= started_at AND abandoned_reason IS NOT NULL`
  - **Stale-Refresh Recovery**: Refreshes exceeding the deployment timeout (`TD-05`) are transitioned to `ABANDONED` with `abandoned_reason` and `completed_at = now()`.
- **Refresh Deletion Protection (DB-15)**:
  - `wi_pub.active_snapshot_pointer` uses `ON DELETE RESTRICT`.
  - `wi_pub.published_snapshot` uses a `BEFORE DELETE` trigger that blocks deletion **only** if `refresh_control` has `refresh_status = 'IN_PROGRESS'` for that `snapshot_id`. Completed/abandoned refresh history is preserved per `OD-16`.

---

## 8. Reporting Security (DB-18)

- All objects are owned by `wi_db_owner` (non-login).
- `wi_report_reader` receives `USAGE` on `wi_report` and `SELECT` on approved views only, with `REVOKE ALL FROM PUBLIC` and `ALTER DEFAULT PRIVILEGES` blocking access to `wi_ingest`, `wi_process`, `wi_pub`, and `wi_audit`.
- `security_barrier = true` on `wi_report` views prevents leaky-operator pushdown, but is **not** a substitute for object-level permissions (TDD §X.X.4).
- Security tests (`T-TDD-03`, `T-TDD-04`) must be executed directly as `wi_report_reader`.

---

## 9. Updated Technical Issue Register & Migration Readiness

All open decisions (`OD-01`–`OD-06`, `OD-12`–`OD-14`, `OD-16`, `TD-04`, `TD-05`, `TD-06`) remain **Unresolved**.

| Issue ID | Severity | Description | Migration / Release Impact |
|---|---|---|---|
| **DI-01** | Critical | `WI-RVC-001` (Reporting-View Contracts) not yet created | Blocks `M06` (Reporting Views) |
| **DI-02** | High | `TD-04` (Publication transaction strategy) undecided | Affects `M05` activation transaction |
| **DI-03** | High | `TD-05` (Power BI refresh orchestration) undecided | Affects `refresh_control` timeout & pinning |
| **DI-04** | High | `OD-16` (Retention & deletion schedule) undecided | Release blocker; affects deletion jobs |
| **DI-05** | Medium | `OD-12` (Final role names & governance) undecided | Affects `M01` role naming |

### Migration Readiness Statement
- **Ready to Proceed (after `OD-12` role-name confirmation)**: `M01` (Schemas & Roles), `M02` (Ingestion), `M03` (Processing), `M04` (Audit & Locks), and `M05` (Publication & Snapshots, with `TD-04`/`TD-05` governing application-level orchestration).
- **Blocked**: `M06` (Reporting Views) remains **blocked** until `WI-RVC-001` (Reporting-View Contracts) and `OD-05`/`OD-06` are resolved.
