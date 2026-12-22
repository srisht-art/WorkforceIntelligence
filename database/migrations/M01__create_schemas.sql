-- =============================================================================
-- Migration: M01__create_schemas.sql
-- Purpose:   Create the five-schema PostgreSQL architecture for Workforce
--            Intelligence – HR Analytics Platform.
-- Authority: WI-DBD-001 v0.3, TDD v0.1 §X.X.1
-- Note:      Role creation and grants are intentionally excluded and isolated
--            in database/pending/M01_roles_pending.sql pending OD-12.
-- =============================================================================

BEGIN;

CREATE SCHEMA IF NOT EXISTS wi_ingest;
COMMENT ON SCHEMA wi_ingest IS 'Private schema for raw ingestion batches and immutable source rows.';

CREATE SCHEMA IF NOT EXISTS wi_process;
COMMENT ON SCHEMA wi_process IS 'Private schema for processing jobs, duplicate groups, and record outcomes.';

CREATE SCHEMA IF NOT EXISTS wi_pub;
COMMENT ON SCHEMA wi_pub IS 'Private/control schema for published snapshots, manifests, and refresh control.';

CREATE SCHEMA IF NOT EXISTS wi_audit;
COMMENT ON SCHEMA wi_audit IS 'Private schema for operational audit logs and concurrency locks.';

CREATE SCHEMA IF NOT EXISTS wi_report;
COMMENT ON SCHEMA wi_report IS 'Public reporting schema for privacy-approved aggregate views/tables (WI-RVC-001).';

-- Revoke default PUBLIC schema creation/usage where applicable
REVOKE ALL ON SCHEMA wi_ingest, wi_process, wi_pub, wi_audit, wi_report FROM PUBLIC;

COMMIT;

-- =============================================================================
-- Rollback Guidance (manual, non-destructive only if empty):
--   DROP SCHEMA IF EXISTS wi_report, wi_audit, wi_pub, wi_process, wi_ingest;
-- =============================================================================
