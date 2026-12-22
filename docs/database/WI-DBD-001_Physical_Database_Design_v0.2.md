# Workforce Intelligence – Physical Database Design Specification

## 1. Document Control

| Field | Details |
|---|---|
| **Document ID** | WI-DBD-001 |
| **Title** | Workforce Intelligence – Physical Database Design Specification |
| **Version** | 0.2 – Technical Review Revision |
| **Date** | 20 December 2026 |
| **Previous Version** | 0.1 – Initial Proposed Draft (preserved unchanged) |
| **Product** | Workforce Intelligence – HR Analytics Platform |
| **Case-Study Organisation** | Nexora Technologies (fictional) |
| **Governing Baselines** | PRD v1.7 (Final Working Baseline), FRD v0.8 (Rebaselined Working Draft), TDD v0.1 (Initial Technical Design Baseline), UI/UX Specification v0.1 |
| **Approval Status** | Revised Proposed Draft – Pending Technical Review and Approval |
| **Implementation Status** | Not Started (No SQL migrations or database objects created) |

> [!IMPORTANT]
> This document is a **proposed physical database design** translating the logical architecture in PRD v1.7, FRD v0.8, and TDD v0.1. Proposed table names, column names, data types, constraints, and triggers are **not** approved business requirements and remain subject to technical review and resolution of open decisions.

---

## 2. Purpose and Scope

### 2.1 Purpose
This specification defines the revised PostgreSQL physical database design for the Workforce Intelligence – HR Analytics Platform, addressing technical review findings **DB-01 through DB-10** while preserving all unresolved product, privacy, and technical decisions.

### 2.2 Out of Scope
- Finalising reporting-view names, dimensions, measures, or grains (deferred to **WI-RVC-001 – Reporting-View Contracts**).
- Inventing salary bands, age-band approvals (`OD-05`), privacy thresholds (`OD-06`), or retention periods (`OD-16`).
- Creating or executing SQL migration files or connecting to a live PostgreSQL instance.

---

## 3. Source Documents and References

1. **PRD v1.7** – *Product Requirements Document* (Final Working Baseline, 20 December 2026)
2. **FRD v0.8** – *Functional Requirements Document* (`WI-FRD-001`, Rebaselined Working Draft, 20 December 2026)
3. **UI/UX Specification v0.1** – *UI/UX Specification and Wireframes* (`WI-UX-001`, Finalised Design Baseline, 20 December 2026)
4. **TDD v0.1** – *Technical Design Document – Finalisation Updates* (`WI-TDD-001`, Initial Technical Design Baseline, 20 December 2026)
5. **WI-DBD-001 v0.1** – *Physical Database Design Specification* (Initial Proposed Draft)

---

## 4. Change Summary (DB-01 through DB-10)

| Review ID | Finding Addressed | Summary of Correction in v0.2 |
|---|---|---|
| **DB-01** | Batch consistency between jobs and source records | Added `batch_id` to `processing_outcome` with composite FKs to both `processing_job(job_id, batch_id)` and `source_record(source_record_id, batch_id)`. |
| **DB-02** | Duplicate-group integrity & conflicting-group handling | Added composite FK `(duplicate_group_id, job_id, employee_number)` on `processing_outcome`; documented constraint trigger for `is_conflicting = TRUE` → all members `QUARANTINED`. |
| **DB-03** | Accepted outcomes with NULL `employee_number` | Added `CHECK (classification NOT IN ('ACCEPTED', 'ACCEPTED_WITH_WARNING') OR employee_number IS NOT NULL)`. |
| **DB-04** | Idempotency-key uniqueness & forced-rerun behaviour | Added partial unique index on `processing_job(idempotency_key) WHERE is_forced_rerun = FALSE AND batch_status <> 'FAILED'`. |
| **DB-05** | Classification-specific conditional constraints | Added `CHECK` constraints on `processing_outcome` linking `classification` to `quarantine_reason`, `transformed_payload`, `canonical_business_hash`, `warning_flags`, and `duplicate_group_id`. |
| **DB-06** | Publication validation & active-snapshot activation | Documented cross-table trigger/transactional rules requiring `PASSED` validation and privacy outcomes before `is_eligible_for_reporting = TRUE` or pointer activation. |
| **DB-07** | Refresh concurrency, locking, stale recovery, deletion protection | Added stale-recovery columns to `processing_lock` and `refresh_control`; documented `BEFORE DELETE` trigger on `published_snapshot`. |
| **DB-08** | Role permissions, ownership, default privileges, view security | Enforced `wi_db_owner` non-login ownership, `REVOKE ALL FROM PUBLIC`, `ALTER DEFAULT PRIVILEGES`, and `security_barrier` view guidance. |
| **DB-09** | Hash formats & Git commit hash assumptions | Added regex `CHECK` constraints for 64-char hex SHA-256 hashes and 40-char hex SHA-1 Git commit hashes (with assumption note). |
| **DB-10** | Job lifecycle, timestamp consistency, append-only audit | Added `completed_at >= started_at` and status-to-timestamp `CHECK`s; enforced append-only `audit_log` via `REVOKE` + `BEFORE UPDATE OR DELETE` trigger. |

