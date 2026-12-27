# M01–M04 Independent Review Package Manifest

- **Package**: `database/review/M01_M04_Independent_Review_Package.zip`
- **Migration Readiness Status**: **APPROVED WITH CONDITIONS** (ready for independent technical review and controlled non-production execution once `OD-13` PostgreSQL version is confirmed)
- **Execution Confirmation**: **No SQL was executed and no database connection was made.**

## 1. Included Files & Checksums

| File Path | Size (Bytes) | SHA-256 Checksum |
|---|---|---|
| `database/migrations/M01__create_schemas.sql` | 1,732 | `fdc87e9f5784a83a4c72f47d010f418ccd34b110e6817b490c3f40e1ed79167d` |
| `database/migrations/M02__create_ingestion_tables.sql` | 2,833 | `03821207317de4dfa5a6185e2321ee656840eab70fd100830ddd6e3dcd24f767` |
| `database/migrations/M03__create_processing_tables.sql` | 9,773 | `afff7cb6bd29f201f1efa45786a04ceed0b4297a94cd2f49ae76fabd637fe75e` |
| `database/migrations/M04__create_audit_and_locks.sql` | 2,846 | `dbdcd12b8b7f9c9c814580bdfba06f322e9342afd0632cffa83a2e9e2eb512af` |
| `database/pending/M01_roles_pending.sql` | 1,033 | `d67e77df89f91d050e3318a69b1343de9a35bb3cd60c4b82ea8a126b1e025d9b` |
| `database/pending/M03_idempotency_index_pending.sql` | 692 | `57774704372fcd496b42fa14b266ff5f9f8feccdf49b875a3a992c487bf51110` |
| `database/tests/validate_m01_m04.sql` | 4,013 | `ae5c0678f5903459c5cee083871958701d8218cb91b591e419e4663427c25cdb` |
| `docs/database/Migration_Implementation_Notes.md` | 2,537 | `cf89b2a8b739c796cc1685b6cee8680a7c410a20d76a1af43396f3b526aeeede` |
| `docs/database/Migration_Technical_Audit_M01_M04.md` | 6,843 | `21641a6971b0bd1e77811e83c40ad9feb5f0bd640bd80fe6fdb2f2d87056a9b` |
| `docs/database/Migration_Correction_Report_M01_M04.md` | 2,636 | `5a86d380a318f6690befd5af79aadab1c4d5e2f1a9433938cd72f11a9f563c8a` |
| `docs/database/WI-DBD-001_Physical_Database_Design_v0.3.md` | 9,346 | `a1d6cee7446ac2dd74d63bf7c06c3666af3df297a3743de8182cde2acbe43a0f` |

## 2. Known Outstanding Decisions

- **OD-12**: Final role names and governance (isolated in `database/pending/M01_roles_pending.sql`).
- **OD-13**: Target deployment environment & minimum PostgreSQL version.
- **DB-11**: Idempotency key global-vs-batch uniqueness scope (isolated in `database/pending/M03_idempotency_index_pending.sql`).
- **TD-04**: Publication transaction strategy (blocks `M05`).
- **TD-05**: Power BI refresh orchestration & `snapshot_id` pinning (blocks `M05`).
- **OD-16**: Data retention and deletion schedule (release blocker).
