"""Static guards for the hardened local stack. These read the files; they do not start Docker."""
import re
from pathlib import Path

import yaml

ROOT = Path(__file__).resolve().parents[2]
COMPOSE = yaml.safe_load((ROOT / "deploy/docker-compose.local.yml").read_text())
SERVICES = COMPOSE["services"]


def test_edged_and_worker_run_non_root_after_evidence_init():
    for name in ("edged", "ai-worker"):
        assert SERVICES[name]["user"] == "10001:10001"
        assert SERVICES[name]["depends_on"]["evidence-init"]["condition"] == "service_completed_successfully"


def test_every_dockerfile_drops_to_a_non_root_user():
    for df in ("backend/Dockerfile", "ai-workers/Dockerfile", "ai-workers/Dockerfile.gpu", "deploy/camsim/Dockerfile"):
        text = (ROOT / df).read_text()
        users = re.findall(r"^USER\s+(\S+)", text, re.M)
        assert users and users[-1] not in ("root", "0", "0:0"), df


def test_images_are_pinned_by_digest():
    for name, svc in SERVICES.items():
        if "image" in svc:
            assert "@sha256:" in svc["image"], f"{name} image is not pinned"
    for df in ("backend/Dockerfile", "ai-workers/Dockerfile", "ai-workers/Dockerfile.gpu", "deploy/camsim/Dockerfile"):
        assert all("@sha256:" in l for l in re.findall(r"^FROM\s+(\S+)", (ROOT / df).read_text(), re.M) if "builder" not in l), df


def test_proxy_is_loopback_by_default_and_hardened():
    proxy = SERVICES["proxy"]
    assert proxy["ports"] == ["${PROXY_BIND:-127.0.0.1}:8443:8443"]
    assert proxy["read_only"] is True and proxy["cap_drop"] == ["ALL"]
    caddy = (ROOT / "deploy/caddy/Caddyfile.local").read_text()
    assert "tls internal" in caddy and "Content-Security-Policy" in caddy and "frame-ancestors 'none'" in caddy
    assert "object-src 'none'" in caddy and "*.map" in caddy


def test_edged_trusts_only_the_proxy_header_when_told_to():
    assert SERVICES["edged"]["environment"]["EDGED_TRUST_PROXY"] == "true"


def test_go2rtc_media_port_is_loopback_unless_lan_access_is_enabled():
    for p in SERVICES["go2rtc"]["ports"]:
        assert p.startswith("${GO2RTC_BIND:-127.0.0.1}:8555:8555")
    assert "127.0.0.1:8555" in SERVICES["go2rtc"]["environment"]["GO2RTC_WEBRTC_CANDIDATE"]


def test_backup_service_covers_database_and_evidence():
    b = SERVICES["backup"]
    assert "../backups:/backups" in b["volumes"] and "evidence_data:/evidence:ro" in b["volumes"]
    script = (ROOT / "deploy/backup/backup-loop.sh").read_text()
    assert "pg_dump -Fc" in script and "pg_restore --list" in script and "sha256sum" in script
    assert "tar -czf" in script
    assert "backups/" in (ROOT / ".gitignore").read_text()


def test_worker_has_cpu_and_memory_limits():
    w = SERVICES["ai-worker"]
    assert "WORKER_MEM_LIMIT" in str(w["mem_limit"]) and "WORKER_CPUS" in str(w["cpus"])


def test_windows_helper_scripts_exist():
    for s in ("enable-https", "enable-lan-access", "backup-now", "backup-key", "selftest"):
        assert (ROOT / f"deploy/windows/{s}.ps1").is_file(), s


def test_compose_has_no_duplicate_keys():
    # A duplicate key silently drops the first value (this once hid the evidence-init dependency).
    class Loader(yaml.SafeLoader):
        pass

    def construct(loader, node, deep=False):
        keys = [loader.construct_object(k) for k, _ in node.value]
        dup = {k for k in keys if keys.count(k) > 1}
        assert not dup, f"duplicate key {dup} near line {node.start_mark.line + 1}"
        return yaml.SafeLoader.construct_mapping(loader, node, deep)

    Loader.add_constructor(yaml.resolver.BaseResolver.DEFAULT_MAPPING_TAG, construct)
    yaml.load((ROOT / "deploy/docker-compose.local.yml").read_text(), Loader)
