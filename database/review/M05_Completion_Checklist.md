# M05 Completion Checklist

- [x] `M05__create_publication_control.sql` applied on `workforce_intelligence_scratch`
- [x] Structural validation (`validate_m05.sql`) passed
- [x] Behavioral validation (`validate_m05_behavior.sql`) **PASSED** (`M05 BEHAVIORAL VALIDATION PASS`, `DO`, `ROLLBACK`)
- [x] Two-session concurrency test (`scripts\test_m05_concurrency.ps1`) **PASSED** (`SQLSTATE 23505`)
- [x] Initial live catalog check (4 tables, 2 sequences, 5 functions owned by `wi_db_owner`; 4 triggers enabled; `wi_report_reader` denied `SELECT`) **PASSED**
- [ ] Extended live catalog security query (`database\tests\validate_m05_catalog_security.sql`) — run interactively via `psql -W`
- [ ] `M05` aggregate tables (`WI-RVC-001` / `M06` dependency) — deferred
