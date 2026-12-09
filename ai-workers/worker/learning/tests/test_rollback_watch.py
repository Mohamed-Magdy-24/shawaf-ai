"""The rollback watch step: one authenticated POST, the server's answer
returned verbatim, honest exit codes."""

import json

import pytest

from worker.learning import rollback_watch
from worker.learning.rollback_watch import ROLLBACK_CHECK_PATH, main, run_rollback_check


def test_run_rollback_check_posts_to_the_watch_path():
    seen = {}

    def fake_post(url, token, payload):
        seen.update(url=url, token=token, payload=payload)
        return {"rolled_back": False, "reason": "no rollback watch is open"}

    answer = run_rollback_check("http://edged:8080/", "tok", post=fake_post)
    assert answer["rolled_back"] is False
    assert seen["url"] == "http://edged:8080" + ROLLBACK_CHECK_PATH
    assert seen["token"] == "tok"
    assert seen["payload"] == {}


def test_run_rollback_check_requires_configuration():
    with pytest.raises(ValueError):
        run_rollback_check("", "tok", post=lambda *a: {})
    with pytest.raises(ValueError):
        run_rollback_check("http://edged:8080", "", post=lambda *a: {})


def test_main_prints_the_answer_and_exits_zero(monkeypatch, capsys):
    monkeypatch.setattr(
        rollback_watch, "run_rollback_check",
        lambda base, token: {"rolled_back": True, "reason": "false-alarm rate regressed"},
    )
    code = main(["--api-base", "http://edged:8080", "--token", "tok"])
    assert code == 0  # a rollback is the watch working, not a failure
    assert json.loads(capsys.readouterr().out)["rolled_back"] is True


def test_main_reports_transport_errors(monkeypatch, capsys):
    def boom(base, token):
        raise RuntimeError("connection refused")

    monkeypatch.setattr(rollback_watch, "run_rollback_check", boom)
    code = main(["--api-base", "http://edged:8080", "--token", "tok"])
    assert code == 1
    assert "error" in capsys.readouterr().err
