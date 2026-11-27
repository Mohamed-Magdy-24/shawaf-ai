<#
Saves a password-protected copy of the photo key (EDGED_ENCRYPTION_KEY) so a restored backup can open its photos.
    powershell -ExecutionPolicy Bypass -File deploy\windows\backup-key.ps1 -To E:\    (a USB stick, not this PC's disk)
    powershell -ExecutionPolicy Bypass -File deploy\windows\backup-key.ps1 -Check E:\shawaf-key-backup.json
-To writes shawaf-key-backup.json, encrypted with a password you type (AES-256, PBKDF2). Keep the password separately.
-Check asks for the password and tells you if the file opens and matches the key now in .env. The key is never printed.
NOT run by the author (no Windows machine).
#>
param([string]$To = '', [string]$Check = '')
$ErrorActionPreference = 'Stop'
$root = Split-Path -Parent (Split-Path -Parent $PSScriptRoot)
$line = Get-Content (Join-Path $root '.env') | Where-Object { $_ -match '^\s*EDGED_ENCRYPTION_KEY=' } | Select-Object -First 1
if (-not $line) { throw 'EDGED_ENCRYPTION_KEY not found in .env' }
$key = ($line -replace '^\s*EDGED_ENCRYPTION_KEY=', '').Trim().Trim('"').Trim("'")
function Derive([string]$pw, [byte[]]$salt) {
    $k = New-Object System.Security.Cryptography.Rfc2898DeriveBytes($pw, $salt, 200000, [System.Security.Cryptography.HashAlgorithmName]::SHA256)
    $k.GetBytes(32)
}
function Read-Pw([string]$prompt) {
    $s = Read-Host $prompt -AsSecureString
    [Runtime.InteropServices.Marshal]::PtrToStringAuto([Runtime.InteropServices.Marshal]::SecureStringToBSTR($s))
}
if ($To) {
    $pw = Read-Pw 'Choose a password for the key backup'
    if ($pw.Length -lt 12) { throw 'Use at least 12 characters.' }
    if ($pw -ne (Read-Pw 'Type it again')) { throw 'The two passwords differ.' }
    $salt = New-Object byte[] 16; $iv = New-Object byte[] 16
    $rng = [Security.Cryptography.RandomNumberGenerator]::Create(); $rng.GetBytes($salt); $rng.GetBytes($iv)
    $aes = [Security.Cryptography.Aes]::Create(); $aes.Key = Derive $pw $salt; $aes.IV = $iv
    $plain = [Text.Encoding]::UTF8.GetBytes($key)
    $ct = $aes.CreateEncryptor().TransformFinalBlock($plain, 0, $plain.Length)
    $hmac = New-Object Security.Cryptography.HMACSHA256(, (Derive ($pw + 'mac') $salt))
    $tag = $hmac.ComputeHash($iv + $ct)
    $out = Join-Path $To 'shawaf-key-backup.json'
    @{ v = 1; salt = [Convert]::ToBase64String($salt); iv = [Convert]::ToBase64String($iv); ct = [Convert]::ToBase64String($ct); tag = [Convert]::ToBase64String($tag) } | ConvertTo-Json | Set-Content $out -Encoding ASCII
    Write-Host "Saved $out. Keep the password somewhere else. Now run with -Check to prove it opens."
} elseif ($Check) {
    $j = Get-Content $Check -Raw | ConvertFrom-Json
    $pw = Read-Pw 'Password'
    $salt = [Convert]::FromBase64String($j.salt); $iv = [Convert]::FromBase64String($j.iv); $ct = [Convert]::FromBase64String($j.ct)
    $hmac = New-Object Security.Cryptography.HMACSHA256(, (Derive ($pw + 'mac') $salt))
    if ([Convert]::ToBase64String($hmac.ComputeHash($iv + $ct)) -ne $j.tag) { Write-Host 'FAIL wrong password or damaged file'; exit 1 }
    $aes = [Security.Cryptography.Aes]::Create(); $aes.Key = Derive $pw $salt; $aes.IV = $iv
    $back = [Text.Encoding]::UTF8.GetString($aes.CreateDecryptor().TransformFinalBlock($ct, 0, $ct.Length))
    if ($back -eq $key) { Write-Host 'PASS the backup opens and matches the key in .env' } else { Write-Host 'FAIL it opens but differs from the key in .env'; exit 1 }
} else { Write-Host 'Use -To <folder> or -Check <file>.' }
