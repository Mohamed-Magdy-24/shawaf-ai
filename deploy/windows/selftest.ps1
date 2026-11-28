<#
One command that checks what the build sandbox could not: Docker, non-root, HTTPS, backups, worker recovery.
    powershell -ExecutionPolicy Bypass -File deploy\windows\selftest.ps1
Prints PASS / FAIL / SKIP per check and a final line. Changes nothing except: it makes one backup, restarts the
AI worker once, and briefly creates and deletes a scratch database. Run it with the stack up (docker compose up -d).
NOT run by the author (no Windows machine).
#>
$ErrorActionPreference = 'Continue'
$root = Split-Path -Parent (Split-Path -Parent $PSScriptRoot)
# The compose file needs the passwords from the root .env (it refuses to start without them), so every
# compose call passes it explicitly. Without it `compose exec` stops with a missing-variable error.
$compose = @('compose', '--env-file', (Join-Path $root '.env'), '-f', (Join-Path $root 'deploy\docker-compose.local.yml'))
$script:fail = 0
function Result([string]$Name, [string]$State, [string]$Detail = '') {
    if ($State -eq 'FAIL') { $script:fail++ }
    Write-Host ("{0,-5} {1}  {2}" -f $State, $Name, $Detail)
}
function Check([string]$Name, [scriptblock]$Test) {
    try { $r = & $Test; if ($r -eq $true) { Result $Name 'PASS' } elseif ($r -is [string] -and $r.StartsWith('SKIP')) { Result $Name 'SKIP' $r } else { Result $Name 'FAIL' "$r" } }
    catch { Result $Name 'FAIL' $_.Exception.Message }
}

Check 'docker is available' { (docker version --format '{{.Server.Version}}' 2>$null) -ne $null -and $LASTEXITCODE -eq 0 }
foreach ($c in 'surv_postgres','surv_edged','surv_ai_worker','surv_proxy','surv_backup','surv_go2rtc') {
    Check "container $c is running" { (docker inspect -f '{{.State.Running}}' $c 2>$null) -eq 'true' }
}
Check 'evidence-init finished with exit code 0' { (docker inspect -f '{{.State.ExitCode}}' surv_evidence_init 2>$null) -eq '0' }
Check 'edged runs as uid 10001' { (docker exec surv_edged id -u) -eq '10001' }
Check 'ai-worker runs as uid 10001' { (docker exec surv_ai_worker id -u) -eq '10001' }
Check 'edged is healthy' { (docker inspect -f '{{.State.Health.Status}}' surv_edged 2>$null) -eq 'healthy' }
Check 'HTTPS answers on https://localhost:8443/healthz (trusted certificate)' {
    # --ssl-no-revoke: Windows curl (Schannel) rejects the local CA leaf because it has no revocation address.
    $o = curl.exe -s -m 10 --ssl-no-revoke https://localhost:8443/healthz 2>&1
    if ($LASTEXITCODE -eq 60 -or $LASTEXITCODE -eq 35) { return 'certificate not trusted yet: run deploy\windows\enable-https.ps1' }
    $o -match 'SERVING'
}
Check 'HTTPS works with the proxy certificate even if not installed' {
    $tmp = Join-Path $env:TEMP 'shawaf-selftest-root.crt'
    docker cp surv_proxy:/data/caddy/pki/authorities/local/root.crt $tmp 2>$null | Out-Null
    (curl.exe -s -m 10 --ssl-no-revoke --cacert $tmp https://localhost:8443/healthz) -match 'SERVING'
}
Check 'hidden files are refused (404)' { (curl.exe -s -k -o NUL -w '%{http_code}' https://localhost:8443/.env) -eq '404' }
Check 'database port is not reachable from the LAN address' {
    $ip = (Get-NetIPAddress -AddressFamily IPv4 | Where-Object { $_.IPAddress -match '^(192\.168\.|10\.)' } | Select-Object -First 1).IPAddress
    if (-not $ip) { return 'SKIP no LAN address' }
    -not (Test-NetConnection -ComputerName $ip -Port 5432 -WarningAction SilentlyContinue).TcpTestSucceeded
}
Check 'a backup can be made' {
    $o = docker @compose exec -T backup sh /backup/backup-loop.sh once 2>&1 | ForEach-Object { "$_" }
    if ($LASTEXITCODE -eq 0) { return $true }
    'exit ' + $LASTEXITCODE + ': ' + (($o | Select-Object -Last 5) -join ' | ')
}
Check 'the newest backup restores into a scratch database' {
    $f = Get-ChildItem (Join-Path $root 'backups') -Filter 'shawaf_2*.dump' | Sort-Object LastWriteTime -Descending | Select-Object -First 1
    if (-not $f) { return 'no backup file found' }
    $o = docker @compose exec -T backup sh /backup/restore.sh verify "/backups/$($f.Name)" 2>&1 | ForEach-Object { "$_" }
    if (($o -join "`n") -match 'verify ok') { return $true }
    'exit ' + $LASTEXITCODE + ': ' + (($o | Select-Object -Last 5) -join ' | ')
}
Check 'worker restart is recovered automatically' {
    $n = (docker @compose exec -T postgres psql -U postgres -d surveillance -tA -c 'SELECT count(*) FROM cameras WHERE inference_desired' 2>$null)
    if (-not $n -or [int]$n -eq 0) { return 'SKIP no camera is switched on; start inference on one camera first' }
    $since = (Get-Date).ToUniversalTime().ToString('yyyy-MM-ddTHH:mm:ssZ')
    docker restart surv_ai_worker | Out-Null
    for ($i = 0; $i -lt 18; $i++) { Start-Sleep 5; if ((docker logs --since $since surv_edged 2>&1) -match 'Reconcile\] restarted inference') { return $true } }
    'no restart seen in 90 s: docker logs surv_edged'
}
Check 'worker uses the GPU (only if the GPU build is installed)' {
    $l = docker logs surv_ai_worker 2>&1 | Select-String 'Detector\] Loaded' | Select-Object -Last 1
    if (-not $l) { return 'SKIP no detector line yet' }
    if ($l -match 'CUDA') { $true } else { 'SKIP running on CPU' }
}
Write-Host ''
if ($script:fail -eq 0) { Write-Host 'SELFTEST: ALL PASS' } else { Write-Host "SELFTEST: $($script:fail) FAILED. Send this output back." }
exit $script:fail
