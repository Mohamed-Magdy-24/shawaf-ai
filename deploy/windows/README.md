# Windows local provisioning

Follow [Local admin setup](../../docs/operations/LOCAL_ADMIN_SETUP.md).

`provision-local.ps1` preserves existing secrets and operational records, but the first account migration deliberately removes all old application accounts. It creates no replacement login. Run `bootstrap-admin.ps1` locally afterward to choose the first IT admin username and password. No password is passed on the command line or saved by that script.

Keep the original encryption key and matching database backup. Never use `down -v` as an upgrade step. The scripts have not been run on the user's Windows computer.
