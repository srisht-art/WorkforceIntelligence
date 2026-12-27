# M05 Behavioral, Security & Rollback Test Report

- **Database**: `workforce_intelligence_scratch` (`127.0.0.1:5432`, PostgreSQL 19)
- **Migration**: `database/migrations/M05__create_publication_control.sql` (applied & structurally validated)
- **Behavioral Validator**: `database/tests/validate_m05_behavior.sql` (**REVIEW DRAFT — NOT EXECUTED**)

## 1. Test Summary
- **Structural Validation (`validate_m05.sql`)**: **PASSED** (previously executed).
- **Behavioral & Security Validation (`validate_m05_behavior.sql`)**: **WRITTEN — NOT EXECUTED** (requires interactive `psql` execution).
- **Multi-Session Concurrency**: **NOT TESTED** (requires 2 independent `psql` sessions).

## 2. Coverage
- **Publication & Locking (T01–T09)**: Lock required, ineligible start, `SUCCESS`/`PARTIAL_SUCCESS` job check, metadata immutability, no delete, single `FALSE -> TRUE` transition, `published_at` populated.
- **Manifest (T10–T15)**: Ineligible snapshot check, version/hash/outcome checks, insert-only, `PASSED`/`PASSED` gate.
- **Active Pointer (T16–T21)**: Eligible snapshot check, nonblank actor, singleton `pointer_id = 1`, no delete, lock required.
- **Refresh Control (T22–T34)**: `IN_PROGRESS` start, active eligible snapshot pin, single-flight unique index, one-time `pbi_refresh_request_id`, terminal transitions, no delete.
- **Security & Rollback (T35–T40)**: `wi_report_reader` denied, `wi_pub_svc` least-privilege, `BEGIN; ... ROLLBACK;` cleanup.
