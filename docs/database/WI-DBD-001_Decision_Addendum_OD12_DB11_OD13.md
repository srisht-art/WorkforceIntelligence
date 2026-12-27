# WI-DBD-001 Decision Addendum: OD-12, DB-11, and OD-13

- **Governing Baseline**: `WI-DBD-001_Physical_Database_Design_v0.3.md` (preserved unchanged)
- **Baseline Commit**: `dda057bb002519bffe81ce568a852650dd2ce5c7`
- **Date**: 2026-12-22
- **Note**: Approval of these decisions does not constitute SQL execution. Pending SQL fragments remain unexecuted.

---

## 1. OD-12 — Role Names and Governance (Architecture Approved 2026-12-22; Conditions Open)

The six-role model is **conditionally approved** and its detailed architecture ([WI-DBD-001_OD12_Role_and_Privilege_Architecture.md](file:///c:/Workforce%20Intelligence/docs/database/WI-DBD-001_OD12_Role_and_Privilege_Architecture.md)) is **APPROVED (2026-12-22)**:
- `wi_db_owner` — non-login ownership role
- `wi_ingest_svc` — ingestion service
- `wi_process_svc` — processing service
- `wi_pub_svc` — publication service
- `wi_report_reader` — reporting read-only role
- `wi_admin_op` — administrative operations role

### Mandatory Implementation Conditions (Remain Open)
1. Define ownership transfer for all applicable existing `M01`–`M04` objects.
2. Define default privileges for future objects, including the role that creates them.
3. Define explicit schema, table, sequence, and function grants for each service role, as applicable.
4. Revoke inappropriate privileges from `PUBLIC`.
5. Ensure `wi_report_reader` cannot access `wi_ingest`, `wi_process`, `wi_pub`, or `wi_audit`.
6. Define whether `wi_admin_op` is a login role, membership role, or both, and specify its permitted administrative actions.
7. Define security tests proving the intended permissions and denials (`T-TDD-03`, `T-TDD-04`).

---

## 2. DB-11 — Idempotency Key Uniqueness Scope (Approved)

- **Decision**: **Approved** — Global uniqueness for `wi_process.processing_job(idempotency_key)` with partial-index predicates:
  - `is_forced_rerun = FALSE`
  - `job_status <> 'FAILED'`
- **Scope**: Protects processing-job idempotency across batches.
- **Boundary**: Processing idempotency does **not** independently guarantee publication idempotency. `M05` must separately define publication uniqueness, duplicate-publication handling, and concurrency protection.
- **Implementation Status**: SQL implementation remains pending (`database/pending/M03_idempotency_index_pending.sql`).

---

## 3. OD-13 — Deployment Environment & PostgreSQL Version (Approved)

- **Decision**: **Approved**
  - **PostgreSQL major-version baseline**: `19`
  - **Initial development environment**: PostgreSQL `19.0`, subject to verification against the installed server version.
  - **Patch policy**: Use the latest supported PostgreSQL 19 minor release and record the exact tested version.
  - **Deployment environment**: Local development initially; production hosting remains a separate decision.

---

## 4. TD-04 & TD-05 — Approved (2026-12-22)

- **TD-04**: **APPROVED (2026-12-22)** — Two-stage preparation and single ACID publication transaction (see `WI-DBD-001_Design_Review_TD04_TD05.md §1`).
- **TD-05**: **APPROVED (2026-12-22)** — Orchestrated snapshot-parameter Power BI refresh (see `WI-DBD-001_Design_Review_TD04_TD05.md §2`).
- **Remaining Open Items**: `OD-12`'s 7 implementation conditions remain **OPEN**; Power BI capacity, licensing, service-principal, and `OD-13` production hosting decisions remain **OPEN**; `M05` implementation is **NOT STARTED**.
