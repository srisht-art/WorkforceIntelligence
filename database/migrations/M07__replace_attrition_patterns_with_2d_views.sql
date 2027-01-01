-- =============================================================================
-- M07: Replace 5-D vw_attrition_patterns with 2-D Attrition Views (WI-RVC-001)
-- =============================================================================

BEGIN;

CREATE TABLE IF NOT EXISTS wi_report.agg_attrition_by_role (
    snapshot_id         BIGINT        NOT NULL REFERENCES wi_pub.published_snapshot (snapshot_id) ON DELETE RESTRICT,
    department          TEXT          NOT NULL,
    job_role            TEXT          NOT NULL,
    headcount           BIGINT        NULL,
    attrition_yes_count BIGINT        NULL,
    attrition_no_count  BIGINT        NULL,
    attrition_share_pct NUMERIC(5,2)  NULL,

    CONSTRAINT pk_agg_attrition_by_role PRIMARY KEY (snapshot_id, department, job_role),
    CONSTRAINT chk_agg_ar_nonneg CHECK (
        (headcount IS NULL OR headcount >= 0)
        AND (attrition_yes_count IS NULL OR attrition_yes_count >= 0)
        AND (attrition_no_count IS NULL OR attrition_no_count >= 0)
    )
);

CREATE TABLE IF NOT EXISTS wi_report.agg_attrition_by_tenure (
    snapshot_id         BIGINT        NOT NULL REFERENCES wi_pub.published_snapshot (snapshot_id) ON DELETE RESTRICT,
    department          TEXT          NOT NULL,
    tenure_band         TEXT          NOT NULL,
    headcount           BIGINT        NULL,
    attrition_yes_count BIGINT        NULL,
    attrition_no_count  BIGINT        NULL,
    attrition_share_pct NUMERIC(5,2)  NULL,

    CONSTRAINT pk_agg_attrition_by_tenure PRIMARY KEY (snapshot_id, department, tenure_band),
    CONSTRAINT chk_agg_at_nonneg CHECK (
        (headcount IS NULL OR headcount >= 0)
        AND (attrition_yes_count IS NULL OR attrition_yes_count >= 0)
        AND (attrition_no_count IS NULL OR attrition_no_count >= 0)
    )
);

ALTER TABLE wi_report.agg_attrition_by_role OWNER TO wi_db_owner;
ALTER TABLE wi_report.agg_attrition_by_tenure OWNER TO wi_db_owner;

CREATE OR REPLACE VIEW wi_report.vw_workforce_overview
WITH (security_barrier = true) AS
SELECT a.snapshot_id, a.department, a.job_level, a.gender, a.age_band,
       a.headcount, a.attrition_yes_count, a.attrition_no_count, a.attrition_share_pct
FROM wi_report.agg_workforce_overview a
JOIN wi_pub.published_snapshot ps ON ps.snapshot_id = a.snapshot_id
JOIN wi_pub.active_snapshot_pointer p ON p.active_snapshot_id = a.snapshot_id AND p.pointer_id = 1
WHERE ps.is_eligible_for_reporting IS TRUE;

CREATE OR REPLACE VIEW wi_report.vw_attrition_by_role
WITH (security_barrier = true) AS
SELECT a.snapshot_id, a.department, a.job_role,
       a.headcount, a.attrition_yes_count, a.attrition_no_count, a.attrition_share_pct
FROM wi_report.agg_attrition_by_role a
JOIN wi_pub.published_snapshot ps ON ps.snapshot_id = a.snapshot_id
JOIN wi_pub.active_snapshot_pointer p ON p.active_snapshot_id = a.snapshot_id AND p.pointer_id = 1
WHERE ps.is_eligible_for_reporting IS TRUE;

CREATE OR REPLACE VIEW wi_report.vw_attrition_by_tenure
WITH (security_barrier = true) AS
SELECT a.snapshot_id, a.department, a.tenure_band,
       a.headcount, a.attrition_yes_count, a.attrition_no_count, a.attrition_share_pct
