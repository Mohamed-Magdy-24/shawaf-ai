# Windows native-argument quoting fix

All inline `sh -c` programs were removed from reset_local_demo.ps1.
Shell source is now an LF file without BOM. The helper is copied into the
running Postgres container for ready/dump/sql operations; for evidence cleanup
it is read-only bind-mounted into a disposable container. Native argv contains
only paths and simple operation names, never shell quotes or shell source.

Verification:
- PowerShell 7.4.13 parser accepted the script; #Requires specifies 5.1 minimum.
- Actually evaluated the production function definitions and evidence command
  in PowerShell Legacy native-argument mode against an executable argv recorder.
- Recorded arguments in native-argv.jsonl, including Windows paths with spaces.
- Asserted exact helper destinations, ready/dump/sql operations, bind mount and
  evidence operation; no -c argument anywhere.
- POSIX sh syntax check passed; actual shell helper cleanup removed .JPG/.webp
  fixture files and failed safely with an unrelated .txt file still present.
- Helper source CRLF is explicitly normalized to LF without BOM at runtime.

Limitations: Windows PowerShell 5.1 and a Windows Docker engine are not
available in the validation environment. This is NOT a claimed 5.1 runtime
or full Docker pass. Legacy argument evaluation is narrower evidence.

Recovery from the reported failure: sites/users/operators were already restored
in the recreated DB. Rerunning from the top dumps and backs these up again,
then recreates operational data and retries cleanup. Previous timestamped
backups are not overwritten. Do not use the demo reset on production data.