---

## 5. Logical-to-Physical Data Model

The five-schema architecture (`wi_ingest`, `wi_process`, `wi_pub`, `wi_audit`, `wi_report`) is preserved.

```mermaid
erDiagram
    ingestion_batch ||--o{ processing_job : "has attempts"
    ingestion_batch ||--o{ source_record : "contains"
    processing_job ||--o{ duplicate_group : "scopes"
    processing_job ||--o{ processing_outcome : "produces (job_id, batch_id)"
    source_record ||--o{ processing_outcome : "receives (source_record_id, batch_id)"
    duplicate_group ||--o{ processing_outcome : "groups (duplicate_group_id, job_id, employee_number)"
    processing_job ||--o{ published_snapshot : "produces (job_id, batch_id)"
    published_snapshot ||--|| publication_manifest : "documented by"
    published_snapshot ||--o{ reporting_aggregate : "exposes"
    published_snapshot ||--o| active_snapshot_pointer : "pointed to by"
    published_snapshot ||--o{ refresh_control : "pinned by"
```

---

## 6. Physical Entity and Table Specifications

### 6.1 `wi_ingest.ingestion_batch`
- **Purpose**: Tracks each source CSV ingestion attempt, file metadata, and checksum.
- **Data Sensitivity**: Internal / Private metadata. **Retention**: Subject to `OD-16`.

| Column | PostgreSQL Type | Nullable | Key / Constraint |
|---|---|---|---|
| `batch_id` | `BIGINT GENERATED ALWAYS AS IDENTITY` | NO | `PK` |
| `source_filename` | `TEXT` | NO | |
| `source_checksum_sha256` | `CHAR(64)` | NO | `CHECK (source_checksum_sha256 ~ '^[0-9a-f]{64}$')` |
| `file_size_bytes` | `BIGINT` | NO | `CHECK (file_size_bytes >= 0)` |
| `record_count_raw` | `INTEGER` | NO | `CHECK (record_count_raw >= 0)` |
| `ingested_at` | `TIMESTAMPTZ` | NO | `DEFAULT now()` |
| `ingested_by` | `TEXT` | NO | |

### 6.2 `wi_ingest.source_record`
- **Purpose**: Stores raw source rows belonging to an ingestion batch, preserving source-row order and `EmployeeNumber` within the private boundary.
- **Data Sensitivity**: **Confidential / Employee-level**. **Retention**: Subject to `OD-16`.

| Column | PostgreSQL Type | Nullable | Key / Constraint |
|---|---|---|---|
| `source_record_id` | `BIGINT GENERATED ALWAYS AS IDENTITY` | NO | `PK` |
| `batch_id` | `BIGINT` | NO | `FK -> wi_ingest.ingestion_batch(batch_id) ON DELETE RESTRICT` |
| `source_row_number` | `INTEGER` | NO | `CHECK (source_row_number >= 1)` |
| `employee_number` | `TEXT` | YES | Raw identifier (nullable if malformed) |
| `raw_payload` | `JSONB` | NO | Raw row data |
| `row_hash_sha256` | `CHAR(64)` | NO | `CHECK (row_hash_sha256 ~ '^[0-9a-f]{64}$')` |
| **Unique** | | | `UNIQUE (batch_id, source_row_number)`, `UNIQUE (source_record_id, batch_id)` |

