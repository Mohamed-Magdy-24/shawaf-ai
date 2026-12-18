#Requires -Version 5.1
[CmdletBinding()]
param([switch]$ValidateOnly)
$ErrorActionPreference = 'Stop'
$root = Split-Path (Split-Path $PSScriptRoot -Parent) -Parent
Set-Location $root
$envPath = Join-Path $root '.env'
if (-not (Test-Path $envPath)) { throw 'Existing .env is required. Nothing changed.' }
$values = @{}
$changed = @{}
$lines = [IO.File]::ReadAllLines($envPath)
foreach ($line in $lines) {
    if ($line -match '^\s*([A-Za-z_][A-Za-z0-9_]*)\s*=(.*)$') { $values[$matches[1]] = $matches[2].Trim().Trim([char]34).Trim([char]39) }
}
function New-LocalSecret {
    $bytes = New-Object byte[] 32
    $rng = [Security.Cryptography.RandomNumberGenerator]::Create()
    try { $rng.GetBytes($bytes) } finally { $rng.Dispose() }
    return ([BitConverter]::ToString($bytes)).Replace('-', '').ToLowerInvariant()
}
function Assert-Secret([string]$Name, [string]$Value) {
    $minimum=24;if($Name -eq 'EDGED_ENCRYPTION_KEY'){$minimum=32}
    if (-not $Value -or $Value.Length -lt $minimum -or $Value -match '(?i)changeme|replace_with|local_dev_|secret_dev_pass') { throw ('Missing or placeholder ' + $Name + '. Existing values were not regenerated.') }
}
function Invoke-Compose {
    & docker compose --env-file $envPath -f (Join-Path $root 'deploy/docker-compose.local.yml') @args
    if ($LASTEXITCODE -ne 0) { throw 'Docker Compose failed. No automatic database reset is performed.' }
}
$aliases = @{ EDGED_JWT_SECRET='JWT_SECRET'; EDGED_TOKEN_SIGNING_KEY='TOKEN_SIGNING_KEY'; EDGED_ENCRYPTION_KEY='ENCRYPTION_KEY' }
foreach ($key in $aliases.Keys) { if (-not $values[$key] -and $values[$aliases[$key]]) { $values[$key]=$values[$aliases[$key]]; $changed[$key]=$true } }
# Direct-HTTPS settings for edged (not secrets): appended empty so they are discoverable in .env.
# enable-server-tls.ps1 fills them in once the local CA exists; empty means the TLS listener stays off.
foreach ($key in @('EDGED_TLS_CERT_FILE','EDGED_TLS_KEY_FILE')) { if (-not $values.ContainsKey($key)) { $values[$key]=''; $changed[$key]=$true } }
foreach ($key in @('POSTGRES_SUPER_PASSWORD','POSTGRES_MIGRATOR_PASSWORD','POSTGRES_RUNTIME_PASSWORD','EDGED_JWT_SECRET','EDGED_TOKEN_SIGNING_KEY','EDGED_ENCRYPTION_KEY','EDGED_VIDEO_GRANT_SECRET','EDGE_SERVICE_TOKEN')) { Assert-Secret $key $values[$key] }
foreach ($key in @('WORKER_CONTROL_TOKEN','POSTGRES_DISPATCHER_PASSWORD')) { if (-not $values[$key]) { $values[$key]=New-LocalSecret; $changed[$key]=$true }; Assert-Secret $key $values[$key] }
if ($values.WORKER_CONTROL_TOKEN -eq $values.EDGE_SERVICE_TOKEN) { throw 'Worker control must use an independent token.' }
if ($ValidateOnly) {
    & python (Join-Path $root 'scripts/check_local_secrets.py') $envPath
    if($LASTEXITCODE -ne 0){throw 'Existing on-disk .env failed validation. No changes made.'}
    Invoke-Compose config --quiet
    Write-Host 'Existing on-disk .env and Compose config passed. No file, role or container changed.'
    return
}
# Back up before writing. Backup contains secrets; never commit or share it.
$backupDir=Join-Path $root '.local-backups'
[IO.Directory]::CreateDirectory($backupDir) | Out-Null
$backup=Join-Path $backupDir ('env-' + (Get-Date -Format 'yyyyMMdd-HHmmss') + '-' + [guid]::NewGuid().ToString('N') + '.bak')
[IO.File]::Copy($envPath,$backup,$false)
# Existing bytes are never rewritten. Only missing canonical keys are appended.
$existingBytes=[IO.File]::ReadAllBytes($envPath)
$append=New-Object 'System.Collections.Generic.List[string]'
foreach($key in $values.Keys){
    if($changed[$key]){
        # Single-quoted dotenv values keep dollar/hash/backslash literal.
        $encoded=$values[$key].Replace("'","\'")
        $append.Add($key + "='" + $encoded + "'")
    }
}
if($append.Count -gt 0){
    $suffix=[Text.UTF8Encoding]::new($false).GetBytes("`r`n" + ($append -join "`r`n") + "`r`n")
    $tmp=$envPath+'.'+[guid]::NewGuid().ToString('N')+'.tmp'
    $stream=[IO.File]::Open($tmp,[IO.FileMode]::CreateNew)
    try{$stream.Write($existingBytes,0,$existingBytes.Length);$stream.Write($suffix,0,$suffix.Length);$stream.Flush($true)}finally{$stream.Dispose()}
    Move-Item -Force $tmp $envPath
}
& python (Join-Path $root 'scripts/check_local_secrets.py') $envPath
if ($LASTEXITCODE -ne 0) { throw 'Secret checker failed; backup retained. No containers recreated.' }
Invoke-Compose config --quiet
# Existing database is used as-is. Never down -v, initdb or reset.
Invoke-Compose up -d --no-deps --force-recreate postgres
# Disable the unused default dispatcher login, without passing a password as SQL.
$sql=@'
DO $$ BEGIN IF EXISTS (SELECT 1 FROM pg_roles WHERE rolname='outbox_dispatcher') THEN ALTER ROLE outbox_dispatcher NOLOGIN; END IF; END $$;
'@
$helper=Join-Path $root 'scripts/reset_local_demo_container.sh'
$helperTmp=Join-Path ([IO.Path]::GetTempPath()) ('shawaf-provision-'+[guid]::NewGuid().ToString('N')+'.sh')
try {
    [IO.File]::WriteAllText($helperTmp,([IO.File]::ReadAllText($helper).Replace("`r`n","`n")),[Text.UTF8Encoding]::new($false))
    Invoke-Compose cp $helperTmp postgres:/tmp/shawaf-provision.sh
    $ready=$false
    for($i=0;$i -lt 60;$i++) {
        & docker compose --env-file $envPath -f (Join-Path $root 'deploy/docker-compose.local.yml') exec -T postgres sh /tmp/shawaf-provision.sh ready 2>&1 | ForEach-Object { $null = $_ }
        if($LASTEXITCODE -eq 0){$ready=$true;break}
        Start-Sleep -Seconds 2
    }
    if(-not $ready){throw 'Database did not become ready. No database reset performed.'}
    $sql = $sql + [IO.File]::ReadAllText((Join-Path $root 'backend/internal/infrastructure/postgres/migrations/00008_local_accounts.sql'))
    $sql = $sql + "`n" + [IO.File]::ReadAllText((Join-Path $root 'backend/internal/infrastructure/postgres/migrations/00009_sites_defined_by_user.sql'))
    $sql = $sql + "`n" + [IO.File]::ReadAllText((Join-Path $root 'backend/internal/infrastructure/postgres/migrations/00010_indexes_and_partitions.sql'))
    $sql = $sql + "`n" + [IO.File]::ReadAllText((Join-Path $root 'backend/internal/infrastructure/postgres/migrations/00011_camera_fps_unset_and_partition_maintenance.sql'))
    $sql = $sql + "`n" + [IO.File]::ReadAllText((Join-Path $root 'backend/internal/infrastructure/postgres/migrations/00012_employee_photos_and_audit.sql'))
    $sql = $sql + "`n" + [IO.File]::ReadAllText((Join-Path $root 'backend/internal/infrastructure/postgres/migrations/00013_incidents_and_face_embeddings.sql'))
    $sql = $sql + "`n" + [IO.File]::ReadAllText((Join-Path $root 'backend/internal/infrastructure/postgres/migrations/00014_employee_audit_update_action.sql'))
    $sql = $sql + "`n" + [IO.File]::ReadAllText((Join-Path $root 'backend/internal/infrastructure/postgres/migrations/00015_refresh_token_rotation.sql'))
    $sql = $sql + "`n" + [IO.File]::ReadAllText((Join-Path $root 'backend/internal/infrastructure/postgres/migrations/00016_audit_logs_append_only.sql'))
    $sql = $sql + "`n" + [IO.File]::ReadAllText((Join-Path $root 'backend/internal/infrastructure/postgres/migrations/00017_zone_occupancy.sql'))
    $sql = $sql + "`n" + [IO.File]::ReadAllText((Join-Path $root 'backend/internal/infrastructure/postgres/migrations/00018_site_shifts.sql'))
    $sql = $sql + "`n" + [IO.File]::ReadAllText((Join-Path $root 'backend/internal/infrastructure/postgres/migrations/00019_camera_heatmap.sql'))
    $sql = $sql + "`n" + [IO.File]::ReadAllText((Join-Path $root 'backend/internal/infrastructure/postgres/migrations/00020_gate_counts.sql'))
    $sql = $sql + "`n" + [IO.File]::ReadAllText((Join-Path $root 'backend/internal/infrastructure/postgres/migrations/00021_safety_signals.sql'))
    $sql = $sql + "`n" + [IO.File]::ReadAllText((Join-Path $root 'backend/internal/infrastructure/postgres/migrations/00022_ingest_batches.sql'))
    $sql = $sql + "`n" + [IO.File]::ReadAllText((Join-Path $root 'backend/internal/infrastructure/postgres/migrations/00023_camera_heartbeats.sql'))
    $sql = $sql + "`n" + [IO.File]::ReadAllText((Join-Path $root 'backend/internal/infrastructure/postgres/migrations/00024_camera_areas.sql'))
    $sql = $sql + "`n" + [IO.File]::ReadAllText((Join-Path $root 'backend/internal/infrastructure/postgres/migrations/00025_camera_inference_desired.sql'))
    $sql = $sql + "`n" + [IO.File]::ReadAllText((Join-Path $root 'backend/internal/infrastructure/postgres/migrations/00026_evidence_clean_grants.sql'))
    $sql = $sql + "`n" + [IO.File]::ReadAllText((Join-Path $root 'backend/internal/infrastructure/postgres/migrations/00027_site_retention.sql'))
    $sql = $sql + "`n" + [IO.File]::ReadAllText((Join-Path $root 'backend/internal/infrastructure/postgres/migrations/00028_zone_rules.sql'))
    $sql = $sql + "`n" + [IO.File]::ReadAllText((Join-Path $root 'backend/internal/infrastructure/postgres/migrations/00029_identity_reid_settings.sql'))
    $sql = $sql + "`n" + [IO.File]::ReadAllText((Join-Path $root 'backend/internal/infrastructure/postgres/migrations/00030_zone_allowed_departments.sql'))
    $sql = $sql + "`n" + [IO.File]::ReadAllText((Join-Path $root 'backend/internal/infrastructure/postgres/migrations/00031_violation_feedback.sql'))
    $sql = $sql + "`n" + [IO.File]::ReadAllText((Join-Path $root 'backend/internal/infrastructure/postgres/migrations/00032_production_snapshots.sql'))
    $sql = $sql + "`n" + [IO.File]::ReadAllText((Join-Path $root 'backend/internal/infrastructure/postgres/migrations/00033_floor_zones_v2.sql'))
    $sql = $sql + "`n" + [IO.File]::ReadAllText((Join-Path $root 'backend/internal/infrastructure/postgres/migrations/00034_learning_review.sql'))
    $sql = $sql + "`n" + [IO.File]::ReadAllText((Join-Path $root 'backend/internal/infrastructure/postgres/migrations/00035_floor_door_names.sql'))
    $sql = $sql + "`n" + [IO.File]::ReadAllText((Join-Path $root 'backend/internal/infrastructure/postgres/migrations/00036_person_registry.sql'))
    $sql = $sql + "`n" + [IO.File]::ReadAllText((Join-Path $root 'backend/internal/infrastructure/postgres/migrations/00037_floor_door_kinds.sql'))
    $sql = $sql + "`n" + [IO.File]::ReadAllText((Join-Path $root 'backend/internal/infrastructure/postgres/migrations/00038_learning_loop.sql'))
    $sql = $sql + "`n" + [IO.File]::ReadAllText((Join-Path $root 'backend/internal/infrastructure/postgres/migrations/00039_person_tracking.sql'))
    $sql = $sql + "`n" + [IO.File]::ReadAllText((Join-Path $root 'backend/internal/infrastructure/postgres/migrations/00040_person_roles.sql'))
    $sql = $sql + "`n" + [IO.File]::ReadAllText((Join-Path $root 'backend/internal/infrastructure/postgres/migrations/00041_dwell_role_limits.sql'))
    $sql = $sql + "`n" + [IO.File]::ReadAllText((Join-Path $root 'backend/internal/infrastructure/postgres/migrations/00042_teaching_assistant.sql'))
    $sql | & docker compose --env-file $envPath -f (Join-Path $root 'deploy/docker-compose.local.yml') exec -T postgres sh /tmp/shawaf-provision.sh sql
    if($LASTEXITCODE -ne 0){throw 'Could not disable dispatcher/check logins. Stopped before app recreation.'}
} finally {Remove-Item -Force -ErrorAction SilentlyContinue $helperTmp}
Write-Host 'Account migration applied. Old accounts are removed on first upgrade only. Run bootstrap-admin.ps1 to create the first IT admin.'
Invoke-Compose build edged ai-worker
Invoke-Compose up -d --no-deps --force-recreate edged ai-worker go2rtc
$configText = & docker compose --env-file $envPath -f (Join-Path $root 'deploy/docker-compose.local.yml') ps --format json
if ($LASTEXITCODE -ne 0) { throw 'Cannot verify published ports.' }
foreach ($line in $configText) {
    if (-not $line.Trim()) { continue }
    $objects=$line | ConvertFrom-Json
    foreach ($obj in $objects) { foreach ($port in $obj.Publishers) { if ($port.PublishedPort -gt 0 -and $port.URL -ne '127.0.0.1' -and $port.URL -ne '::1') { throw ('Non-local published port detected on ' + $obj.Service) } } }
}
$healthy=$false
for($i=0;$i -lt 60;$i++) {
    try {$health=Invoke-RestMethod 'http://127.0.0.1:8080/healthz' -TimeoutSec 5
      if($health.status -eq 'SERVING' -and $health.components.postgres -eq 'UP'){$healthy=$true;break}
    } catch {}
    Start-Sleep -Seconds 2
}
if(-not $healthy){throw 'API/database health check failed.'}
Write-Host 'Local provisioning complete. Secrets were not printed. No camera inference was started. First admin bootstrap is required on first upgrade.'
