# Workforce Intelligence – Physical Database Design Specification

## 1. Document Control

| Field | Details |
|---|---|
| **Document ID** | WI-DBD-001 |
| **Title** | Workforce Intelligence – Physical Database Design Specification |
| **Version** | 0.1 – Initial Proposed Draft |
| **Date** | 20 December 2026 |
| **Product** | Workforce Intelligence – HR Analytics Platform |
| **Case-Study Organisation** | Nexora Technologies (fictional) |
| **Governing Baselines** | PRD v1.7 (Final Working Baseline), FRD v0.8 (Rebaselined Working Draft), TDD v0.1 (Initial Technical Design Baseline), UI/UX Specification v0.1 |
| **Approval Status** | Proposed Draft – Pending Technical Review and Approval |
| **Implementation Status** | Not Started (No SQL migrations or database objects created) |

> [!IMPORTANT]
> This document is a **proposed physical database design** translating the logical architecture in PRD v1.7, FRD v0.8, and TDD v0.1. Proposed table names, column names, data types, and constraints are **not** approved business requirements and remain subject to technical review and resolution of open decisions.

---

## 2. Purpose and Scope

### 2.1 Purpose
This specification defines the proposed PostgreSQL physical database design for the Workforce Intelligence – HR Analytics Platform. It translates the logical entities, relationships, integrity rules, privacy boundaries, and snapshot-management requirements from PRD v1.7, FRD v0.8, and TDD v0.1 into concrete PostgreSQL schemas, tables, keys, constraints, indexes, and role permissions.

### 2.2 In Scope
- PostgreSQL schema separation between private processing data and approved aggregate reporting data.
- Physical table definitions for ingestion batches, processing jobs, source records, duplicate-resolution groups, processing outcomes, quarantine/audit records, published snapshots, publication manifests, and active-snapshot/refresh control.
- Primary keys, foreign keys, unique constraints, check constraints, and indexes.
- Declarative vs. trigger/transactional enforcement analysis.
- Database roles and least-privilege access control.
- Proposed SQL migration dependency sequence.
- Design issue register and verification requirements.

### 2.3 Out of Scope
- Finalising reporting-view names, dimensions, measures, or grains (deferred to **WI-RVC-001 – Reporting-View Contracts**).
- Inventing salary bands, age-band approvals (`OD-05`), privacy thresholds (`OD-06`), or retention periods (`OD-16`).
- Creating or executing SQL migration files or connecting to a live PostgreSQL instance.

---

## 3. Source Documents and References

1. **PRD v1.7** – *Product Requirements Document* (Final Working Baseline, 20 December 2026)
2. **FRD v0.8** – *Functional Requirements Document* (`WI-FRD-001`, Rebaselined Working Draft, 20 December 2026)
3. **UI/UX Specification v0.1** – *UI/UX Specification and Wireframes* (`WI-UX-001`, Finalised Design Baseline, 20 December 2026)
4. **TDD v0.1** – *Technical Design Document – Finalisation Updates* (`WI-TDD-001`, Initial Technical Design Baseline, 20 December 2026)

---

## 4. Design Principles

1. **Strict Privacy Boundary**: `EmployeeNumber` and all employee-level records remain strictly inside private schemas. Power BI and reporting readers access only privacy-approved aggregate reporting views/tables (PRD §5.3, §9.1; TDD §6.X.1, §11.X.1).
2. **Internal Surrogate Keys**: All database entities use internal surrogate primary keys (`BIGINT GENERATED ALWAYS AS IDENTITY` or `UUID`) rather than natural keys (TDD §6.X.1).
3. **Lineage & Reproducibility**: Every processed outcome and published snapshot traces back to its exact `Ingestion Batch`, `Processing Job`, source checksum, Git commit hash, and validation configuration version (PRD §7.2; TDD §6.X.1).
4. **Immutability of Published Snapshots**: Published snapshot data and manifests cannot be mutated after publication; corrections require a new snapshot (TDD §6.X.1, §10.X.2).
5. **No Silent Resolution of Open Decisions**: Unresolved product, privacy, and technical decisions (`OD-*`, `TD-*`) are explicitly preserved.

---

## 5. Database Technology and Assumptions

