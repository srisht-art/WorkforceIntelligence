"""P2-4: TD-04 single-ACID-transaction publication orchestrator (wi_pub_svc)."""

from sqlalchemy import text
from sqlalchemy.engine import Engine

from workforce_intelligence.db.lock import locked_write_transaction
from workforce_intelligence.publication.aggregator import AggregateBundle


def publish_snapshot(
    engine: Engine,
    actor: str,
    job_id: int,
    batch_id: int,
    bundle: AggregateBundle,
    source_version_ref: str,
    processing_version_ref: str,
    reporting_dataset_version: str,
    canonical_content_hash: str,
    validation_outcome: str = "PASSED",
    privacy_validation_outcome: str = "PASSED",
) -> int:
    """Publish snapshot, manifest, all 4 agg_* tables, eligibility, pointer, and audit_log in one ACID tx."""
    if validation_outcome != "PASSED" or privacy_validation_outcome != "PASSED":
        raise ValueError("Publication blocked: validation_outcome and privacy_validation_outcome must be PASSED")
    bundle.validate_non_empty()

    with locked_write_transaction(engine, actor) as conn:
        existing = conn.execute(
            text("SELECT snapshot_id, is_eligible_for_reporting FROM wi_pub.published_snapshot WHERE job_id = :jid"),
            {"jid": job_id},
        ).fetchone()
        if existing is not None:
            if existing[1] is True:
                return int(existing[0])
            raise RuntimeError(f"Existing incomplete/ineligible snapshot {existing[0]} for job_id={job_id}")

        snapshot_id = conn.execute(
            text("""
                INSERT INTO wi_pub.published_snapshot (job_id, batch_id, is_eligible_for_reporting)
                VALUES (:jid, :bid, FALSE)
                RETURNING snapshot_id
            """),
            {"jid": job_id, "bid": batch_id},
        ).scalar_one()

        conn.execute(
            text("""
                INSERT INTO wi_pub.publication_manifest
                    (snapshot_id, source_version_ref, processing_version_ref, reporting_dataset_version,
                     validation_outcome, privacy_validation_outcome, canonical_content_hash)
                VALUES (:sid, :sv, :pv, :rv, :vo, :po, :ch)
            """),
            {
                "sid": snapshot_id, "sv": source_version_ref, "pv": processing_version_ref,
                "rv": reporting_dataset_version, "vo": validation_outcome,
                "po": privacy_validation_outcome, "ch": canonical_content_hash,
            },
        )

        for r in bundle.workforce_overview:
            conn.execute(
                text("""
                    INSERT INTO wi_report.agg_workforce_overview
                        (snapshot_id, department, job_level, gender, age_band, headcount,
                         attrition_yes_count, attrition_no_count, attrition_share_pct)
                    VALUES (:sid, :department, :job_level, :gender, :age_band, :headcount,
                            :attrition_yes_count, :attrition_no_count, :attrition_share_pct)
                """),
                {"sid": snapshot_id, **r},
            )

        for r in bundle.attrition_patterns:
            conn.execute(
                text("""
                    INSERT INTO wi_report.agg_attrition_patterns
                        (snapshot_id, department, job_role, gender, age_band, tenure_band, headcount,
                         attrition_yes_count, attrition_no_count, attrition_share_pct)
                    VALUES (:sid, :department, :job_role, :gender, :age_band, :tenure_band, :headcount,
                            :attrition_yes_count, :attrition_no_count, :attrition_share_pct)
                """),
                {"sid": snapshot_id, **r},
            )

        for r in bundle.compensation_performance:
            conn.execute(
                text("""
                    INSERT INTO wi_report.agg_compensation_performance
                        (snapshot_id, department, job_role, performance_rating, eligible_employee_count,
                         sum_monthly_income, mean_monthly_income, median_monthly_income)
                    VALUES (:sid, :department, :job_role, :performance_rating, :eligible_employee_count,
                            :sum_monthly_income, :mean_monthly_income, :median_monthly_income)
                """),
                {"sid": snapshot_id, **r},
            )

        for r in bundle.tenure_career_development:
            conn.execute(
                text("""
                    INSERT INTO wi_report.agg_tenure_career_development
                        (snapshot_id, department, job_role, tenure_band, headcount,
                         sum_years_at_company, mean_years_at_company,
                         sum_years_since_last_promotion, mean_years_since_last_promotion)
                    VALUES (:sid, :department, :job_role, :tenure_band, :headcount,
                            :sum_years_at_company, :mean_years_at_company,
                            :sum_years_since_last_promotion, :mean_years_since_last_promotion)
                """),
                {"sid": snapshot_id, **r},
            )

        conn.execute(
            text("UPDATE wi_pub.published_snapshot SET is_eligible_for_reporting = TRUE WHERE snapshot_id = :sid"),
            {"sid": snapshot_id},
        )

        conn.execute(
            text("""
                INSERT INTO wi_pub.active_snapshot_pointer (pointer_id, active_snapshot_id, updated_by)
                VALUES (1, :sid, :actor)
                ON CONFLICT (pointer_id) DO UPDATE
                SET active_snapshot_id = EXCLUDED.active_snapshot_id,
                    updated_by = EXCLUDED.updated_by
            """),
            {"sid": snapshot_id, "actor": actor},
        )

        conn.execute(
            text("""
                INSERT INTO wi_audit.audit_log (event_type, actor, target_entity, target_id)
                VALUES ('SNAPSHOT_PUBLISHED', :actor, 'published_snapshot', :sid)
            """),
            {"actor": actor, "sid": snapshot_id},
        )

    return int(snapshot_id)
