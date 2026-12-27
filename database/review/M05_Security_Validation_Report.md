# M05 Security Validation Report

- **Target Database**: `workforce_intelligence_scratch` (`127.0.0.1:5432`, PostgreSQL 19)
- **Migration**: `database\migrations\M05__create_publication_control.sql`

## 1. Verified Results (Executed)
- **Ownership**: 4 `wi_pub` tables, 2 `IDENTITY` sequences, and 5 `wi_pub` functions owned by `wi_db_owner` (**PASS**).
- **Triggers**: All 4 `wi_pub` triggers enabled (**PASS**).
- **Function Security**: All 5 `wi_pub` functions are `SECURITY INVOKER` (**PASS**).
- **Table `SELECT` Isolation**: `wi_pub_svc` has `SELECT` on all 4 M05 tables; `wi_report_reader` has no `SELECT` on any of them (**PASS**).
- **Behavioral & Concurrency**: `validate_m05_behavior.sql` (**PASS**) and `test_m05_concurrency.ps1` (**PASS**, `SQLSTATE 23505`).

## 2. Extended Checks (Pending Interactive Execution)
- `database\tests\validate_m05_catalog_security.sql` has been extended to cover `PUBLIC` ACLs, schema `USAGE`/`CREATE`, `INSERT`/`UPDATE`/`DELETE` matrix, sequence `USAGE`, column ACLs, default ACLs, and role attributes.
- **Status**: **NOT TESTED** (requires interactive `psql -W` execution).
