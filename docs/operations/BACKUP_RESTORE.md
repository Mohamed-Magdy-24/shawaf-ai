# Backups and restore

## What happens by itself
The `backup` service writes a database backup to the `backups` folder (next to `deploy`) about 2 minutes
after the stack starts and then every 24 hours. It keeps the newest 14. Each file has a `.sha256` and is
checked as readable before it is kept. Watch it with `docker logs surv_backup`.

## What a backup does NOT contain
- **The photo key.** `EDGED_ENCRYPTION_KEY` in `.env` is not in any backup. Employee photos and saved
  camera passwords in the database are encrypted with it. Without that exact key a restored database
  cannot open them. Save a password-protected copy with `deploy\windows\backup-key.ps1 -To E:\` (a USB stick) and prove it opens with `-Check`. The key is never printed.
- **Evidence files** are not in the database dump, but the backup service also packs them into
  `shawaf_evidence_*.tar.gz` in the same folder (newest 3 kept). Restore one with `docker run --rm -v deploy_evidence_data:/e -v <backups folder>:/b alpine tar -xzf /b/<file> -C /e` (volume name may differ: `docker volume ls`).
- Copy the `backups` folder off this PC now and then. A backup on the same disk does not survive a dead disk.

## Check that a backup works (changes nothing real)
```powershell
powershell -ExecutionPolicy Bypass -File deploy\windows\backup-now.ps1 -Verify
```
It restores the newest backup into a throw-away database, prints row counts of the copy next to the live
database, and deletes the copy.

## Back up right now
```powershell
powershell -ExecutionPolicy Bypass -File deploy\windows\backup-now.ps1
```

## Restore (replaces the live database)
```powershell
docker compose -f deploy\docker-compose.local.yml stop edged ai-worker
powershell -ExecutionPolicy Bypass -File deploy\windows\backup-now.ps1 -Restore -File shawaf_YYYYMMDD_HHMMSSZ.dump
```
Type `RESTORE` when asked. Edged and the worker start again afterwards. Keep the same `.env` (same photo key).

## Self-test
`deploy\windows\selftest.ps1` makes a backup, restores it into a scratch database and prints PASS or FAIL.

## Status
Proven in the build sandbox with real pg_dump/pg_restore: dump, checksum, rotation (keeps newest N),
corrupt-file rejection, restore into a scratch database with equal row counts. NOT proven: the container
and the PowerShell wrappers (no Docker or Windows in the sandbox).
