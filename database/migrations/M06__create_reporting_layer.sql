-- =============================================================================
-- Migration: M06__create_reporting_layer.sql
-- Purpose:   Create M06 Hybrid reporting layer in wi_report (4 aggregate
--            tables + 4 thin reporting views) per WI-AGG-001, WI-PUB-001,
--            and WI-RVC-001 v1.0.
-- Authority: OD-05, OD-06, TD-06 (Approved 2026-12-25)
-- Depends:   M05__create_publication_control.sql, OD-12 security baseline
-- Status:    REVIEW DRAFT — NOT EXECUTED
-- =============================================================================

\set ON_ERROR_STOP on

BEGIN;

-- ---------------------------------------------------------------------------
-- 1. Aggregate Tables (wi_report.agg_*)
-- ---------------------------------------------------------------------------
CREATE TABLE wi_report.agg_workforce_overview (
    snapshot_id          BIGINT        NOT NULL REFERENCES wi_pub.published_snapshot (snapshot_id) ON DELETE RESTRICT,
    department           TEXT          NOT NULL,
    job_level            INTEGER       NOT NULL,
    gender               TEXT          NOT NULL,
    age_band             TEXT          NOT NULL,
    headcount            BIGINT        NULL,
    attrition_yes_count  BIGINT        NULL,
    attrition_no_count   BIGINT        NULL,
    attrition_share_pct  NUMERIC(5,2)  NULL,

    CONSTRAINT chk_agg_wo_nonneg CHECK (
        (headcount IS NULL OR headcount >= 0)
        AND (attrition_yes_count IS NULL OR attrition_yes_count >= 0)
        AND (attrition_no_count IS NULL OR attrition_no_count >= 0)
        AND (attrition_share_pct IS NULL OR (attrition_share_pct >= 0 AND attrition_share_pct <= 100))
    ),
    CONSTRAINT uq_agg_workforce_overview_grain
        UNIQUE (snapshot_id, department, job_level, gender, age_band)
);

CREATE TABLE wi_report.agg_attrition_patterns (
    snapshot_id          BIGINT        NOT NULL REFERENCES wi_pub.published_snapshot (snapshot_id) ON DELETE RESTRICT,
    department           TEXT          NOT NULL,
    job_role             TEXT          NOT NULL,
    gender               TEXT          NOT NULL,
    age_band             TEXT          NOT NULL,
    tenure_band          TEXT          NOT NULL,
    headcount            BIGINT        NULL,
    attrition_yes_count  BIGINT        NULL,
    attrition_no_count   BIGINT        NULL,
    attrition_share_pct  NUMERIC(5,2)  NULL,

    CONSTRAINT chk_agg_ap_nonneg CHECK (
        (headcount IS NULL OR headcount >= 0)
        AND (attrition_yes_count IS NULL OR attrition_yes_count >= 0)
        AND (attrition_no_count IS NULL OR attrition_no_count >= 0)
        AND (attrition_share_pct IS NULL OR (attrition_share_pct >= 0 AND attrition_share_pct <= 100))
    ),
    CONSTRAINT uq_agg_attrition_patterns_grain
        UNIQUE (snapshot_id, department, job_role, gender, age_band, tenure_band)
);

CREATE TABLE wi_report.agg_compensation_performance (
    snapshot_id              BIGINT        NOT NULL REFERENCES wi_pub.published_snapshot (snapshot_id) ON DELETE RESTRICT,
    department               TEXT          NOT NULL,
    job_role                 TEXT          NOT NULL,
    performance_rating       INTEGER       NOT NULL,
    eligible_employee_count  BIGINT        NULL,
    sum_monthly_income       NUMERIC(14,2) NULL,
    mean_monthly_income      NUMERIC(12,2) NULL,
    median_monthly_income    NUMERIC(12,2) NULL,

    CONSTRAINT chk_agg_cp_nonneg CHECK (
        (eligible_employee_count IS NULL OR eligible_employee_count >= 0)
        AND (sum_monthly_income IS NULL OR sum_monthly_income >= 0)
        AND (mean_monthly_income IS NULL OR mean_monthly_income >= 0)
        AND (median_monthly_income IS NULL OR median_monthly_income >= 0)
    ),
    CONSTRAINT uq_agg_compensation_performance_grain
        UNIQUE (snapshot_id, department, job_role, performance_rating)
);