- **RDBMS**: PostgreSQL (version to be confirmed under `OD-13`).
- **ORM / Driver**: SQLAlchemy with PostgreSQL driver (PRD §5.2).
- **Assumptions**:
  - Single-database deployment with schema-level isolation.
  - ACID transactions are available for atomic publication and locking.
  - `TIMESTAMPTZ` (timestamp with time zone) is used for all audit and operational timestamps.

---

## 6. Logical-to-Physical Data Model

TDD v0.1 (§6.X) defines 7 core logical relationships, plus operational controls for active-snapshot pinning, concurrency locking, and auditability:

```mermaid
erDiagram
    ingestion_batch ||--o{ processing_job : "has attempts"
    ingestion_batch ||--o{ source_record : "contains"
    processing_job ||--o{ duplicate_group : "scopes"
    processing_job ||--o{ processing_outcome : "produces"
    source_record ||--o{ processing_outcome : "receives"
    duplicate_group ||--o{ processing_outcome : "groups"
    ingestion_batch ||--o{ published_snapshot : "contributes to"
    processing_job ||--o{ published_snapshot : "produces"
    published_snapshot ||--|| publication_manifest : "documented by"
    published_snapshot ||--o{ reporting_aggregate : "exposes"
    published_snapshot ||--o| active_snapshot_pointer : "pointed to by"
```

| Logical Entity (TDD v0.1) | Proposed Physical Table | Schema |
|---|---|---|
| Ingestion Batch | `ingestion_batch` | `wi_ingest` |
| Source Record | `source_record` | `wi_ingest` |
| Processing Job | `processing_job` | `wi_process` |
| Duplicate Group | `duplicate_group` | `wi_process` |
| Processing Outcome | `processing_outcome` | `wi_process` |
| Published Snapshot | `published_snapshot` | `wi_pub` |
| Publication Manifest | `publication_manifest` | `wi_pub` |
| Active Snapshot Pointer | `active_snapshot_pointer` | `wi_pub` |
| Refresh Control | `refresh_control` | `wi_pub` |
| Processing Lock | `processing_lock` | `wi_audit` |
| Audit Log | `audit_log` | `wi_audit` |
| Reporting Aggregate | *(Deferred to WI-RVC-001)* | `wi_report` |

---

## 7. PostgreSQL Schema Organisation

Per TDD v0.1 (§X.X.1), schemas separate private processing from public aggregate reporting:

| Proposed Schema | Purpose | Access Boundary |
|---|---|---|
| `wi_ingest` | Raw source batches and immutable source rows | Private (Ingestion & Processing roles only) |
| `wi_process` | Processing jobs, duplicate groups, record outcomes, canonical hashes | Private (Processing & Publication roles only) |
| `wi_pub` | Published snapshots, manifests, active pointer, refresh control | Private/Control (Publication role; read-only pointer check) |
| `wi_audit` | Operational audit logs and concurrency locks | Private (Service roles & Admin operator only) |
| `wi_report` | Privacy-approved aggregate reporting views/tables | Public Reporting (Reporting reader role `SELECT` only) |

---

## 8. Physical Entity and Table Specifications

### 8.1 `wi_ingest.ingestion_batch`
- **Purpose**: Tracks each source CSV ingestion attempt, file metadata, and checksum.
- **Data Sensitivity**: Internal / Private metadata.
- **Retention Dependency**: Subject to `OD-16`.
- **References**: PRD §6.1, §6.5; TDD §6.X.

| Column | PostgreSQL Type | Nullable | Key / Constraint |
|---|---|---|---|
| `batch_id` | `BIGINT GENERATED ALWAYS AS IDENTITY` | NO | `PK` |
| `source_filename` | `TEXT` | NO | |
| `source_checksum_sha256` | `CHAR(64)` | NO | `CHECK (source_checksum_sha256 ~ '^[0-9a-f]{64}$')` |
| `file_size_bytes` | `BIGINT` | NO | `CHECK (file_size_bytes >= 0)` |
| `record_count_raw` | `INTEGER` | NO | `CHECK (record_count_raw >= 0)` |
| `ingested_at` | `TIMESTAMPTZ` | NO | `DEFAULT now()` |
| `ingested_by` | `TEXT` | NO | |

### 8.2 `wi_ingest.source_record`
- **Purpose**: Stores raw source rows belonging to an ingestion batch, preserving source-row order and `EmployeeNumber` within the private boundary.
- **Data Sensitivity**: **Confidential / Employee-level** (contains `EmployeeNumber` and raw attributes).
- **Retention Dependency**: Subject to `OD-16`.
- **References**: PRD §6.1–6.3; TDD §6.X, §6.X.1.

