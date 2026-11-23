# Destructive LOCAL demo reset. Never uses down -v, prune, or deletes host directories.
[CmdletBinding()]
param([switch]$ConfirmLocalDataDeletion, [string]$RtspUrl = '', [string]$CameraId = 'real_camera_01', [string]$SiteId = '11111111-1111-1111-1111-111111111111')
#Requires -Version 5.1
$ErrorActionPreference = 'Stop'
$root = Split-Path $PSScriptRoot -Parent
$compose = Join-Path $root 'deploy/docker-compose.local.yml'
function Invoke-Docker {
    & docker @args
    if ($LASTEXITCODE -ne 0) { throw "Docker step failed (exit $LASTEXITCODE). Reset stopped." }
}
# Keep shell code out of native command arguments (Windows PowerShell 5.1 quoting).
$containerHelper = '/tmp/shawaf-reset-helper.sh'
$helperSource = Join-Path $PSScriptRoot 'reset_local_demo_container.sh'
# Normalize CRLF checkouts to LF without BOM before Docker reads the shell file.
$helperFile = Join-Path ([IO.Path]::GetTempPath()) ('shawaf-reset-' + [guid]::NewGuid().ToString('N') + '.sh')
function Copy-ResetHelper {
    Invoke-Docker compose -f $compose cp $helperFile ('postgres:' + $containerHelper)
}
function Invoke-LocalSql([string]$Sql) {
    $Sql | & docker compose -f $compose exec -T postgres sh $containerHelper sql
    if ($LASTEXITCODE -ne 0) { throw 'Database verification/migration failed. Reset stopped.' }
}
if (-not $ConfirmLocalDataDeletion) {
    throw 'This deletes local demo operational data and generated evidence. Rerun with -ConfirmLocalDataDeletion only for the local demo.'
}
if ($RtspUrl -and -not $RtspUrl.StartsWith('rtsp://') -and -not $RtspUrl.StartsWith('rtsps://')) { throw 'RtspUrl must use rtsp:// or rtsps://. Nothing deleted.' }
try {
    [IO.File]::WriteAllText($helperFile, ([IO.File]::ReadAllText($helperSource).Replace("`r`n", "`n")), [Text.UTF8Encoding]::new($false))
Set-Location $root
Get-Command docker -ErrorAction Stop | Out-Null
Invoke-Docker info --format '{{.ServerVersion}}'
# Resolve the exact named volume, then check its ownership before deleting anything.
$configText = & docker compose -f $compose config --format json
if ($LASTEXITCODE -ne 0) { throw 'Compose config failed. Nothing deleted.' }
$config = ($configText -join "`n") | ConvertFrom-Json
$dbVolume = $config.volumes.pg_data.name
if (-not $dbVolume) { throw 'Cannot identify pg_data volume. Nothing deleted.' }
$migrations = Get-ChildItem (Join-Path $root 'backend/internal/infrastructure/postgres/migrations') -Filter '*.sql' | Sort-Object Name
foreach ($migration in $migrations) {
    $mounted = @($config.services.postgres.volumes | Where-Object { $_.source -eq $migration.FullName -and $_.target -like '/docker-entrypoint-initdb.d/*' })
    if ($mounted.Count -ne 1) { throw "Migration is not mounted in fresh init: $($migration.Name)" }
    Write-Host "FRESH INIT MIGRATION: $($migration.Name)"
}
$existing = & docker volume ls --filter "name=^$dbVolume$" --format '{{.Name}}'
if ($LASTEXITCODE -ne 0) { throw 'Cannot inspect volumes. Nothing deleted.' }
# Preserve site/login configuration both in memory and on disk before deleting data.
# Backup contains login hashes: keep it private and never commit or print its contents.
$configurationDump = $null
$configurationBackup = $null
if ($existing -contains $dbVolume) {
    $volumeInfo = (& docker volume inspect $dbVolume | ConvertFrom-Json)[0]
    if ($LASTEXITCODE -ne 0 -or $volumeInfo.Labels.'com.docker.compose.volume' -ne 'pg_data' -or $volumeInfo.Labels.'com.docker.compose.project' -ne $config.name) {
        throw 'Volume ownership check failed. Nothing deleted.'
    }
    Invoke-Docker compose -f $compose stop edged ai-worker camsim
    Invoke-Docker compose -f $compose up -d --no-deps postgres
Copy-ResetHelper
    $ready = $false
    for ($i=0; $i -lt 60; $i++) {
        $probe = & docker compose -f $compose exec -T postgres sh $containerHelper ready 2>&1
        if ($LASTEXITCODE -eq 0) { $ready=$true; break }
        Start-Sleep -Seconds 2
    }
    if (-not $ready) { throw 'Existing DB did not become ready. Nothing deleted.' }
    $dumpLines = & docker compose -f $compose exec -T postgres sh $containerHelper dump
    if ($LASTEXITCODE -ne 0 -or -not $dumpLines) { throw 'Configuration preservation failed. Nothing deleted.' }
    $configurationDump = $dumpLines -join "`n"
    $backupDirectory = Join-Path $root '.local-backups'
    [IO.Directory]::CreateDirectory($backupDirectory) | Out-Null
    $configurationBackup = Join-Path $backupDirectory ('demo-config-' + (Get-Date -Format 'yyyyMMdd-HHmmss-fff') + '-' + [guid]::NewGuid().ToString('N') + '.sql')
    $backupBytes = [Text.UTF8Encoding]::new($false).GetBytes($configurationDump)
    $backupStream = [IO.File]::Open($configurationBackup, [IO.FileMode]::CreateNew, [IO.FileAccess]::Write, [IO.FileShare]::None)
    try {
        $backupStream.Write($backupBytes, 0, $backupBytes.Length)
        $backupStream.Flush($true)
    } finally { $backupStream.Dispose() }
    if ([IO.File]::ReadAllText($configurationBackup) -cne $configurationDump) { throw 'Durable backup verification failed. Nothing deleted.' }
    Write-Host ('CONFIGURATION BACKUP (contains login hashes, keep private): ' + $configurationBackup)
}
Invoke-Docker compose -f $compose down --remove-orphans
if ($existing -contains $dbVolume) { Invoke-Docker volume rm $dbVolume }
# Start only the fresh DB. Its init mounts run every migration and existing seed script.
Invoke-Docker compose -f $compose up -d --no-deps postgres
Copy-ResetHelper
$ready = $false
for ($i=0; $i -lt 90; $i++) {
    $status = & docker compose -f $compose exec -T postgres sh $containerHelper ready 2>&1
    if ($LASTEXITCODE -eq 0) { $ready=$true; break }
    Start-Sleep -Seconds 2
}
if (-not $ready) { throw 'Fresh DB initialization failed. Inspect docker compose logs postgres.' }
# Every migration was preflight-checked against the fresh-init mounts.
Invoke-LocalSql "SELECT event_id,event_occurred_at FROM violations LIMIT 0; SELECT id FROM operators LIMIT 0; DO `$`$ BEGIN IF NOT EXISTS (SELECT 1 FROM pg_constraint WHERE conname='incident_actions_operator_id_fkey') THEN RAISE EXCEPTION 'Migration 00007 not applied'; END IF; END `$`$;"
Invoke-Docker compose -f $compose logs --no-color postgres
foreach ($migration in $migrations) { Write-Host "APPLIED ON FRESH DB: $($migration.Name)" }

Invoke-LocalSql (Get-Content -Raw (Join-Path $PSScriptRoot 'reset_local_demo.sql'))
if ($configurationDump) {
    Invoke-LocalSql ("BEGIN; TRUNCATE sites, users, operators CASCADE;`n" + $configurationDump + "`nCOMMIT;")
    Write-Host 'Existing sites and operator logins restored.'
}
# Delete generated files ONLY inside the app-owned evidence volume, never the host checkout.
$evidenceVolume = $config.volumes.evidence_data.name
if ($evidenceVolume) {
    $foundEvidence = & docker volume ls --filter "name=^$evidenceVolume$" --format '{{.Name}}'
    if ($LASTEXITCODE -ne 0) { throw 'Cannot inspect evidence volume.' }
    if ($foundEvidence -contains $evidenceVolume) {
        $evidenceInfo = (& docker volume inspect $evidenceVolume | ConvertFrom-Json)[0]
        if ($LASTEXITCODE -ne 0 -or $evidenceInfo.Labels.'com.docker.compose.volume' -ne 'evidence_data' -or $evidenceInfo.Labels.'com.docker.compose.project' -ne $config.name) { throw 'Evidence volume ownership check failed. No files deleted.' }
    }
}
$override = Join-Path ([IO.Path]::GetTempPath()) ("shawaf-clean-" + [guid]::NewGuid().ToString('N') + '.json')
try {
    # Docker Compose override disables every synthetic input and automatic dependencies.
    $overrides = @{ services = @{ 'ai-worker' = @{ environment = @{ CAMERA_SOURCE=''; CAMERA_RTSP_URL=''; CAMERAS=''; CAMERAS_CONFIG='[]'; CAMERAS_JSON='[]' } } } }
    if ($RtspUrl) {
        $cameraConfig = '[' + (@{ camera_id=$CameraId; rtsp_url=$RtspUrl; polygon='0,0;99999,0;99999,99999;0,99999' } | ConvertTo-Json -Compress) + ']'
        $overrides.services.'ai-worker'.environment.CAMERAS_CONFIG = $cameraConfig
        $overrides.services.'ai-worker'.environment.SITE_ID = $SiteId
        $overrides.services.'ai-worker'.command = @('python', '-m', 'worker.main', '--model-path', '/app/models/yolox_nano_fp32.onnx', '--polygon', '0,0;99999,0;99999,99999;0,99999')
    }
    $overrides | ConvertTo-Json -Depth 8 | Set-Content -Encoding UTF8 $override
    if ($evidenceVolume) {
        # Existing/fresh evidence volume is selected explicitly by the compose configuration.
        Invoke-Docker run --rm --mount "type=volume,src=$evidenceVolume,dst=/evidence" --mount "type=bind,src=$helperFile,dst=/reset-helper.sh,readonly" --entrypoint sh $config.services.postgres.image /reset-helper.sh evidence
    }
    Invoke-LocalSql (Get-Content -Raw (Join-Path $PSScriptRoot 'verify_empty_local_demo.sql'))
    Invoke-Docker compose -f $compose -f $override build edged ai-worker
    Invoke-Docker compose -f $compose -f $override up -d --no-deps edged ai-worker
    $healthy=$false
    for ($i=0; $i -lt 60; $i++) {
        try {
            $health=Invoke-RestMethod 'http://127.0.0.1:8080/healthz' -TimeoutSec 3
            if ($health.status -eq 'SERVING' -and $health.components.postgres -eq 'UP') { $healthy=$true; break }
        } catch { }
        Start-Sleep -Seconds 2
    }
    if (-not $healthy) { throw 'API/DB health verification failed.' }
    Write-Host ('HEALTH: ' + ($health | ConvertTo-Json -Compress))
    if (-not $RtspUrl) { Invoke-LocalSql (Get-Content -Raw (Join-Path $PSScriptRoot 'verify_empty_local_demo.sql')) }
    $running = & docker compose -f $compose -f $override ps --services --status running
    if ($LASTEXITCODE -ne 0 -or $running -notcontains 'edged' -or $running -notcontains 'ai-worker' -or $running -contains 'camsim') { throw 'Required containers not running, or simulator running.' }
    Invoke-Docker compose -f $compose -f $override ps
    Write-Host 'SNAPSHOT FILE CHECK: generated image files removed from app-owned evidence volume.'
    if ($configurationBackup) { Write-Host ('PRESERVED CONFIGURATION BACKUP: ' + $configurationBackup) }
    Write-Host 'CLEAN LOCAL DEMO RESET VERIFIED: tables were empty before worker startup; logins/sites preserved; no simulator. A supplied live stream may now create real events.'
    if ($RtspUrl) { Write-Host ('Worker configured with supplied real RTSP stream. Register camera ID ' + $CameraId + ' under site ' + $SiteId + ' in the UI before expecting persisted detections. Connectivity/model inference still require testing.') } else { Write-Host 'Worker has zero configured streams. Registering a camera in the UI does not start inference; rerun/configure with a real stream before camera testing.' }
} finally { if (Test-Path $override) { Remove-Item -LiteralPath $override } }

} finally { if (Test-Path -LiteralPath $helperFile) { Remove-Item -LiteralPath $helperFile } }