CREATE TABLE wi_report.agg_tenure_career_development (
    snapshot_id                    BIGINT        NOT NULL REFERENCES wi_pub.published_snapshot (snapshot_id) ON DELETE RESTRICT,
    department                     TEXT          NOT NULL,
    job_role                       TEXT          NOT NULL,
    tenure_band                    TEXT          NOT NULL,
    headcount                      BIGINT        NULL,
    sum_years_at_company           BIGINT        NULL,
    mean_years_at_company          NUMERIC(12,2) NULL,
    sum_years_since_last_promotion BIGINT        NULL,
    mean_years_since_last_promotion NUMERIC(12,2) NULL,

    CONSTRAINT chk_agg_tc_nonneg CHECK (
        (headcount IS NULL OR headcount >= 0)
        AND (sum_years_at_company IS NULL OR sum_years_at_company >= 0)
        AND (mean_years_at_company IS NULL OR mean_years_at_company >= 0)
        AND (sum_years_since_last_promotion IS NULL OR sum_years_since_last_promotion >= 0)
        AND (mean_years_since_last_promotion IS NULL OR mean_years_since_last_promotion >= 0)
    ),
    CONSTRAINT uq_agg_tenure_career_grain
        UNIQUE (snapshot_id, department, job_role, tenure_band)
);

-- ---------------------------------------------------------------------------
-- 2. Post-Publication Immutability Guard (SECURITY DEFINER + FOR SHARE)
--    - Owned by wi_db_owner with fixed search_path; PUBLIC EXECUTE revoked.
--    - FOR SHARE serializes aggregate writes against M05 eligibility flip.
--    - OD-06 suppression is enforced in Python Stage 1 before M05 PASSED/PASSED.
--    - sum_* columns remain private in agg_* and are excluded from vw_*.
-- ---------------------------------------------------------------------------
CREATE OR REPLACE FUNCTION wi_report.fn_guard_reporting_aggregates()
RETURNS TRIGGER
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = pg_catalog, wi_report, wi_pub, pg_temp
AS $$
DECLARE
    v_eligible BOOLEAN;
BEGIN
    IF TG_OP IN ('UPDATE', 'DELETE') THEN
        SELECT is_eligible_for_reporting INTO v_eligible
        FROM wi_pub.published_snapshot WHERE snapshot_id = OLD.snapshot_id FOR SHARE;
        IF v_eligible IS TRUE THEN
            RAISE EXCEPTION 'Published reporting aggregates for snapshot % are immutable', OLD.snapshot_id;
        END IF;
    END IF;

    IF TG_OP IN ('INSERT', 'UPDATE') THEN
        SELECT is_eligible_for_reporting INTO v_eligible
        FROM wi_pub.published_snapshot WHERE snapshot_id = NEW.snapshot_id FOR SHARE;
        IF v_eligible IS TRUE THEN
            RAISE EXCEPTION 'Cannot insert/move reporting aggregates into already-eligible snapshot %', NEW.snapshot_id;
        END IF;
    END IF;

    RETURN CASE WHEN TG_OP = 'DELETE' THEN OLD ELSE NEW END;
END;
$$;

CREATE TRIGGER trg_guard_agg_workforce_overview
    BEFORE INSERT OR UPDATE OR DELETE ON wi_report.agg_workforce_overview
    FOR EACH ROW EXECUTE FUNCTION wi_report.fn_guard_reporting_aggregates();

CREATE TRIGGER trg_guard_agg_attrition_patterns
    BEFORE INSERT OR UPDATE OR DELETE ON wi_report.agg_attrition_patterns
    FOR EACH ROW EXECUTE FUNCTION wi_report.fn_guard_reporting_aggregates();

CREATE TRIGGER trg_guard_agg_compensation_performance
    BEFORE INSERT OR UPDATE OR DELETE ON wi_report.agg_compensation_performance
    FOR EACH ROW EXECUTE FUNCTION wi_report.fn_guard_reporting_aggregates();

