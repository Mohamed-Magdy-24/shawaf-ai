"""One version number for the whole project. VERSION, pubspec.yaml and the app's built-in constant must agree,
and the release workflow must refuse a tag that does not match VERSION."""
import re
from pathlib import Path

ROOT = Path(__file__).resolve().parent.parent


def test_version_is_semver_and_agrees_everywhere():
    v = (ROOT / "VERSION").read_text().strip()
    assert re.fullmatch(r"\d+\.\d+\.\d+", v), v
    pub = re.search(r"(?m)^version: (\S+)$", (ROOT / "mobile-app/pubspec.yaml").read_text()).group(1)
    assert pub.split("+")[0] == v, (pub, v)
    dart = re.search(r"appVersion = '([^']+)'", (ROOT / "mobile-app/lib/core/app_version.dart").read_text()).group(1)
    assert dart == v, (dart, v)


def test_release_workflow_checks_tag_against_version():
    wf = (ROOT / ".github/workflows/release.yml").read_text()
    assert "cat VERSION" in wf and "does not match" in wf
