"""Every migration must reach a fresh install: the local compose file and the Windows provisioning script
apply migrations by explicit list, so a new file that is not listed there never reaches the user's database."""
import re
from pathlib import Path

ROOT = Path(__file__).resolve().parents[1]
MIGRATIONS = sorted(p.name for p in (ROOT / "backend/internal/infrastructure/postgres/migrations").glob("*.sql"))


def test_every_migration_is_in_compose_or_provision_script():
    compose = (ROOT / "deploy/docker-compose.local.yml").read_text()
    ps1 = (ROOT / "deploy/windows/provision-local.ps1").read_text()
    # 00001-00016 reach a fresh database through the base image or earlier steps; later files must be listed in both places.
    late = [m for m in MIGRATIONS if int(re.match(r"(\d+)", m).group(1)) >= 17]
    assert late, "no migrations found"
    missing = [m for m in late if m not in compose or m not in ps1]
    assert not missing, f"migrations not wired into deploy files: {missing}"
