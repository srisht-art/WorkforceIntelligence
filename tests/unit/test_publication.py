"""Unit tests for P2-4 aggregator and TD-04 publisher."""

from unittest.mock import MagicMock
import pytest

from workforce_intelligence.publication.aggregator import AggregateBundle, build_aggregates
from workforce_intelligence.publication.publisher import PublicationEvidence, create_publication_evidence, publish_snapshot


def _sample_records() -> list[dict]:
    return [
        {
            "Department": "Sales", "JobLevel": 2, "Gender": "Female", "Age": 34,
            "JobRole": "Sales Executive", "Attrition": "Yes", "MonthlyIncome": "5000.00",
            "PerformanceRating": 3, "YearsAtCompany": 5, "YearsSinceLastPromotion": 1,
        },
        {
            "Department": "Sales", "JobLevel": 2, "Gender": "Female", "Age": 34,
            "JobRole": "Sales Executive", "Attrition": "No", "MonthlyIncome": "7000.00",
            "PerformanceRating": 3, "YearsAtCompany": 5, "YearsSinceLastPromotion": 1,
        },
    ]


def test_build_aggregates_reconciles_counts_and_income():
    bundle = build_aggregates(_sample_records())
    assert len(bundle.workforce_overview) == 1
    wo = bundle.workforce_overview[0]
    assert wo["headcount"] == wo["attrition_yes_count"] + wo["attrition_no_count"] == 2
    assert str(wo["attrition_share_pct"]) == "50.00"
    cp = bundle.compensation_performance[0]
    assert str(cp["mean_monthly_income"]) == "6000.00"
    assert str(cp["median_monthly_income"]) == "6000.00"


def test_empty_aggregate_dataset_rejected():
    with pytest.raises(ValueError, match="Empty aggregate dataset"):
        AggregateBundle([], [], [], [], []).validate_non_empty()


def test_publish_snapshot_blocks_failed_privacy_gate():
    bundle = build_aggregates(_sample_records())
    with pytest.raises(ValueError, match="forged or unverified"):
        publish_snapshot(
            MagicMock(), "actor", 1, 1, bundle, "s1", "p1", "r1", "a" * 64,
            PublicationEvidence(1, "a" * 64, "bad", "PASSED", "PASSED", True),
        )


def test_publish_snapshot_success_path():
    bundle = build_aggregates(_sample_records())
    conn = MagicMock()
    # 1: lease FOR SHARE, 2: existing snapshot (None), 3: insert published_snapshot (scalar_one=42),
    # 4: manifest, 5-8: 4 agg_* inserts, 9: eligibility TRUE, 10: pointer, 11: audit_log
    r_lease = MagicMock(); r_lease.fetchone.return_value = (1,)
    r_exist = MagicMock(); r_exist.fetchone.return_value = None
    r_snap = MagicMock(); r_snap.scalar_one.return_value = 42
    conn.execute.side_effect = [r_lease, r_exist, r_snap] + [MagicMock() for _ in range(9)]
    engine = MagicMock()
    engine.begin.return_value.__enter__.return_value = conn

    ev = create_publication_evidence(
        10, "a" * 64, bundle,
        expected_checksum="a" * 64, csv_validated=True, privacy_verified=True,
        suppression_applied=True, t_priv_07_status="BASELINE_FIRST_SNAPSHOT",
    )
    sid = publish_snapshot(engine, "actor", 10, 20, bundle, "s1", "p1", "r1", "a" * 64, ev)
    assert sid == 42
    assert sid == 42
    assert conn.execute.call_count == 12


def test_publish_snapshot_idempotent_retry_returns_existing():
    bundle = build_aggregates(_sample_records())
    conn = MagicMock()
    r_lease = MagicMock(); r_lease.fetchone.return_value = (1,)
    r_exist = MagicMock(); r_exist.fetchone.return_value = (99, True)
    conn.execute.side_effect = [r_lease, r_exist]
    engine = MagicMock()
    engine.begin.return_value.__enter__.return_value = conn

    ev = create_publication_evidence(
        10, "a" * 64, bundle,
        expected_checksum="a" * 64, csv_validated=True, privacy_verified=True,
        suppression_applied=True, t_priv_07_status="BASELINE_FIRST_SNAPSHOT",
    )
    sid = publish_snapshot(engine, "actor", 10, 20, bundle, "s1", "p1", "r1", "a" * 64, ev)
    assert sid == 99
    assert sid == 99
    assert conn.execute.call_count == 2


def test_publish_snapshot_mid_tx_failure_propagates_for_rollback():
    bundle = build_aggregates(_sample_records())
    conn = MagicMock()
    r_lease = MagicMock(); r_lease.fetchone.return_value = (1,)
    r_exist = MagicMock(); r_exist.fetchone.return_value = None
    r_snap = MagicMock(); r_snap.scalar_one.return_value = 42
    conn.execute.side_effect = [r_lease, r_exist, r_snap, RuntimeError("DB error mid-publication")]
    engine = MagicMock()
    engine.begin.return_value.__enter__.return_value = conn

    ev = create_publication_evidence(
        10, "a" * 64, bundle,
        expected_checksum="a" * 64, csv_validated=True, privacy_verified=True,
        suppression_applied=True, t_priv_07_status="BASELINE_FIRST_SNAPSHOT",
    )
    with pytest.raises(RuntimeError, match="DB error mid-publication"):
        publish_snapshot(engine, "actor", 10, 20, bundle, "s1", "p1", "r1", "a" * 64, ev)
    assert ev.consumed is False
    assert engine.begin.return_value.__exit__.called


def test_create_publication_evidence_rejects_unvalidated_or_mismatched_checksum():
    bundle = build_aggregates(_sample_records())
    with pytest.raises(ValueError, match="validation, privacy, and suppression must all pass"):
        create_publication_evidence(
            10, "a" * 64, bundle,
            expected_checksum="a" * 64, csv_validated=False, privacy_verified=True,
            suppression_applied=True, t_priv_07_status="BASELINE_FIRST_SNAPSHOT",
        )
    with pytest.raises(ValueError, match="does not match expected_checksum"):
        create_publication_evidence(
            10, "a" * 64, bundle,
            expected_checksum="b" * 64, csv_validated=True, privacy_verified=True,
            suppression_applied=True, t_priv_07_status="BASELINE_FIRST_SNAPSHOT",
        )
    with pytest.raises(ValueError, match="invalid t_priv_07_status"):
        create_publication_evidence(
            10, "a" * 64, bundle,
            expected_checksum="a" * 64, csv_validated=True, privacy_verified=True,
            suppression_applied=True, t_priv_07_status="UNVERIFIED",
        )