| Column | PostgreSQL Type | Nullable | Key / Constraint |
|---|---|---|---|
| `source_record_id` | `BIGINT GENERATED ALWAYS AS IDENTITY` | NO | `PK` |
| `batch_id` | `BIGINT` | NO | `FK -> wi_ingest.ingestion_batch(batch_id) ON DELETE RESTRICT` |
| `source_row_number` | `INTEGER` | NO | `CHECK (source_row_number >= 1)` |
| `employee_number` | `TEXT` | YES | Raw identifier (nullable if malformed) |
| `raw_payload` | `JSONB` | NO | Raw row data |
| `row_hash_sha256` | `CHAR(64)` | NO | |
| **Unique** | | | `UNIQUE (batch_id, source_row_number)` |

### 8.3 `wi_process.processing_job`
- **Purpose**: Tracks each processing execution, idempotency key, Git commit, validation config version, and batch outcome.
- **Data Sensitivity**: Internal / Private metadata.
- **Retention Dependency**: Subject to `OD-16`.
- **References**: PRD §6.4, §6.5, §7.2; TDD §6.X.

| Column | PostgreSQL Type | Nullable | Key / Constraint |
|---|---|---|---|
| `job_id` | `BIGINT GENERATED ALWAYS AS IDENTITY` | NO | `PK` |
| `batch_id` | `BIGINT` | NO | `FK -> wi_ingest.ingestion_batch(batch_id) ON DELETE RESTRICT` |
| `git_commit_hash` | `CHAR(40)` | NO | |
| `validation_config_version` | `TEXT` | NO | |
| `idempotency_key` | `CHAR(64)` | NO | Hash of `(source_checksum, git_commit_hash, validation_config_version)` |
| `is_forced_rerun` | `BOOLEAN` | NO | `DEFAULT FALSE` |
| `batch_status` | `TEXT` | NO | `CHECK (batch_status IN ('RUNNING', 'SUCCESS', 'PARTIAL_SUCCESS', 'FAILED'))` |
| `started_at` | `TIMESTAMPTZ` | NO | `DEFAULT now()` |
| `completed_at` | `TIMESTAMPTZ` | YES | |
| **Unique** | | | `UNIQUE (job_id, batch_id)` (supports composite FK integrity) |

### 8.4 `wi_process.duplicate_group`
- **Purpose**: Represents a group of source records sharing an `EmployeeNumber` within a specific `Processing Job`, distinguishing identical duplicates from conflicting groups.
- **Data Sensitivity**: **Confidential / Employee-level** (contains `EmployeeNumber`).
- **Retention Dependency**: Subject to `OD-16`.
- **References**: PRD §6.3; TDD §6.X.

| Column | PostgreSQL Type | Nullable | Key / Constraint |
|---|---|---|---|
| `duplicate_group_id` | `BIGINT GENERATED ALWAYS AS IDENTITY` | NO | `PK` |
| `job_id` | `BIGINT` | NO | `FK -> wi_process.processing_job(job_id) ON DELETE RESTRICT` |
| `employee_number` | `TEXT` | NO | |
| `is_conflicting` | `BOOLEAN` | NO | `TRUE` if any record in group differs |
| **Unique** | | | `UNIQUE (job_id, employee_number)` and `UNIQUE (duplicate_group_id, job_id)` |

### 8.5 `wi_process.processing_outcome`
- **Purpose**: Records the exact mutually exclusive outcome for each `source_record` within a `processing_job`, enforcing one outcome per record per job and linking duplicate-group membership.
- **Data Sensitivity**: **Confidential / Employee-level**.
- **Retention Dependency**: Subject to `OD-16`.
- **References**: PRD §6.3, §7.4; TDD §6.X, §6.X.1.

