# Run from the repo root. Applies additive demo fixes to an existing local database.
# No volume removal, reset, seed overwrite, or embedded password.
$ErrorActionPreference = 'Stop'
$files = @('00006_violation_event_link.sql', '00007_incident_operator_actor.sql')
foreach ($file in $files) {
    $path = Join-Path $PSScriptRoot "../backend/internal/infrastructure/postgres/migrations/$file"
    Get-Content -Raw $path | docker compose -f (Join-Path $PSScriptRoot '../deploy/docker-compose.local.yml') exec -T postgres sh -c 'psql -v ON_ERROR_STOP=1 -U "$POSTGRES_USER" -d "$POSTGRES_DB"'
    if ($LASTEXITCODE -ne 0) { throw "Migration failed: $file. Stop here and inspect the error." }
}
Write-Host 'Demo migrations applied. Rebuild/restart edged before testing.'