FROM wi_report.agg_attrition_by_tenure a
JOIN wi_pub.published_snapshot ps ON ps.snapshot_id = a.snapshot_id
JOIN wi_pub.active_snapshot_pointer p ON p.active_snapshot_id = a.snapshot_id AND p.pointer_id = 1
WHERE ps.is_eligible_for_reporting IS TRUE;

CREATE OR REPLACE VIEW wi_report.vw_compensation_performance
WITH (security_barrier = true) AS
SELECT a.snapshot_id, a.department, a.job_role, a.performance_rating,
       a.eligible_employee_count, a.mean_monthly_income, a.median_monthly_income
FROM wi_report.agg_compensation_performance a
JOIN wi_pub.published_snapshot ps ON ps.snapshot_id = a.snapshot_id
JOIN wi_pub.active_snapshot_pointer p ON p.active_snapshot_id = a.snapshot_id AND p.pointer_id = 1
WHERE ps.is_eligible_for_reporting IS TRUE;

CREATE OR REPLACE VIEW wi_report.vw_tenure_career_development
WITH (security_barrier = true) AS
SELECT a.snapshot_id, a.department, a.job_role, a.tenure_band,
       a.headcount, a.mean_years_at_company, a.mean_years_since_last_promotion
FROM wi_report.agg_tenure_career_development a
JOIN wi_pub.published_snapshot ps ON ps.snapshot_id = a.snapshot_id
JOIN wi_pub.active_snapshot_pointer p ON p.active_snapshot_id = a.snapshot_id AND p.pointer_id = 1
WHERE ps.is_eligible_for_reporting IS TRUE;

ALTER VIEW wi_report.vw_workforce_overview OWNER TO wi_db_owner;
ALTER VIEW wi_report.vw_attrition_by_role OWNER TO wi_db_owner;
ALTER VIEW wi_report.vw_attrition_by_tenure OWNER TO wi_db_owner;
ALTER VIEW wi_report.vw_compensation_performance OWNER TO wi_db_owner;
ALTER VIEW wi_report.vw_tenure_career_development OWNER TO wi_db_owner;

CREATE OR REPLACE FUNCTION wi_pub.fn_guard_active_pointer_m07()
RETURNS TRIGGER
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = pg_catalog, wi_pub, wi_report
AS $$
BEGIN
    IF NOT EXISTS (SELECT 1 FROM wi_report.agg_attrition_by_role WHERE snapshot_id = NEW.active_snapshot_id)
       OR NOT EXISTS (SELECT 1 FROM wi_report.agg_attrition_by_tenure WHERE snapshot_id = NEW.active_snapshot_id) THEN
        RAISE EXCEPTION 'Active pointer cannot reference pre-M07 snapshot_id=%', NEW.active_snapshot_id;
    END IF;
    RETURN NEW;
END;
$$;

ALTER FUNCTION wi_pub.fn_guard_active_pointer_m07() OWNER TO wi_db_owner;
DROP TRIGGER IF EXISTS trg_guard_active_pointer_m07 ON wi_pub.active_snapshot_pointer;
CREATE TRIGGER trg_guard_active_pointer_m07
BEFORE INSERT OR UPDATE ON wi_pub.active_snapshot_pointer
FOR EACH ROW EXECUTE FUNCTION wi_pub.fn_guard_active_pointer_m07();

-- Retire 5-D vw_attrition_patterns and restrict agg_attrition_patterns
DO $$
BEGIN
    IF to_regclass('wi_report.vw_attrition_patterns') IS NOT NULL THEN
        REVOKE ALL ON wi_report.vw_attrition_patterns FROM PUBLIC, wi_report_reader, wi_ingest_svc, wi_process_svc, wi_pub_svc;
    END IF;
END $$;
DROP VIEW IF EXISTS wi_report.vw_attrition_patterns;
REVOKE ALL ON wi_report.agg_attrition_patterns FROM PUBLIC, wi_report_reader, wi_ingest_svc, wi_process_svc, wi_pub_svc;

GRANT SELECT, INSERT ON
    wi_report.agg_attrition_by_role,
    wi_report.agg_attrition_by_tenure
TO wi_pub_svc;

GRANT SELECT ON
    wi_report.vw_attrition_by_role,
    wi_report.vw_attrition_by_tenure
TO wi_report_reader;

COMMIT;