| Column | PostgreSQL Type | Nullable | Key / Constraint |
|---|---|---|---|
| `outcome_id` | `BIGINT GENERATED ALWAYS AS IDENTITY` | NO | `PK` |
| `job_id` | `BIGINT` | NO | `FK -> wi_process.processing_job(job_id) ON DELETE RESTRICT` |
| `source_record_id` | `BIGINT` | NO | `FK -> wi_ingest.source_record(source_record_id) ON DELETE RESTRICT` |
| `duplicate_group_id` | `BIGINT` | YES | `FK -> wi_process.duplicate_group(duplicate_group_id, job_id)` |
| `classification` | `TEXT` | NO | `CHECK (classification IN ('ACCEPTED', 'ACCEPTED_WITH_WARNING', 'DUPLICATE_IDENTICAL', 'QUARANTINED'))` |
| `employee_number` | `TEXT` | YES | Validated `EmployeeNumber` |
| `warning_flags` | `JSONB` | YES | |
| `quarantine_reason` | `TEXT` | YES | |
| `transformed_payload` | `JSONB` | YES | Null if `QUARANTINED` |
| `canonical_business_hash` | `CHAR(64)` | YES | Business-fields-only hash (PRD §7.4) |
| **Unique** | | | `UNIQUE (job_id, source_record_id)` |

### 8.6 `wi_pub.published_snapshot`
- **Purpose**: Represents an immutable published snapshot linked to its exact `batch_id` and `job_id`.
- **Data Sensitivity**: Internal / Control metadata.
- **Retention Dependency**: Subject to `OD-16` (must not be deleted while referenced by an active refresh).
- **References**: PRD §6.5; TDD §6.X, §10.X.

| Column | PostgreSQL Type | Nullable | Key / Constraint |
|---|---|---|---|
| `snapshot_id` | `BIGINT GENERATED ALWAYS AS IDENTITY` | NO | `PK` |
| `batch_id` | `BIGINT` | NO | |
| `job_id` | `BIGINT` | NO | `FK (job_id, batch_id) -> wi_process.processing_job(job_id, batch_id) ON DELETE RESTRICT` |
| `is_eligible_for_reporting` | `BOOLEAN` | NO | `DEFAULT FALSE` |
| `is_partial_publication` | `BOOLEAN` | NO | `DEFAULT FALSE` |
| `partial_approval_reason` | `TEXT` | YES | Required if `is_partial_publication = TRUE` |
| `approved_by` | `TEXT` | YES | Required if `is_partial_publication = TRUE` |
| `published_at` | `TIMESTAMPTZ` | NO | `DEFAULT now()` |

### 8.7 `wi_pub.publication_manifest`
- **Purpose**: 1:1 verification and lineage manifest for each `published_snapshot`.
- **Data Sensitivity**: Internal / Control metadata.
- **Retention Dependency**: Subject to `OD-16`.
- **References**: TDD §6.X, §10.X.2.

| Column | PostgreSQL Type | Nullable | Key / Constraint |
|---|---|---|---|
| `snapshot_id` | `BIGINT` | NO | `PK`, `FK -> wi_pub.published_snapshot(snapshot_id) ON DELETE RESTRICT` |
| `source_version_ref` | `TEXT` | NO | |
| `processing_version_ref` | `TEXT` | NO | |
| `reporting_dataset_version` | `TEXT` | NO | |
| `validation_outcome` | `TEXT` | NO | `CHECK (validation_outcome IN ('PASSED', 'FAILED'))` |
| `privacy_validation_outcome` | `TEXT` | NO | `CHECK (privacy_validation_outcome IN ('PASSED', 'FAILED'))` |
| `canonical_content_hash` | `CHAR(64)` | NO | |
| `created_at` | `TIMESTAMPTZ` | NO | `DEFAULT now()` |

### 8.8 `wi_pub.active_snapshot_pointer`
- **Purpose**: Single-row table identifying the currently active `snapshot_id` for new refreshes.
- **Data Sensitivity**: Internal / Control metadata.
- **Retention Dependency**: Permanent control table.
- **References**: TDD §10.X.3–10.X.4.

| Column | PostgreSQL Type | Nullable | Key / Constraint |
|---|---|---|---|
| `pointer_id` | `SMALLINT` | NO | `PK`, `CHECK (pointer_id = 1)` |
| `active_snapshot_id` | `BIGINT` | NO | `FK -> wi_pub.published_snapshot(snapshot_id) ON DELETE RESTRICT` |
| `updated_at` | `TIMESTAMPTZ` | NO | `DEFAULT now()` |
| `updated_by` | `TEXT` | NO | |

