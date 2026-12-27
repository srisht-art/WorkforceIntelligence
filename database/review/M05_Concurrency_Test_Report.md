# M05 Two-Session Concurrency Test Report

- **Source Database**: `workforce_intelligence_scratch` (`127.0.0.1:5432`, PostgreSQL 19)
- **Test Script**: `scripts\test_m05_concurrency.ps1`
- **Status**: **PASS** (Two independent `psql.exe` sessions executed on disposable clone `wi_m05_conc_*`; clone dropped and verified removed)

## 1. Execution Evidence
- **Session A (`database\review\logs\m05_conc_session_a.log`)**:
  - Start: `2026-12-25 02:01:12.814174+05:30`
  - Inserted `IN_PROGRESS` row for `test_conc_model_a` (`INSERT 0 1`, `17.481 ms`), held `pg_sleep(3)` (`3008.148 ms`), and executed `COMMIT` (`3.545 ms`).
  - End: `2026-12-25 02:01:15.882173+05:30`.
- **Session B (`database\review\logs\m05_conc_session_b.log` & `m05_conc_session_b.log.err`)**:
  - Start: `2026-12-25 02:01:13.907455+05:30` (1.09s after Session A).
  - Blocked for `2001.021 ms` waiting on Session A, then failed immediately after Session A committed with:
    `ERROR:  23505: duplicate key value violates unique constraint "uq_refresh_one_in_progress_per_model"`
    `DETAIL:  Key (semantic_model_id)=(test_conc_model_a) already exists.`
  - End: `2026-12-25 02:01:15.927872+05:30`.
- **Cleanup**: Disposable clone `wi_m05_conc_*` dropped and verified removed; `workforce_intelligence_scratch` and `workforce_intelligence_dev` untouched.
- **Note**: PowerShell `Start-Process` exit-code capture was fixed in `scripts\test_m05_concurrency.ps1` (`$null = $proc.Handle` + `.Refresh()`).
