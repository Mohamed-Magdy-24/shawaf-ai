"""Attack round 2: backup files must not be world-readable and a restore must not run unverified."""
import os, subprocess, pathlib

ROOT = pathlib.Path(__file__).resolve().parents[2]


def test_backup_loop_sets_private_umask():
    text = (ROOT / "deploy/backup/backup-loop.sh").read_text()
    assert "umask 077" in text.split("mkdir -p")[0]


def test_restore_refuses_dump_without_checksum(tmp_path):
    dump = tmp_path / "x.dump"
    dump.write_bytes(b"not a real dump")
    bindir = tmp_path / "bin"
    bindir.mkdir()
    for tool in ("pg_restore", "psql"):  # fakes: a refusal must happen before either is used for real
        (bindir / tool).write_text("#!/bin/sh\necho CALLED-$0 >> %s\nexit 0\n" % (tmp_path / "called"))
        (bindir / tool).chmod(0o755)
    env = dict(os.environ, PATH=f"{bindir}:{os.environ['PATH']}")
    r = subprocess.run(["sh", str(ROOT / "deploy/backup/restore.sh"), "restore", str(dump)], env=env, capture_output=True, text=True)
    assert r.returncode != 0 and "refusing" in r.stdout
    assert not (tmp_path / "called").exists()
    # verify mode (scratch database only) is still allowed without a checksum file
    r2 = subprocess.run(["sh", str(ROOT / "deploy/backup/restore.sh"), "verify", str(dump)], env=env, capture_output=True, text=True)
    assert "refusing" not in r2.stdout
