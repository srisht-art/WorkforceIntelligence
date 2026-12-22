-- =============================================================================
-- Migration: M02__create_ingestion_tables.sql
-- Purpose:   Create ingestion foundation tables (ingestion_batch, source_record).
-- Authority: WI-DBD-001 v0.3 §6.1–6.2, PRD v1.7 §6.1–6.3, TDD v0.1 §6.X
-- Depends:   M01__create_schemas.sql
-- =============================================================================

BEGIN;

CREATE TABLE IF NOT EXISTS wi_ingest.ingestion_batch (
    batch_id               BIGINT GENERATED ALWAYS AS IDENTITY PRIMARY KEY,
    source_filename        TEXT        NOT NULL,
    source_checksum_sha256 CHAR(64)    NOT NULL,
    file_size_bytes        BIGINT      NOT NULL,
    record_count_raw       INTEGER     NOT NULL,
    ingested_at            TIMESTAMPTZ NOT NULL DEFAULT now(),
    ingested_by            TEXT        NOT NULL,

    CONSTRAINT chk_ingestion_batch_checksum_hex
        CHECK (source_checksum_sha256 ~ '^[0-9a-f]{64}$'),
    CONSTRAINT chk_ingestion_batch_file_size
        CHECK (file_size_bytes >= 0),
    CONSTRAINT chk_ingestion_batch_record_count
        CHECK (record_count_raw >= 0)
);

COMMENT ON TABLE wi_ingest.ingestion_batch IS 'Tracks each source CSV ingestion attempt, file metadata, and SHA-256 checksum.';

CREATE TABLE IF NOT EXISTS wi_ingest.source_record (
    source_record_id  BIGINT GENERATED ALWAYS AS IDENTITY PRIMARY KEY,
    batch_id          BIGINT   NOT NULL,
    source_row_number INTEGER  NOT NULL,
    employee_number   TEXT     NULL, -- Nullable if source row is malformed; private boundary only
    raw_payload       JSONB    NOT NULL,
    row_hash_sha256   CHAR(64) NOT NULL,

    CONSTRAINT fk_source_record_batch
        FOREIGN KEY (batch_id)
        REFERENCES wi_ingest.ingestion_batch (batch_id)
        ON DELETE RESTRICT,

    CONSTRAINT chk_source_record_row_number
        CHECK (source_row_number >= 1),
    CONSTRAINT chk_source_record_row_hash_hex
        CHECK (row_hash_sha256 ~ '^[0-9a-f]{64}$'),

    CONSTRAINT uq_source_record_batch_row
        UNIQUE (batch_id, source_row_number),
    -- Supports composite FK from wi_process.processing_outcome to guarantee batch consistency (DB-01)
    CONSTRAINT uq_source_record_id_batch
        UNIQUE (source_record_id, batch_id)
);

COMMENT ON TABLE wi_ingest.source_record IS 'Immutable raw source rows belonging to an ingestion batch. Contains EmployeeNumber (confidential).';

CREATE INDEX IF NOT EXISTS idx_source_record_batch_emp
    ON wi_ingest.source_record (batch_id, employee_number);

-- AUD-11: Enforce immutability of raw source_record rows (INSERT permitted; UPDATE/DELETE blocked)
CREATE OR REPLACE FUNCTION wi_ingest.fn_source_record_immutable()
RETURNS TRIGGER
LANGUAGE plpgsql
AS $$
BEGIN
    RAISE EXCEPTION 'wi_ingest.source_record is immutable; % is not permitted', TG_OP;
END;
$$;

DROP TRIGGER IF EXISTS trg_source_record_immutable ON wi_ingest.source_record;
CREATE TRIGGER trg_source_record_immutable
    BEFORE UPDATE OR DELETE ON wi_ingest.source_record
    FOR EACH ROW
    EXECUTE FUNCTION wi_ingest.fn_source_record_immutable();

COMMIT;

-- =============================================================================
-- Rollback Guidance:
--   DROP TABLE IF EXISTS wi_ingest.source_record;
--   DROP TABLE IF EXISTS wi_ingest.ingestion_batch;
-- =============================================================================