### 6.3 `wi_process.processing_job`
- **Purpose**: Tracks each processing execution, idempotency key, Git commit, validation config version, and lifecycle status.
- **Data Sensitivity**: Internal / Private metadata. **Retention**: Subject to `OD-16`.

| Column | PostgreSQL Type | Nullable | Key / Constraint |
|---|---|---|---|
| `job_id` | `BIGINT GENERATED ALWAYS AS IDENTITY` | NO | `PK` |
| `batch_id` | `BIGINT` | NO | `FK -> wi_ingest.ingestion_batch(batch_id) ON DELETE RESTRICT` |
| `git_commit_hash` | `CHAR(40)` | NO | `CHECK (git_commit_hash ~ '^[0-9a-f]{40}$')` *(assumes SHA-1 Git hash)* |
| `validation_config_version` | `TEXT` | NO | |
| `idempotency_key` | `CHAR(64)` | NO | `CHECK (idempotency_key ~ '^[0-9a-f]{64}$')` |
| `is_forced_rerun` | `BOOLEAN` | NO | `DEFAULT FALSE` |
| `batch_status` | `TEXT` | NO | `CHECK (batch_status IN ('RUNNING', 'SUCCESS', 'PARTIAL_SUCCESS', 'FAILED'))` |
| `started_at` | `TIMESTAMPTZ` | NO | `DEFAULT now()` |
| `completed_at` | `TIMESTAMPTZ` | YES | `CHECK (completed_at IS NULL OR completed_at >= started_at)` |
| **Lifecycle Check** | | | `CHECK ((batch_status = 'RUNNING' AND completed_at IS NULL) OR (batch_status IN ('SUCCESS', 'PARTIAL_SUCCESS', 'FAILED') AND completed_at IS NOT NULL))` |
| **Unique** | | | `UNIQUE (job_id, batch_id)` |
| **Partial Unique Index** | | | `ON (idempotency_key) WHERE is_forced_rerun = FALSE AND batch_status <> 'FAILED'` |

### 6.4 `wi_process.duplicate_group`
- **Purpose**: Scopes duplicate `EmployeeNumber` groups to a `Processing Job`, distinguishing identical duplicates from conflicting groups.
- **Data Sensitivity**: **Confidential / Employee-level**. **Retention**: Subject to `OD-16`.

| Column | PostgreSQL Type | Nullable | Key / Constraint |
|---|---|---|---|
| `duplicate_group_id` | `BIGINT GENERATED ALWAYS AS IDENTITY` | NO | `PK` |
| `job_id` | `BIGINT` | NO | `FK -> wi_process.processing_job(job_id) ON DELETE RESTRICT` |
| `employee_number` | `TEXT` | NO | |
| `is_conflicting` | `BOOLEAN` | NO | `TRUE` if any record in group differs |
| **Unique** | | | `UNIQUE (job_id, employee_number)`, `UNIQUE (duplicate_group_id, job_id, employee_number)` |

### 6.5 `wi_process.processing_outcome`
- **Purpose**: Records the mutually exclusive outcome for each `source_record` within a `processing_job`, enforcing batch consistency, duplicate-group consistency, and classification-specific invariants.
- **Data Sensitivity**: **Confidential / Employee-level**. **Retention**: Subject to `OD-16`.

