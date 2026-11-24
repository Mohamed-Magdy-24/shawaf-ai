#Requires -Version 5.1
# Local Docker administrative access only. No HTTP bootstrap endpoint exists.
[CmdletBinding()]
param()
$ErrorActionPreference='Stop'
$root=Split-Path (Split-Path $PSScriptRoot -Parent) -Parent
Set-Location $root
Write-Host 'Reset the existing IT admin password. The admin username must already exist. No data is deleted.'
$username=Read-Host 'Existing admin username (3-64 letters/numbers/dot/underscore/hyphen)'
$password=Read-Host 'NEW password (14-256 characters)' -AsSecureString
$confirm=Read-Host 'Repeat new password' -AsSecureString
$p1=[IntPtr]::Zero;$p2=[IntPtr]::Zero;$process=$null
try {
 $p1=[Runtime.InteropServices.Marshal]::SecureStringToBSTR($password)
 $p2=[Runtime.InteropServices.Marshal]::SecureStringToBSTR($confirm)
 $plain=[Runtime.InteropServices.Marshal]::PtrToStringBSTR($p1)
 if($plain -cne [Runtime.InteropServices.Marshal]::PtrToStringBSTR($p2)){throw 'Passwords did not match. Nothing changed.'}
 $payload=@{username=$username;password=$plain}|ConvertTo-Json -Compress
 # Fixed native argument list: password never appears in command line, env or disk.
 $info=New-Object Diagnostics.ProcessStartInfo
 $info.FileName='docker'
 $info.Arguments='compose --env-file .env -f deploy/docker-compose.local.yml exec -T edged /app/edged reset-admin'
 $info.UseShellExecute=$false;$info.RedirectStandardInput=$true
 $process=New-Object Diagnostics.Process;$process.StartInfo=$info
 if(-not $process.Start()){throw 'Could not start local Docker command.'}
 $process.StandardInput.WriteLine($payload);$process.StandardInput.Close()
 $process.WaitForExit()
 if($process.ExitCode -ne 0){throw 'Reset did not complete. No password was printed. Read the local status above.'}
} finally {
 if($p1 -ne [IntPtr]::Zero){[Runtime.InteropServices.Marshal]::ZeroFreeBSTR($p1)}
 if($p2 -ne [IntPtr]::Zero){[Runtime.InteropServices.Marshal]::ZeroFreeBSTR($p2)}
 $plain=$null;$payload=$null;$password.Dispose();$confirm.Dispose()
 if($process){$process.Dispose()}
}
