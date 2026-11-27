<#
Makes this PC's browsers trust the local HTTPS certificate, so https://localhost:8443 opens with no warning.
Run once, after the stack is up, from PowerShell in the repo folder:
    powershell -ExecutionPolicy Bypass -File deploy\windows\enable-https.ps1
It copies the proxy's own root certificate to deploy\shawaf-local-root.crt and installs it for YOUR Windows user
(no administrator needed). For a phone, send that .crt file to the phone and install it as a CA certificate.
NOT run by the author (no Windows machine).
#>
$ErrorActionPreference = 'Stop'
$root = Split-Path -Parent (Split-Path -Parent $PSScriptRoot)
$out = Join-Path $root 'deploy\shawaf-local-root.crt'
docker cp surv_proxy:/data/caddy/pki/authorities/local/root.crt $out
if (-not (Test-Path $out)) { throw 'Could not copy the certificate. Is the stack running? (docker compose ps)' }
certutil -user -addstore Root $out
Write-Host "Installed. Open https://localhost:8443"
Write-Host "Phone: send $out to the phone and install it (Android: Settings > Security > Install a certificate > CA certificate)."
