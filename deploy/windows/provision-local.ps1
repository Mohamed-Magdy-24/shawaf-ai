#Requires -Version 5.1
[CmdletBinding()]
param([switch]$ValidateOnly)
$ErrorActionPreference = 'Stop'
$root = Split-Path (Split-Path $PSScriptRoot -Parent) -Parent
Set-Location $root
$envPath = Join-Path $root '.env'
if (-not (Test-Path $envPath)) { throw 'Existing .env is required. Nothing changed.' }
$values = @{}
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
    if (-not $Value -or $Value.Length -lt 24 -or $Value -match '(?i)changeme|replace_with|local_dev_|secret_dev_pass') { throw ('Missing or placeholder ' + $Name + '. Existing values were not regenerated.') }
}
function Invoke-Compose {
    & docker compose --env-file $envPath -f (Join-Path $root 'deploy/docker-compose.local.yml') @args
    if ($LASTEXITCODE -ne 0) { throw 'Docker Compose failed. No automatic database reset is performed.' }
}
$aliases = @{ EDGED_JWT_SECRET='JWT_SECRET'; EDGED_TOKEN_SIGNING_KEY='TOKEN_SIGNING_KEY'; EDGED_ENCRYPTION_KEY='ENCRYPTION_KEY' }
foreach ($key in $aliases.Keys) { if (-not $values[$key] -and $values[$aliases[$key]]) { $values[$key]=$values[$aliases[$key]] } }
foreach ($key in @('POSTGRES_SUPER_PASSWORD','POSTGRES_MIGRATOR_PASSWORD','POSTGRES_RUNTIME_PASSWORD','EDGED_JWT_SECRET','EDGED_TOKEN_SIGNING_KEY','EDGED_ENCRYPTION_KEY','EDGED_VIDEO_GRANT_SECRET','EDGE_SERVICE_TOKEN')) { Assert-Secret $key $values[$key] }
foreach ($key in @('WORKER_CONTROL_TOKEN','POSTGRES_DISPATCHER_PASSWORD')) { if (-not $values[$key]) { $values[$key]=New-LocalSecret }; Assert-Secret $key $values[$key] }
if ($values.WORKER_CONTROL_TOKEN -eq $values.EDGE_SERVICE_TOKEN) { throw 'Worker control must use an independent token.' }
if ($ValidateOnly) { Write-Host 'Input checks passed. No file, role or container was changed.'; return }
# Back up before writing. Backup contains secrets; never commit or share it.
$backupDir=Join-Path $root '.local-backups'
[IO.Directory]::CreateDirectory($backupDir) | Out-Null
$backup=Join-Path $backupDir ('env-' + (Get-Date -Format 'yyyyMMdd-HHmmss') + '-' + [guid]::NewGuid().ToString('N') + '.bak')
[IO.File]::Copy($envPath,$backup,$false)
$out=New-Object 'System.Collections.Generic.List[string]'
$seen=@{}
foreach ($line in $lines) {
    if ($line -match '^\s*([A-Za-z_][A-Za-z0-9_]*)\s*=') { $key=$matches[1]; $out.Add($key + '=' + $values[$key]); $seen[$key]=$true } else { $out.Add($line) }
}
foreach ($key in $values.Keys) { if (-not $seen[$key]) { $out.Add($key + '=' + $values[$key]) } }
$tmp=$envPath+'.'+[guid]::NewGuid().ToString('N')+'.tmp'
[IO.File]::WriteAllLines($tmp,$out,[Text.UTF8Encoding]::new($false))
Move-Item -Force $tmp $envPath
& python (Join-Path $root 'scripts/check_local_secrets.py') $envPath
if ($LASTEXITCODE -ne 0) { throw 'Secret checker failed; backup retained. No containers recreated.' }
Invoke-Compose config --quiet
# Existing database is used as-is. Never down -v, initdb or reset.
Invoke-Compose up -d --no-deps postgres
# Disable the unused default dispatcher login, without passing a password as SQL.
$sql="ALTER ROLE outbox_dispatcher NOLOGIN;"
$sql | & docker compose --env-file $envPath -f (Join-Path $root 'deploy/docker-compose.local.yml') exec -T postgres sh -c 'exec psql -v ON_ERROR_STOP=1 -U "$POSTGRES_USER" -d "$POSTGRES_DB"'
if ($LASTEXITCODE -ne 0) { throw 'Could not disable dispatcher role. Stopped before app recreation.' }
Write-Warning 'Existing operator passwords are not rotated. Seed/default operator logins must be changed before use on any untrusted network.'
Invoke-Compose build edged ai-worker
Invoke-Compose up -d --no-deps --force-recreate edged ai-worker go2rtc
$configText = & docker compose --env-file $envPath -f (Join-Path $root 'deploy/docker-compose.local.yml') ps --format json
if ($LASTEXITCODE -ne 0) { throw 'Cannot verify published ports.' }
foreach ($line in $configText) {
    if (-not $line.Trim()) { continue }
    $objects=$line | ConvertFrom-Json
    foreach ($obj in $objects) { foreach ($port in $obj.Publishers) { if ($port.PublishedPort -gt 0 -and $port.URL -ne '127.0.0.1' -and $port.URL -ne '::1') { throw ('Non-local published port detected on ' + $obj.Service) } } }
}
$health=Invoke-RestMethod 'http://127.0.0.1:8080/healthz' -TimeoutSec 10
if ($health.status -ne 'SERVING' -or $health.components.postgres -ne 'UP') { throw 'API/database health check failed.' }
Write-Host 'Local provisioning complete. Secrets were not printed. No camera inference was started. Operator password review remains required.'
