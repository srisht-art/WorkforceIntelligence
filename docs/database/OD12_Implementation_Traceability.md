# OD-12 Implementation Traceability Matrix

| Condition | Requirement | SQL File | Validation Test | Current Status | Remaining Dependency |
|---|---|---|---|---|---|
| **1. Ownership transfer** | Transfer `M01`–`M04` schemas, tables, sequences, functions to `wi_db_owner` | `02_ownership_and_defaults.sql` | `validate_od12_security.sql` (C) | **Implemented in draft** | Scratch execution & verification |
| **2. Default privileges** | Global + schema-specific `ALTER DEFAULT PRIVILEGES FOR ROLE wi_db_owner` | `02_ownership_and_defaults.sql` | `validate_od12_security.sql` (I) | **Implemented in draft** | Scratch execution & verification |
| **3. Explicit grants** | Least-privilege grants for `wi_ingest_svc`, `wi_process_svc`, `wi_pub_svc` | `03_grants_and_admin_functions.sql` | `validate_od12_security.sql` (E) | **Implemented in draft** | `M05`/`M06` grants deferred |
| **4. `PUBLIC` restrictions** | Revoke `PUBLIC` DB `CONNECT`/`TEMP`, `public` `CREATE`, function `EXECUTE` | `02_ownership_and_defaults.sql`, `03_grants_and_admin_functions.sql` | `validate_od12_security.sql` (D) | **Implemented in draft** | Scratch execution & verification |
| **5. Reader isolation** | `wi_report_reader` denied `wi_ingest`, `wi_process`, `wi_pub`, `wi_audit` | `03_grants_and_admin_functions.sql` | `validate_od12_security.sql` (F: `T-TDD-03`, `T-TDD-04`) | **Implemented in draft** | `M06` views (`WI-RVC-001`) |
| **6. Admin model** | `wi_admin_op` (`LOGIN`, `NOINHERIT`, `SECURITY DEFINER` stale-lock recovery) | `01_create_roles.sql`, `03_grants_and_admin_functions.sql` | `validate_od12_security.sql` (G, H) | **Implemented in draft** | Direct `wi_admin_op` login test; `OD-16` |
| **7. Security validation** | Repeatable positive/negative suite | `validate_od12_security.sql` | Full suite (`A`–`J`) | **Implemented in draft** | Scratch execution & verification |
