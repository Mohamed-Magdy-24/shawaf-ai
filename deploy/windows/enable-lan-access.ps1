<#
Turns on phone access over your home or office network. Run from PowerShell in the repo folder:
    powershell -ExecutionPolicy Bypass -File deploy\windows\enable-lan-access.ps1
It does four things and prints each one:
  1. finds this PC's network address (or use -Ip 192.168.1.20 to choose it)
  2. writes PROXY_BIND, SHAWAF_HOSTS, GO2RTC_BIND, GO2RTC_WEBRTC_CANDIDATE, EDGED_TLS_BIND into .env
  3. opens Windows Firewall for TCP 8443 (the secure console), TCP 8444 (the app's direct TLS
     address on edged, only used after enable-server-tls.ps1) and TCP+UDP 8555 (live video), private networks only
  4. restarts the proxy, go2rtc and edged
To undo: run it with -Off (removes the .env values and the firewall rules, then restarts the services).
The firewall rules only accept connections from your own network segment (-RemoteAddress LocalSubnet by default).
To allow one phone only: -RemoteAddress 192.168.1.50. To allow a range: -RemoteAddress 192.168.1.0/24.
WARNING: do not run this on a company or factory network without approval from its IT team. It makes this PC reachable by other devices on that network.
NOT run by the author (no Windows machine). Read it before you run it.
#>
param([string]$Ip = '', [string]$RemoteAddress = 'LocalSubnet', [switch]$Off)
$ErrorActionPreference = 'Stop'
$root = Split-Path -Parent (Split-Path -Parent $PSScriptRoot)
$envFile = Join-Path $root '.env'
if (-not (Test-Path $envFile)) { throw ".env not found at $envFile. Run provision-local.ps1 first." }

function Set-EnvValue([string]$Key, [string]$Value) {
    $lines = @(Get-Content $envFile)
    $found = $false
    $out = foreach ($l in $lines) { if ($l -match "^\s*$Key=") { $found = $true; "$Key=$Value" } else { $l } }
    if (-not $found) { $out = @($out) + "$Key=$Value" }
    Set-Content -Path $envFile -Value $out -Encoding ASCII
}
function Remove-EnvValue([string]$Key) {
    Set-Content -Path $envFile -Value (@(Get-Content $envFile) | Where-Object { $_ -notmatch "^\s*$Key=" }) -Encoding ASCII
}

$rules = @('Shawaf HTTPS 8443', 'Shawaf live video TCP 8555', 'Shawaf live video UDP 8555', 'Shawaf API TLS 8444')
if ($Off) {
    foreach ($k in 'PROXY_BIND','SHAWAF_HOSTS','GO2RTC_BIND','GO2RTC_WEBRTC_CANDIDATE','EDGED_TLS_BIND') { Remove-EnvValue $k }
    foreach ($r in $rules) { Get-NetFirewallRule -DisplayName $r -ErrorAction SilentlyContinue | Remove-NetFirewallRule }
    Write-Host 'LAN access off: .env values removed, firewall rules removed.'
} else {
    if (-not $Ip) {
        $cand = Get-NetIPAddress -AddressFamily IPv4 |
            Where-Object { $_.IPAddress -match '^(192\.168\.|10\.|172\.(1[6-9]|2\d|3[01])\.)' -and $_.InterfaceAlias -notmatch 'vEthernet|WSL|Loopback|VirtualBox|VMware' } |
            Sort-Object InterfaceMetric
        if (-not $cand) { throw 'No LAN address found. Run again with -Ip <your PC address>.' }
        $Ip = @($cand)[0].IPAddress
    }
    Write-Host "Using LAN address $Ip"
    Set-EnvValue 'PROXY_BIND' $Ip
    Set-EnvValue 'SHAWAF_HOSTS' "localhost:8443, ${Ip}:8443"
    Set-EnvValue 'GO2RTC_BIND' $Ip
    Set-EnvValue 'GO2RTC_WEBRTC_CANDIDATE' "${Ip}:8555"
    Set-EnvValue 'EDGED_TLS_BIND' $Ip
    foreach ($r in $rules) { Get-NetFirewallRule -DisplayName $r -ErrorAction SilentlyContinue | Remove-NetFirewallRule }
    New-NetFirewallRule -DisplayName $rules[0] -Direction Inbound -Protocol TCP -LocalPort 8443 -Profile Private -RemoteAddress $RemoteAddress -Action Allow | Out-Null
    New-NetFirewallRule -DisplayName $rules[1] -Direction Inbound -Protocol TCP -LocalPort 8555 -Profile Private -RemoteAddress $RemoteAddress -Action Allow | Out-Null
    New-NetFirewallRule -DisplayName $rules[2] -Direction Inbound -Protocol UDP -LocalPort 8555 -Profile Private -RemoteAddress $RemoteAddress -Action Allow | Out-Null
    New-NetFirewallRule -DisplayName $rules[3] -Direction Inbound -Protocol TCP -LocalPort 8444 -Profile Private -RemoteAddress $RemoteAddress -Action Allow | Out-Null
    Write-Host "Firewall opened for private networks only, and only for connections from: $RemoteAddress"
    Write-Host 'To undo: powershell -ExecutionPolicy Bypass -File deploy\windows\enable-lan-access.ps1 -Off'
}
Push-Location (Join-Path $root 'deploy')
try { docker compose -f docker-compose.local.yml up -d proxy go2rtc edged } finally { Pop-Location }
Write-Host 'Done. Phone address: https://' -NoNewline
if ($Off) { Write-Host '(off)' } else { Write-Host "${Ip}:8443 (console and API via the proxy), or https://${Ip}:8444 for the app's direct TLS address once enable-server-tls.ps1 has run" }