### 8.9 `wi_pub.refresh_control`
- **Purpose**: Records the pinned `snapshot_id` selected for each Power BI refresh execution.
- **Data Sensitivity**: Internal / Control metadata.
- **Retention Dependency**: Subject to `OD-16`.
- **References**: TDD §10.X.5–10.X.6, §13.X.1.

| Column | PostgreSQL Type | Nullable | Key / Constraint |
|---|---|---|---|
| `refresh_id` | `BIGINT GENERATED ALWAYS AS IDENTITY` | NO | `PK` |
| `snapshot_id` | `BIGINT` | NO | `FK -> wi_pub.published_snapshot(snapshot_id) ON DELETE RESTRICT` |
| `refresh_status` | `TEXT` | NO | `CHECK (refresh_status IN ('IN_PROGRESS', 'SUCCEEDED', 'FAILED', 'ABANDONED'))` |
| `started_at` | `TIMESTAMPTZ` | NO | `DEFAULT now()` |
| `completed_at` | `TIMESTAMPTZ` | YES | |

### 8.10 `wi_audit.processing_lock` & `wi_audit.audit_log`
- **`wi_audit.processing_lock`**: Single-row lock table (`lock_id SMALLINT PRIMARY KEY CHECK (lock_id = 1)`, `locked_by TEXT`, `operation_type TEXT`, `locked_at TIMESTAMPTZ`, `stale_clear_reason TEXT`) to enforce PRD §7.5 concurrency control.
- **`wi_audit.audit_log`**: Append-only audit trail (`audit_id BIGINT GENERATED ALWAYS AS IDENTITY PK`, `event_type TEXT`, `actor TEXT`, `target_entity TEXT`, `target_id BIGINT`, `details JSONB`, `occurred_at TIMESTAMPTZ DEFAULT now()`) to enforce PRD §6.7.

---

## 9. Primary Keys and Foreign Keys

- Every table uses an internal surrogate `BIGINT GENERATED ALWAYS AS IDENTITY` (or `SMALLINT` for single-row control tables) as its primary key.
- Composite foreign keys are used where cross-entity consistency is required:
  - `wi_process.processing_outcome(duplicate_group_id, job_id)` → `wi_process.duplicate_group(duplicate_group_id, job_id)` prevents a record in Job A from referencing a duplicate group in Job B.
  - `wi_pub.published_snapshot(job_id, batch_id)` → `wi_process.processing_job(job_id, batch_id)` prevents a snapshot from referencing a mismatched batch and job.

---

## 10. Unique and Check Constraints

- **Record-to-Job Uniqueness**: `UNIQUE (job_id, source_record_id)` on `wi_process.processing_outcome` ensures each source record has at most one outcome per job.
- **Accepted `EmployeeNumber` Uniqueness**: A partial unique index on `wi_process.processing_outcome (job_id, employee_number) WHERE classification IN ('ACCEPTED', 'ACCEPTED_WITH_WARNING')` enforces that at most one canonical accepted record exists per `EmployeeNumber` within a job, while allowing multiple `DUPLICATE_IDENTICAL` or `QUARANTINED` records.
- **Partial Publication Check**: `CHECK (NOT is_partial_publication OR (partial_approval_reason IS NOT NULL AND approved_by IS NOT NULL))` on `wi_pub.published_snapshot`.

---

## 11. Indexing Strategy

- `wi_ingest.source_record (batch_id, employee_number)` — accelerates duplicate/conflict detection.
- `wi_process.processing_outcome (job_id, classification)` — accelerates batch summary counts and reconciliation.
- `wi_process.processing_outcome (job_id, employee_number) WHERE classification IN ('ACCEPTED', 'ACCEPTED_WITH_WARNING')` — partial unique index for accepted employee uniqueness.
- `wi_pub.refresh_control (snapshot_id, refresh_status)` — accelerates active-refresh checks before snapshot deletion.

---

## 12. Data Types and Nullability

- Identifiers: `BIGINT` surrogate keys; `CHAR(64)` for SHA-256 hashes; `CHAR(40)` for Git commit hashes.
- Timestamps: `TIMESTAMPTZ` everywhere.
- Semi-structured payloads/warnings: `JSONB`.
- Nullability: `NOT NULL` by default; nullable only for conditional fields (e.g., `completed_at`, `quarantine_reason`, `partial_approval_reason`, `duplicate_group_id`).

---

## 13. Batch and Processing Integrity