| Column | PostgreSQL Type | Nullable | Key / Constraint |
|---|---|---|---|
| `outcome_id` | `BIGINT GENERATED ALWAYS AS IDENTITY` | NO | `PK` |
| `job_id` | `BIGINT` | NO | |
| `batch_id` | `BIGINT` | NO | |
| `source_record_id` | `BIGINT` | NO | |
| `duplicate_group_id` | `BIGINT` | YES | |
| `classification` | `TEXT` | NO | `CHECK (classification IN ('ACCEPTED', 'ACCEPTED_WITH_WARNING', 'DUPLICATE_IDENTICAL', 'QUARANTINED'))` |
| `employee_number` | `TEXT` | YES | |
| `warning_flags` | `JSONB` | YES | |
| `quarantine_reason` | `TEXT` | YES | |
| `transformed_payload` | `JSONB` | YES | |
| `canonical_business_hash` | `CHAR(64)` | YES | `CHECK (canonical_business_hash IS NULL OR canonical_business_hash ~ '^[0-9a-f]{64}$')` |
| **Composite FKs** | | | `FK (job_id, batch_id) -> wi_process.processing_job(job_id, batch_id) ON DELETE RESTRICT`<br>`FK (source_record_id, batch_id) -> wi_ingest.source_record(source_record_id, batch_id) ON DELETE RESTRICT`<br>`FK (duplicate_group_id, job_id, employee_number) -> wi_process.duplicate_group(duplicate_group_id, job_id, employee_number) ON DELETE RESTRICT` |
| **Unique** | | | `UNIQUE (job_id, source_record_id)` |
| **Partial Unique Index** | | | `ON (job_id, employee_number) WHERE classification IN ('ACCEPTED', 'ACCEPTED_WITH_WARNING')` |
| **Conditional Checks** | | | 1. `classification NOT IN ('ACCEPTED', 'ACCEPTED_WITH_WARNING') OR employee_number IS NOT NULL`<br>2. `classification <> 'QUARANTINED' OR (quarantine_reason IS NOT NULL AND transformed_payload IS NULL AND canonical_business_hash IS NULL)`<br>3. `classification = 'QUARANTINED' OR (quarantine_reason IS NULL AND transformed_payload IS NOT NULL AND canonical_business_hash IS NOT NULL)`<br>4. `classification <> 'ACCEPTED_WITH_WARNING' OR warning_flags IS NOT NULL`<br>5. `classification <> 'DUPLICATE_IDENTICAL' OR duplicate_group_id IS NOT NULL` |

### 6.6 `wi_pub.published_snapshot`, `wi_pub.publication_manifest`, `wi_pub.active_snapshot_pointer`, `wi_pub.refresh_control`
- **`wi_pub.published_snapshot`**: `snapshot_id` (PK), `(job_id, batch_id)` composite FK to `processing_job`, `is_eligible_for_reporting` (`BOOLEAN DEFAULT FALSE`), `is_partial_publication`, `partial_approval_reason`, `approved_by`, `published_at`.
- **`wi_pub.publication_manifest`**: `snapshot_id` (PK, FK), `source_version_ref`, `processing_version_ref`, `reporting_dataset_version`, `validation_outcome` (`PASSED`/`FAILED`), `privacy_validation_outcome` (`PASSED`/`FAILED`), `canonical_content_hash` (`CHAR(64)` regex-checked), `created_at`.
- **`wi_pub.active_snapshot_pointer`**: `pointer_id` (`SMALLINT PK CHECK (pointer_id = 1)`), `active_snapshot_id` (FK to `published_snapshot`), `updated_at`, `updated_by`.
- **`wi_pub.refresh_control`**: `refresh_id` (PK), `snapshot_id` (FK), `refresh_status` (`IN_PROGRESS`, `SUCCEEDED`, `FAILED`, `ABANDONED`), `started_at`, `completed_at` (`>= started_at`), `abandoned_reason`.

### 6.7 `wi_audit.processing_lock` & `wi_audit.audit_log`
- **`wi_audit.processing_lock`**: `lock_id` (`SMALLINT PK CHECK (lock_id = 1)`), `locked_by`, `operation_type`, `locked_at`, `expires_at`, `cleared_by`, `stale_clear_reason`.
- **`wi_audit.audit_log`**: `audit_id` (PK), `event_type`, `actor`, `target_entity`, `target_id`, `details` (`JSONB`), `occurred_at` (`TIMESTAMPTZ DEFAULT now()`).

---

## 7. Declarative vs. Trigger vs. Transactional Enforcement

Certain cross-table invariants **cannot** be enforced by standard PostgreSQL `CHECK` or `FK` constraints:

