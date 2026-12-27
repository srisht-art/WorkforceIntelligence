"""Unit tests for P2-6 Stage 3: CLI."""

import json
from pathlib import Path
from unittest.mock import MagicMock, patch

from workforce_intelligence.cli import main
from workforce_intelligence.orchestration.pipeline import EscalationRequiredError, PipelineResult


def test_cli_missing_csv_returns_exit_2(tmp_path: Path, capsys):
    rc = main(["--csv", str(tmp_path / "missing.csv")])
    assert rc == 2
    assert "CSV file not found" in capsys.readouterr().err


@patch("workforce_intelligence.cli.run_pipeline")
@patch("workforce_intelligence.cli.create_service_engine")
@patch("workforce_intelligence.cli.Settings")
def test_cli_happy_path_outputs_independent_statuses(mock_settings, mock_engine, mock_run, tmp_path: Path, capsys):
    csv_file = tmp_path / "data.csv"
    csv_file.write_text("a\n1\n", encoding="utf-8")
    mock_engine.return_value = MagicMock()
    mock_run.return_value = PipelineResult(
        job_id=10,
        batch_id=20,
        processing_status="SUCCESS",
        publication_status="COMMITTED",
        snapshot_id=30,
        refresh_status="IN_PROGRESS",
        refresh_id=40,
    )

    rc = main(["--csv", str(csv_file), "--semantic-model-id", "model-1", "--force-rerun"])
    assert rc == 0
    out = json.loads(capsys.readouterr().out)
    assert out["processing_status"] == "SUCCESS"
    assert out["publication_status"] == "COMMITTED"
    assert out["refresh_status"] == "IN_PROGRESS"


@patch("workforce_intelligence.cli.run_pipeline")
@patch("workforce_intelligence.cli.create_service_engine")
@patch("workforce_intelligence.cli.Settings")
def test_cli_escalation_returns_exit_1(mock_settings, mock_engine, mock_run, tmp_path: Path):
    csv_file = tmp_path / "data.csv"
    csv_file.write_text("a\n1\n", encoding="utf-8")
    mock_engine.return_value = MagicMock()
    mock_run.side_effect = EscalationRequiredError("pointer mismatch")

    rc = main(["--csv", str(csv_file)])
    assert rc == 1