- `wi_process.processing_job` references `wi_ingest.ingestion_batch(batch_id)` via `FK`.
- `wi_ingest.source_record` references `wi_ingest.ingestion_batch(batch_id)` via `FK`.
- `wi_process.processing_outcome` references both `processing_job` and `source_record` via `FK`.
- **Cross-batch protection**: Enforced by composite `FK`s and application-level transaction checks.

---

## 14. Duplicate Detection and Group Integrity

- `wi_process.duplicate_group` is scoped by `(job_id, employee_number)`.
- `wi_process.processing_outcome` has `UNIQUE (job_id, source_record_id)` and a single `duplicate_group_id` column, making it **structurally impossible** for one source record to belong to multiple duplicate groups in the same job.
- Composite `FK (duplicate_group_id, job_id)` ensures the group belongs to the same job as the outcome.
- Conflicting groups (`is_conflicting = TRUE`) must have all member outcomes set to `QUARANTINED` (enforced by Python validation + DB `CHECK` or trigger).

---

## 15. Employee Record Integrity

- `EmployeeNumber` is stored only in `wi_ingest.source_record`, `wi_process.duplicate_group`, and `wi_process.processing_outcome` (all in private schemas).
- The 4 mutually exclusive outcomes (`ACCEPTED`, `ACCEPTED_WITH_WARNING`, `DUPLICATE_IDENTICAL`, `QUARANTINED`) are enforced by `CHECK` constraint.
- Uniqueness of accepted canonical records per `Processing Job` is enforced by the partial unique index in Section 10.

---

## 16. Quarantine and Audit Data Design

- Quarantined records remain in `wi_process.processing_outcome` with `classification = 'QUARANTINED'`, `quarantine_reason`, and `transformed_payload = NULL`.
- `wi_audit.audit_log` records all ingestion, publication, partial-approval, lock-override, and deletion events.

---

## 17. Snapshot and Publication Data Design

- `wi_pub.published_snapshot` links to `(job_id, batch_id)` and has a 1:1 `wi_pub.publication_manifest`.
- Immutability is enforced by revoking `UPDATE`/`DELETE` on `published_snapshot` and `publication_manifest` for all service roles (or via `BEFORE UPDATE OR DELETE` trigger).
- **TD-04 (Publication Transaction Strategy)**: Remains **open**. Two options exist: (1) single PostgreSQL transaction committing reporting aggregates, manifest, and active pointer together, or (2) two-phase staged commit with manifest verification before pointer flip.

---

## 18. Active Snapshot Management

- `wi_pub.active_snapshot_pointer` holds `pointer_id = 1` pointing to the active `snapshot_id`.
- Updated only after `publication_manifest` passes both `validation_outcome = 'PASSED'` and `privacy_validation_outcome = 'PASSED'`.
- `wi_pub.refresh_control` pins a single `snapshot_id` for the duration of a Power BI refresh (`TD-05` remains **open** for exact orchestration mechanism).

---

## 19. Database Roles and Permissions

Proposed roles per TDD v0.1 (§X.X.2):

| Proposed Role | Schema Access | Privileges |
|---|---|---|
| `wi_db_owner` | All schemas | Owns objects; manages DDL/migrations (non-login or controlled admin) |
| `wi_ingest_svc` | `wi_ingest`, `wi_audit` | `INSERT`/`SELECT` on ingestion & audit tables |
| `wi_process_svc` | `wi_ingest` (R), `wi_process` (R/W), `wi_audit` (W) | Reads source records; writes jobs, groups, outcomes |
| `wi_pub_svc` | `wi_process` (R), `wi_pub` (R/W), `wi_report` (R/W), `wi_audit` (W) | Validates & publishes snapshots; updates active pointer |
| `wi_report_reader` | `wi_report` ONLY | `USAGE` on `wi_report`, `SELECT` on approved views/tables only |
| `wi_admin_op` | `wi_audit`, `wi_pub` | Authorised maintenance, stale-lock clearing, retention execution |

> Deployment-specific role names and authentication/governance details remain open under **OD-12**.

---

## 20. Privacy and Data Separation

- `wi_report_reader` has **zero** privileges on `wi_ingest`, `wi_process`, `wi_pub`, and `wi_audit`.
- `ALTER DEFAULT PRIVILEGES` must ensure newly created private tables are never granted to `wi_report_reader`.
- Reporting views in `wi_report` are owned by `wi_db_owner` and expose only aggregate data passing privacy validation (`OD-06`).

