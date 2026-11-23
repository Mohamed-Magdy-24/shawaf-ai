"""
Lint & Test Guard: SHAWAF AI Correction Order 5 Production Mock Data Purge.
Asserts that ai_analytics_page.dart and overview_page.dart contain zero prohibited
mock literals, fake metrics, or fabricated incident stories.
"""
import os
import re

REPO_ROOT = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
LIB_DIR = os.path.join(REPO_ROOT, "mobile-app", "lib")

def test_ai_analytics_page_contains_no_mock_literals():
    path = os.path.join(LIB_DIR, "features", "system", "presentation", "pages", "ai_analytics_page.dart")
    assert os.path.exists(path), f"File {path} must exist"
    with open(path, "r", encoding="utf-8") as f:
        content = f.read()

    prohibited = [
        "'total_today': 12",
        "'total_week': 48",
        "'total_month': 184",
        "98.4",
        "38.3",
        "26.7",
        "Ahmed Hassan",
        "Tariq Al-Mansoor",
        "Khaled Al-Ghamdi",
        "'uptime_percentage': 99.4",
        "'uptime_percentage': 98.7",
    ]
    for literal in prohibited:
        assert literal not in content, f"Prohibited mock literal found in ai_analytics_page.dart: {literal}"

def test_overview_page_contains_no_mock_literals():
    path = os.path.join(LIB_DIR, "features", "overview", "presentation", "pages", "overview_page.dart")
    assert os.path.exists(path), f"File {path} must exist"
    with open(path, "r", encoding="utf-8") as f:
        content = f.read()

    prohibited = [
        "3.6 ms",
        "3.6ms",
        "14m ago",
        "Ahmed Hassan",
        "EMP-1042",
        "Repeat Offender (4 in 7d)",
        "crane exclusion sweep radius",
        "98% AI confidence",
    ]
    for literal in prohibited:
        assert literal not in content, f"Prohibited mock literal found in overview_page.dart: {literal}"

def test_production_tree_contains_no_purged_mock_stories():
    prohibited_patterns = [
        re.compile(r"Ahmed Hassan"),
        re.compile(r"crane exclusion sweep"),
        re.compile(r"Repeat Offender \(4 in 7d\)"),
    ]
    for root, _, files in os.walk(LIB_DIR):
        for file in files:
            if file.endswith(".dart"):
                full_path = os.path.join(root, file)
                with open(full_path, "r", encoding="utf-8") as f:
                    content = f.read()
                for pattern in prohibited_patterns:
                    assert not pattern.search(content), f"File {full_path} contains prohibited pattern: {pattern.pattern}"
