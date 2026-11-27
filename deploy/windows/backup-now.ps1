<#
Backup now, or check / restore a backup. Backups already run daily by themselves into the "backups" folder.
    deploy\windows\backup-now.ps1                       make a backup now
    deploy\windows\backup-now.ps1 -Verify               check the newest backup restores (changes nothing real)
    deploy\windows\backup-now.ps1 -Restore -File shawaf_YYYYMMDD_HHMMSSZ.dump   REPLACES the live database
The photo key (EDGED_ENCRYPTION_KEY in .env) is NOT inside a backup. Keep a copy of it somewhere else.
NOT run by the author (no Windows machine).
#>
param([switch]$Verify, [switch]$Restore, [string]$File = '')
$ErrorActionPreference = 'Stop'
$root = Split-Path -Parent (Split-Path -Parent $PSScriptRoot)
Push-Location (Join-Path $root 'deploy')
try {
    if (-not ($Verify -or $Restore)) { docker compose -f docker-compose.local.yml exec backup sh /backup/backup-loop.sh once; return }
    if (-not $File) {
        $latest = Get-ChildItem (Join-Path $root 'backups') -Filter 'shawaf_*.dump' | Sort-Object LastWriteTime -Descending | Select-Object -First 1
        if (-not $latest) { throw 'No backup found in the backups folder.' }
        $File = $latest.Name
    }
    if ($Verify) { docker compose -f docker-compose.local.yml exec backup sh /backup/restore.sh verify "/backups/$File"; return }
    Write-Host "This REPLACES the live database with $File. Stop edged and the worker first (docker compose stop edged ai-worker)."
    if ((Read-Host 'Type RESTORE to continue') -ne 'RESTORE') { Write-Host 'Cancelled.'; return }
    docker compose -f docker-compose.local.yml exec backup sh /backup/restore.sh restore "/backups/$File"
    docker compose -f docker-compose.local.yml up -d edged ai-worker
} finally { Pop-Location }
