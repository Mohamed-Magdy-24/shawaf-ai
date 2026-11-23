# Local Windows provisioning

`provision-local.ps1` preserves an existing .env and database. It does not reset
operational data or delete cameras. Missing/placeholder existing DB/encryption
secrets cause a stop, not silent replacement. If values were genuinely lost,
they cannot safely be recreated automatically without an explicit migration.

The script backs up .env in .local-backups (contains secrets), copies existing
legacy aliases, generates only missing control/dispatcher secrets, validates,
disables the unused dispatcher login if present, lists known seeded login names
for review, rebuilds/recreates local services, and checks published ports/health.
It flags seeded usernames, not a full password-strength audit. It does not
rotate operator passwords or promise their current passwords are safe.

From PowerShell in the existing checkout, after reviewing the changes:

    git pull --ff-only
    powershell -NoProfile -ExecutionPolicy Bypass -File .\deploy\windows\provision-local.ps1
    docker compose --env-file .env -f .\deploy\docker-compose.local.yml ps
    Invoke-RestMethod http://127.0.0.1:8080/healthz

Do not run reset_local_demo.ps1 unless a separate deliberate data deletion is
wanted. Provisioning alone never clears existing records. Add real cameras using
the UI and start inference explicitly for only one trusted fixed-IP camera.

Verification scope: plain ASCII, PowerShell parser and PowerShell 7 Linux
ValidateOnly fixture tests passed. Windows PowerShell 5.1 and actual Docker
provisioning/recreation/port checks have NOT been executed by this test run.
The runtime shell command is transported as an LF file, following the already
Windows-tested reset helper pattern rather than nested native shell quoting.