CREATE TRIGGER trg_guard_agg_tenure_career_development
    BEFORE INSERT OR UPDATE OR DELETE ON wi_report.agg_tenure_career_development
    FOR EACH ROW EXECUTE FUNCTION wi_report.fn_guard_reporting_aggregates();

-- ---------------------------------------------------------------------------
-- 3. Thin Reporting Views (Eligible Snapshots Only)
-- ---------------------------------------------------------------------------
CREATE OR REPLACE VIEW wi_report.vw_workforce_overview
WITH (security_barrier = true) AS
SELECT a.snapshot_id, a.department, a.job_level, a.gender, a.age_band,
       a.headcount, a.attrition_yes_count, a.attrition_no_count, a.attrition_share_pct
FROM wi_report.agg_workforce_overview a
JOIN wi_pub.published_snapshot ps ON ps.snapshot_id = a.snapshot_id
WHERE ps.is_eligible_for_reporting IS TRUE;

CREATE OR REPLACE VIEW wi_report.vw_attrition_patterns
WITH (security_barrier = true) AS
SELECT a.snapshot_id, a.department, a.job_role, a.gender, a.age_band, a.tenure_band,
       a.headcount, a.attrition_yes_count, a.attrition_no_count, a.attrition_share_pct
FROM wi_report.agg_attrition_patterns a
JOIN wi_pub.published_snapshot ps ON ps.snapshot_id = a.snapshot_id
WHERE ps.is_eligible_for_reporting IS TRUE;

CREATE OR REPLACE VIEW wi_report.vw_compensation_performance
WITH (security_barrier = true) AS
SELECT a.snapshot_id, a.department, a.job_role, a.performance_rating,
       a.eligible_employee_count, a.mean_monthly_income, a.median_monthly_income
FROM wi_report.agg_compensation_performance a
JOIN wi_pub.published_snapshot ps ON ps.snapshot_id = a.snapshot_id
WHERE ps.is_eligible_for_reporting IS TRUE;

CREATE OR REPLACE VIEW wi_report.vw_tenure_career_development
WITH (security_barrier = true) AS
SELECT a.snapshot_id, a.department, a.job_role, a.tenure_band,
       a.headcount, a.mean_years_at_company, a.mean_years_since_last_promotion
FROM wi_report.agg_tenure_career_development a
JOIN wi_pub.published_snapshot ps ON ps.snapshot_id = a.snapshot_id
WHERE ps.is_eligible_for_reporting IS TRUE;

-- ---------------------------------------------------------------------------
-- 4. Ownership & Least-Privilege Grants (OD-12)
-- ---------------------------------------------------------------------------
ALTER TABLE wi_report.agg_workforce_overview        OWNER TO wi_db_owner;
ALTER TABLE wi_report.agg_attrition_patterns        OWNER TO wi_db_owner;
ALTER TABLE wi_report.agg_compensation_performance  OWNER TO wi_db_owner;
ALTER TABLE wi_report.agg_tenure_career_development OWNER TO wi_db_owner;

ALTER FUNCTION wi_report.fn_guard_reporting_aggregates() OWNER TO wi_db_owner;
REVOKE ALL ON FUNCTION wi_report.fn_guard_reporting_aggregates() FROM PUBLIC;

ALTER VIEW wi_report.vw_workforce_overview          OWNER TO wi_db_owner;
ALTER VIEW wi_report.vw_attrition_patterns          OWNER TO wi_db_owner;
ALTER VIEW wi_report.vw_compensation_performance    OWNER TO wi_db_owner;
ALTER VIEW wi_report.vw_tenure_career_development   OWNER TO wi_db_owner;

GRANT USAGE ON SCHEMA wi_report TO wi_pub_svc, wi_report_reader;

GRANT SELECT, INSERT ON
    wi_report.agg_workforce_overview,
    wi_report.agg_attrition_patterns,
    wi_report.agg_compensation_performance,
    wi_report.agg_tenure_career_development
TO wi_pub_svc;

GRANT SELECT ON
    wi_report.vw_workforce_overview,
    wi_report.vw_attrition_patterns,
    wi_report.vw_compensation_performance,
    wi_report.vw_tenure_career_development
TO wi_report_reader;

COMMIT;
