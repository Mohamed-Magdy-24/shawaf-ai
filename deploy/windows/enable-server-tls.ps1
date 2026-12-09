<#
Turns on direct HTTPS on edged itself, so the phone app can pin this PC's own certificate
authority instead of sending passwords and tokens over plain http. Run from PowerShell in
the repo folder, after provision-local.ps1:
    powershell -ExecutionPolicy Bypass -File deploy\windows\enable-server-tls.ps1

It does four things and prints each one:
  1. makes (or reuses) a local certificate authority and a server certificate in certs\
     by running `edged gen-local-ca` in the edged image. Re-running is safe: the authority
     is kept, and the server certificate is re-issued only if a new address must be covered.
  2. points edged at the pair (EDGED_TLS_CERT_FILE / EDGED_TLS_KEY_FILE in .env) and restarts it.
     Plain http on 8080 keeps working; nothing is locked out by this script.
  3. checks https://127.0.0.1:8444/healthz against the new authority.
  4. prints the CA fingerprint. On each phone: send certs\ca.crt to it, install it in the app
     (Server address > Install PC certificate), and only trust it when the fingerprint the
     app shows matches the one printed here. Then set the server address to the full
     https://<PC address>:8444 the script prints.

Only ca.crt ever leaves this PC. ca.key can mint certificates for any name the phones
trust; never copy it (or server.key) anywhere.

To add a new PC address later, run again with -Ip <address> (the certificate is re-issued,
the authority and the phones are untouched). To switch direct TLS off: clear the two
EDGED_TLS_* values in .env and restart edged.
NOT run by the author (no Windows machine). Read it before you run it.
#>
param([string]$Ip = '', [string]$Hosts = '')
$ErrorActionPreference = 'Stop'
$root = Split-Path -Parent (Split-Path -Parent $PSScriptRoot)
$envFile = Join-Path $root '.env'
if (-not (Test-Path $envFile)) { throw ".env not found at $envFile. Run provision-local.ps1 first." }
$certDir = Join-Path $root 'certs'

function Set-EnvValue([string]$Key, [string]$Value) {
    $lines = @(Get-Content $envFile)
    $found = $false
    $out = foreach ($l in $lines) { if ($l -match "^\s*$Key=") { $found = $true; "$Key=$Value" } else { $l } }
    if (-not $found) { $out = @($out) + "$Key=$Value" }
    Set-Content -Path $envFile -Value $out -Encoding ASCII
}

if (-not $Hosts) {
    if (-not $Ip) {
        $cand = Get-NetIPAddress -AddressFamily IPv4 |
            Where-Object { $_.IPAddress -match '^(192\.168\.|10\.|172\.(1[6-9]|2\d|3[01])\.)' -and $_.InterfaceAlias -notmatch 'vEthernet|WSL|Loopback|VirtualBox|VMware' } |
            Sort-Object InterfaceMetric
        if ($cand) { $Ip = @($cand)[0].IPAddress }
    }
    $Hosts = 'localhost,127.0.0.1,::1'
    if ($Ip) { $Hosts = "$Hosts,$Ip" }
    $dns = [Net.Dns]::GetHostName()
    if ($dns) { $Hosts = "$Hosts,$dns" }
}
Write-Host "Certificate will cover: $Hosts"

Push-Location (Join-Path $root 'deploy')
try {
    docker compose -f docker-compose.local.yml build edged | Out-Host
    if ($LASTEXITCODE -ne 0) { throw 'Building edged failed. Nothing changed.' }
    $gen = docker compose -f docker-compose.local.yml run --rm --no-deps edged gen-local-ca -dir /certs -hosts $Hosts 2>&1
    $gen | Out-Host
    if ($LASTEXITCODE -ne 0) { throw 'Certificate generation failed. Nothing changed.' }
} finally { Pop-Location }
if (-not (Test-Path (Join-Path $certDir 'ca.crt'))) { throw "ca.crt was not created in $certDir. Nothing changed." }

Set-EnvValue 'EDGED_TLS_CERT_FILE' '/certs/server.crt'
Set-EnvValue 'EDGED_TLS_KEY_FILE' '/certs/server.key'
Write-Host 'Pointed edged at the certificate pair in .env.'

Push-Location (Join-Path $root 'deploy')
try { docker compose -f docker-compose.local.yml up -d edged | Out-Host } finally { Pop-Location }

$ca = Join-Path $certDir 'ca.crt'
$ok = $false
for ($i = 0; $i -lt 30; $i++) {
    $o = curl.exe -s -m 5 --ssl-no-revoke --cacert $ca https://127.0.0.1:8444/healthz 2>&1
    if ($o -match 'SERVING') { $ok = $true; break }
    Start-Sleep -Seconds 2
}
if (-not $ok) { throw 'edged did not answer on https://127.0.0.1:8444 with the new authority. Check: docker compose logs edged (look for [HTTPS]). Plain http is unaffected.' }
Write-Host 'Direct HTTPS is up: https://127.0.0.1:8444 answers and verifies against the local CA.'
Write-Host ''
Write-Host 'Phones: send certs\ca.crt to each phone, install it in the app, compare the fingerprint'
Write-Host 'with the one printed above, then set the server address to the full https:// address:'
if ($Ip) { Write-Host "    https://${Ip}:8444" } else { Write-Host '    https://<this PC''s network address>:8444' }
Write-Host 'If the phone is not on this PC''s network yet, run enable-lan-access.ps1 as well.'
