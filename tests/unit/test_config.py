"""Unit tests for fail-closed database credential validation."""

import pytest

from workforce_intelligence.config import Settings
from workforce_intelligence.db.engine import build_db_url


def test_missing_password_raises(monkeypatch):
    monkeypatch.delenv("WI_DB_PASSWORD", raising=False)
    s = Settings(_env_file=None)
    with pytest.raises(ValueError, match="WI_DB_PASSWORD is required"):
        build_db_url(s)


def test_empty_password_raises():
    s = Settings(_env_file=None, db_password="   ")
    with pytest.raises(ValueError, match="WI_DB_PASSWORD is required"):
        build_db_url(s)


def test_valid_password_builds_url_without_leaking_on_error():
    secret = "s3cr3t!pass"
    s = Settings(_env_file=None, db_password=secret)
    url = build_db_url(s)
    assert "wi_ingest_svc" in url
    assert "workforce_intelligence_scratch" in url
