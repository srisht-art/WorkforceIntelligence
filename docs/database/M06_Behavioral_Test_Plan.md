# M06 Behavioral Test Plan

- **Script**: `database/tests/validate_m06_behavior.sql` (**NOT EXECUTED**)
- **Target**: `workforce_intelligence_scratch` (`127.0.0.1:5432`, PostgreSQL 19)

| Test ID | Objective | Setup | Action | Expected Result | Status |
|---|---|---|---|---|---|
| `M06-BEH-01` | Eligible-snapshot `INSERT` blocked | Eligible `v_s_elig` | `INSERT` into `agg_workforce_overview` | Raises exception (`fn_guard_reporting_aggregates`) | `NOT EXECUTED` |
| `M06-BEH-02` | Eligible-snapshot `UPDATE`/`DELETE` blocked | Eligible `v_s_elig` | `UPDATE` / `DELETE` on `agg_workforce_overview` | Raises exception | `NOT EXECUTED` |
| `M06-BEH-03` | Cross-snapshot move blocked | Ineligible `v_s_inelig` row | `UPDATE ... SET snapshot_id = v_s_elig` | Raises exception | `NOT EXECUTED` |
| `M06-BEH-04` | Ineligible-snapshot population | Ineligible `v_s_inelig` | `INSERT` into `agg_workforce_overview` | Succeeds | `NOT EXECUTED` |
| `M06-BEH-05` | Views filter eligible only | `v_s_elig` + `v_s_inelig` | `SELECT` from `vw_workforce_overview` | `v_s_inelig` returns 0 rows | `NOT EXECUTED` |
| `M06-BEH-06/07` | `wi_report_reader` isolation | `SET LOCAL ROLE wi_report_reader` | `SELECT` `vw_*` vs. `agg_*` | `vw_*` succeeds; `agg_*` raises `42501` | `NOT EXECUTED` |

## Identified Implementation Gaps
- **Incomplete Aggregate-Set Rejection**: `M05` `fn_guard_published_snapshot()` is frozen and does not independently check that all 4 `wi_report.agg_*` tables are populated; this completeness check is enforced at the **Python publication orchestrator** layer (`WI-PUB-001`).
- **Concurrency**: Single-session `validate_m06_behavior.sql` cannot prove two-session `FOR SHARE` serialization; requires a separate 2-session `psql` test if needed.
