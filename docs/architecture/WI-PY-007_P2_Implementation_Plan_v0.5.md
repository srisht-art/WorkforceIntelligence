# WI-PY-007: P2 Implementation Plan — Final Approval Candidate

- **Document ID:** WI-PY-007
- **Version:** 0.5 — Owner Decisions & WI-TDC-001 v0.2 Incorporated
- **Previous Versions:** 0.1, 0.2, 0.3, 0.4 (preserved unchanged)
- **Status:** **APPROVED (2026-12-26)** — Owner-approved; P2 implementation authorized.
- **Scope:** P2 implementation planning only
- **Change Type:** Documentation-only revision
- **Implementation Status:** No P2 Python code written; no P2 tests executed.

## 1. Owner Decisions Incorporated (26 December 2026)

1. **P2-1 Canonicalization & Payload (`WI-TDC-001 v0.2`)**:
   - Canonical business payload contains **exact 10 source fields**: `Department`, `JobLevel`, `Gender`, `Age`, `JobRole`, `Attrition`, `MonthlyIncome`, `PerformanceRating`, `YearsAtCompany`, `YearsSinceLastPromotion`.
   - **Explicitly excluded from `canonical_business_hash`**: `age_band`, `tenure_band`, and all `PRD §7.4` processing metadata.
   - **Rules**: `ROUND_HALF_UP` (`0.01`), reject binary `float`, normalize `-0.0` → `0.00`, `Decimal` fixed-point string, NFC Unicode, `sort_keys=True`, `ensure_ascii=False`, `separators=(',', ':')`, `UTF-8` bytes, `SHA-256` hex digest.
2. **P2-3 Complementary Suppression (`OD-06`)**:
   - Lexicographical `dimension_tuple` tie-breaker; `T = 10`, `T_income = 10`; `NULL` outputs (never `0`); fail closed; `T-PRIV-01`–`T-PRIV-07` mandatory before release.
3. **P2-4 Empty Aggregate Datasets**:
   - **Fail publication** if any of the 4 required `wi_report.agg_*` datasets is empty.
4. **P2-5 Uncertain-`COMMIT` Recovery & Session Inspection**:
   - Fresh-connection reconciliation across `processing_job`, `published_snapshot`, `publication_manifest`, `agg_*`, `active_snapshot_pointer`, and `processing_lock`.
   - Narrowly scoped privileged session-inspection mechanism for backend inactivity proof; **no** broad `pg_read_all_stats` grant to application service roles.

## 2. Implementation Order & Restrictions
- Sequence: `P2-1` (`transformer.py`) → `P2-2` (`classifier.py`) → `P2-3` (`suppression.py`, `verifier.py`) → `P2-4` (`aggregator.py`, `publisher.py`) → `P2-5` (Recovery & Isolation Suite on `workforce_intelligence_scratch`).
- `OD-13` (Power BI hosting, blocks `P3` only) and `OD-16` (retention schedule, release blocker) remain `OPEN`.
- **No P2 implementation, SQL, migrations, or tests are authorized until explicit final approval.**