---

## 21. Deletion and Referential Integrity

- All foreign keys use `ON DELETE RESTRICT` by default to prevent accidental cascading deletion of audit or lineage records.
- Deletion of a `published_snapshot` is blocked if `wi_pub.refresh_control` has an `IN_PROGRESS` row referencing it, or if `active_snapshot_pointer` points to it.
- Actual retention periods and deletion schedules remain blocked on **OD-16**.

---

## 22. Migration Dependency and Ordering

Proposed sequence (no SQL files created):

1. **M01 – Schemas & Roles**: Create `wi_ingest`, `wi_process`, `wi_pub`, `wi_audit`, `wi_report` and database roles; configure default privileges.
2. **M02 – Ingestion Tables**: Create `wi_ingest.ingestion_batch` and `wi_ingest.source_record`.
3. **M03 – Processing Tables**: Create `wi_process.processing_job`, `wi_process.duplicate_group`, and `wi_process.processing_outcome` (including partial unique index).
4. **M04 – Audit & Lock Tables**: Create `wi_audit.processing_lock` and `wi_audit.audit_log`.
5. **M05 – Publication & Snapshot Tables**: Create `wi_pub.published_snapshot`, `wi_pub.publication_manifest`, `wi_pub.active_snapshot_pointer`, and `wi_pub.refresh_control`.
6. **M06 – Reporting Views**: Create `wi_report` views/tables (*blocked until `WI-RVC-001` contracts are approved*).

---

## 23. Database Verification Requirements

- Declarative constraint tests: PK, FK, `UNIQUE`, `CHECK`, and partial unique index enforcement.
- Security tests (`T-TDD-03`, `T-TDD-04`): Verify `wi_report_reader` cannot query `wi_ingest`, `wi_process`, `wi_pub`, or `wi_audit`.
- Snapshot consistency tests (`T-TDD-01`, `T-TDD-02`, `T-TDD-09`, `T-TDD-10`).
- Backup/restore and retention tests (`T-TDD-11`, `T-TDD-12`).

---

## 24. Open Decisions and Dependencies

All open decisions from PRD v1.7, UI/UX v0.1, and TDD v0.1 are preserved as **Unresolved**:
- **OD-01**: Source provenance and permitted use (Pending)
- **OD-02**: Source schema and validation configuration (Confirm during implementation)
- **OD-03**: Data-quality exceptions / business-rule validation (Confirm in FRD)
- **OD-04**: Duplicate and conflict policy / metric review (Working definitions in PRD)
- **OD-05**: Age-band approval and privacy review (Pending; A1–A5 provisional)
- **OD-06**: Income privacy and disclosure (Pending; `T_income = 10` provisional)
- **OD-12**: Access and governance / role permissions (Specify in FRD)
- **OD-13**: Deployment environment (Specify in TDD)
- **OD-14**: Backup and recovery / concurrency & stale-lock recovery (Specify in TDD)
- **OD-16**: Retention and deletion schedule (**Pending – release blocker**)
- **TD-04**: Publication transaction strategy (Requires technical specification)
- **TD-05**: Power BI refresh orchestration (Pending deployment decision)
- **TD-06**: Semantic model grain (Pending reporting contracts)

---

## 25. Design Status and Change History

| Version | Date | Status | Summary |
|---|---|---|---|
| 0.1 | 20 December 2026 | Proposed Draft – Pending Review | Initial physical database design translating PRD v1.7, FRD v0.8, and TDD v0.1. |

### Design Issue Register

| Issue ID | Severity | Description | Migration Impact |
|---|---|---|---|
| **DI-01** | Critical | `WI-RVC-001` (Reporting-View Contracts) not yet created | Blocks M06 (Reporting Views) |
| **DI-02** | High | `TD-04` (Publication transaction strategy) undecided | Affects M05 & publication service |
| **DI-03** | High | `TD-05` (Power BI refresh orchestration) undecided | Affects `refresh_control` usage |
| **DI-04** | High | `OD-16` (Retention & deletion schedule) undecided | Release blocker; affects deletion jobs |
| **DI-05** | Medium | `OD-12` (Final role names & governance) undecided | Affects M01 role naming |
