"""P2-4: TD-04 single-ACID-transaction publication orchestrator (wi_pub_svc)."""

from dataclasses import dataclass
from sqlalchemy import text
from sqlalchemy.engine import Engine

from workforce_intelligence.db.lock import locked_write_transaction
from workforce_intelligence.publication.aggregator import AggregateBundle


from dataclasses import dataclass, field
import hashlib
import json
from sqlalchemy import text
from sqlalchemy.engine import Engine

from workforce_intelligence.db.lock import locked_write_transaction
from workforce_intelligence.publication.aggregator import AggregateBundle

_EVIDENCE_TOKEN = object()


def compute_bundle_digest(bundle: AggregateBundle) -> str:
    payload = {
        "workforce_overview": bundle.workforce_overview,
        "attrition_by_role": bundle.attrition_by_role,
        "attrition_by_tenure": bundle.attrition_by_tenure,
        "compensation_performance": bundle.compensation_performance,
        "tenure_career_development": bundle.tenure_career_development,
    }
    raw = json.dumps(payload, sort_keys=True, default=str, separators=(",", ":")).encode("utf-8")
    return hashlib.sha256(raw).hexdigest()


@dataclass
class PublicationEvidence:
    """Mandatory, non-forgeable, one-time-consumable validation & privacy evidence."""

    job_id: int
    csv_checksum: str
    bundle_digest: str
    validation_outcome: str
    privacy_validation_outcome: str
    suppression_applied: bool
    t_priv_07_status: str = "BASELINE_FIRST_SNAPSHOT"
    _token: object = field(default=None, repr=False)
    consumed: bool = field(default=False, repr=False)

    def validate(self, expected_job_id: int, bundle: AggregateBundle) -> None:
        if self._token is not _EVIDENCE_TOKEN:
            raise ValueError("Publication blocked: forged or unverified PublicationEvidence")
        if self.consumed:
            raise ValueError("Publication blocked: PublicationEvidence has already been consumed")
        if self.job_id != expected_job_id:
            raise ValueError(f"Publication blocked: evidence job_id={self.job_id} != {expected_job_id}")
        if self.bundle_digest != compute_bundle_digest(bundle):
            raise ValueError("Publication blocked: evidence bundle_digest mismatch")
        if self.validation_outcome != "PASSED":
            raise ValueError("Publication blocked: validation_outcome must be PASSED")
        if self.privacy_validation_outcome != "PASSED":
            raise ValueError("Publication blocked: privacy_validation_outcome must be PASSED")
        if not self.suppression_applied:
            raise ValueError("Publication blocked: suppression_applied must be True")
        if self.t_priv_07_status not in ("BASELINE_FIRST_SNAPSHOT", "VERIFIED"):
            raise ValueError(f"Publication blocked: invalid t_priv_07_status={self.t_priv_07_status!r}")


def create_publication_evidence(
    job_id: int,
    csv_checksum: str,
    bundle: AggregateBundle,
    *,
    expected_checksum: str,
    csv_validated: bool,
    privacy_verified: bool,
    suppression_applied: bool,
    t_priv_07_status: str,
) -> PublicationEvidence:
    if csv_validated is not True or privacy_verified is not True or suppression_applied is not True:
        raise ValueError("Cannot create PublicationEvidence: validation, privacy, and suppression must all pass")
    if not expected_checksum or csv_checksum != expected_checksum:
        raise ValueError("Cannot create PublicationEvidence: csv_checksum does not match expected_checksum")
    if t_priv_07_status not in ("BASELINE_FIRST_SNAPSHOT", "VERIFIED"):
        raise ValueError(f"Cannot create PublicationEvidence: invalid t_priv_07_status={t_priv_07_status!r}")
    return PublicationEvidence(
        job_id=job_id,
        csv_checksum=csv_checksum,
        bundle_digest=compute_bundle_digest(bundle),
        validation_outcome="PASSED",
        privacy_validation_outcome="PASSED",
        suppression_applied=True,
        t_priv_07_status=t_priv_07_status,
        _token=_EVIDENCE_TOKEN,
    )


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
    evidence: PublicationEvidence,
) -> int:
    """Publish snapshot, manifest, all 4 agg_* tables, eligibility, pointer, and audit_log in one ACID tx."""
    if not isinstance(evidence, PublicationEvidence):
        raise TypeError("Publication blocked: evidence must be a PublicationEvidence instance")
    evidence.validate(job_id, bundle)
    bundle.validate_non_empty()

    with locked_write_transaction(engine, actor) as conn:
        existing = conn.execute(
            text("SELECT snapshot_id, is_eligible_for_reporting FROM wi_pub.published_snapshot WHERE job_id = :jid"),
            {"jid": job_id},
        ).fetchone()
        if existing is not None:
            if existing[1] is True:
                evidence.consumed = True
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
                "rv": reporting_dataset_version, "vo": evidence.validation_outcome,
                "po": evidence.privacy_validation_outcome, "ch": canonical_content_hash,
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

        for r in bundle.attrition_by_role:
            conn.execute(
                text("""
                    INSERT INTO wi_report.agg_attrition_by_role
                        (snapshot_id, department, job_role, headcount,
                         attrition_yes_count, attrition_no_count, attrition_share_pct)
                    VALUES (:sid, :department, :job_role, :headcount,
                            :attrition_yes_count, :attrition_no_count, :attrition_share_pct)
                """),
                {"sid": snapshot_id, **r},
            )

        for r in bundle.attrition_by_tenure:
            conn.execute(
                text("""
                    INSERT INTO wi_report.agg_attrition_by_tenure
                        (snapshot_id, department, tenure_band, headcount,
                         attrition_yes_count, attrition_no_count, attrition_share_pct)
                    VALUES (:sid, :department, :tenure_band, :headcount,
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

    evidence.consumed = True
    return int(snapshot_id)