| Rule | Enforcement Mechanism | Rationale |
|---|---|---|
| Batch consistency (`job` ↔ `source_record`) | **Declarative** (Composite FKs) | Enforced directly by PostgreSQL without triggers. |
| Accepted `employee_number` uniqueness & non-null | **Declarative** (Partial unique index + `CHECK`) | Enforced directly by PostgreSQL. |
| Conflicting group (`is_conflicting = TRUE` → all `QUARANTINED`) | **Constraint Trigger** (`DEFERRABLE INITIALLY DEFERRED`) or **Transactional Logic** | Cross-table invariant between `duplicate_group` and `processing_outcome`. |
| Snapshot eligibility (`validation = PASSED` & `privacy = PASSED`) | **Trigger** or **Transactional Logic** | Cross-table invariant between `published_snapshot` and `publication_manifest`. |
| Active pointer targets eligible snapshot | **Trigger** or **Transactional Logic** | Cross-table invariant between `active_snapshot_pointer` and `published_snapshot`. |
| Snapshot deletion blocked during active refresh | **Declarative** (`ON DELETE RESTRICT`) + **`BEFORE DELETE` Trigger** | Prevents deletion while `refresh_control.refresh_status = 'IN_PROGRESS'`. |
| Append-only `audit_log` & immutable snapshots | **`REVOKE UPDATE, DELETE`** + **`BEFORE UPDATE OR DELETE` Trigger** | Prevents mutation even by privileged service roles. |

---

## 8. Database Roles, Ownership, and Security

- **Object Ownership**: All schemas, tables, and views are owned by `wi_db_owner` (a controlled non-login role).
- **Public Revocation**: `REVOKE ALL ON SCHEMA public, wi_ingest, wi_process, wi_pub, wi_audit, wi_report FROM PUBLIC;`
- **Default Privileges**: `ALTER DEFAULT PRIVILEGES FOR ROLE wi_db_owner IN SCHEMA wi_ingest, wi_process, wi_pub, wi_audit REVOKE ALL ON TABLES FROM PUBLIC, wi_report_reader;`
- **Reporting Views**: Views in `wi_report` are owned by `wi_db_owner` (with `security_barrier = true` where appropriate) so `wi_report_reader` needs only `USAGE` on `wi_report` and `SELECT` on approved views, with zero access to private schemas.
- **Open Decision**: Final role names and deployment-specific permissions remain open under **OD-12**.

---

## 9. Migration Dependency and Ordering

1. **M01 – Schemas & Roles**: Create 5 schemas, roles, `REVOKE ALL FROM PUBLIC`, and `ALTER DEFAULT PRIVILEGES`.
2. **M02 – Ingestion Tables**: Create `wi_ingest.ingestion_batch` and `wi_ingest.source_record`.
3. **M03 – Processing Tables**: Create `wi_process.processing_job`, `wi_process.duplicate_group`, and `wi_process.processing_outcome` (with composite FKs, partial unique indexes, and conditional `CHECK`s).
4. **M04 – Audit & Lock Tables**: Create `wi_audit.processing_lock` and `wi_audit.audit_log` (with append-only trigger).
5. **M05 – Publication & Snapshot Tables**: Create `wi_pub.published_snapshot`, `wi_pub.publication_manifest`, `wi_pub.active_snapshot_pointer`, and `wi_pub.refresh_control` (with immutability and deletion-protection triggers).
6. **M06 – Reporting Views**: Create `wi_report` views (*blocked until `WI-RVC-001` contracts are approved*).

---

## 10. Open Decisions & Design Issue Register

All open decisions (`OD-01`–`OD-06`, `OD-12`–`OD-14`, `OD-16`, `TD-04`, `TD-05`, `TD-06`) remain **Unresolved**.

| Issue ID | Severity | Description | Migration / Release Impact |
|---|---|---|---|
| **DI-01** | Critical | `WI-RVC-001` (Reporting-View Contracts) not yet created | Blocks `M06` (Reporting Views) |
| **DI-02** | High | `TD-04` (Publication transaction strategy) undecided | Affects `M05` & publication service |
| **DI-03** | High | `TD-05` (Power BI refresh orchestration) undecided | Affects `refresh_control` usage |
| **DI-04** | High | `OD-16` (Retention & deletion schedule) undecided | Release blocker; affects deletion jobs |
| **DI-05** | Medium | `OD-12` (Final role names & governance) undecided | Affects `M01` role naming |
