# Local Windows setup and test

This update removes all old application accounts once. Old passwords will no longer work. Camera/event/employee records are kept. New installations have no accounts and no sample cameras. There is no public signup, no web bootstrap page and no role editor.

## Before you start

1. Close Antigravity so it cannot edit files during the update.
2. Keep Docker Desktop running. Leave existing Docker volumes and the repository's `.env` file alone. Never use `docker compose down -v`.
3. Ask your IT person to keep a secure backup of the existing database and `.env` before applying the update. The script makes a local `.env` backup, but that is not a separate disaster-recovery backup.
4. Open the Shawaf project folder in File Explorer. Click the address bar, type `powershell`, then press Enter. The window must open in the project folder.
5. Run `git status --short`. If there are local changes, stop and ask for help instead of discarding them.
6. Run `git pull --ff-only`. If it fails, stop. Do not run provisioning on a partial update.

## Apply the update

Paste this into that PowerShell window, then press Enter:

```powershell
powershell -NoProfile -ExecutionPolicy Bypass -File .\deploy\windows\provision-local.ps1
```

Wait for `Local provisioning complete`. The script retains existing secrets, applies the one-time account cleanup and encrypted-camera storage upgrade, and rebuilds services. It does not start camera inference. If it stops on a missing key or encryption failure, do not generate a replacement key. Follow the recovery section below.

## Create your IT admin

Run:

```powershell
powershell -NoProfile -ExecutionPolicy Bypass -File .\deploy\windows\bootstrap-admin.ps1
```

Type a username of 3-64 letters/numbers, dots, underscores or hyphens. The first character must be a letter or number. Type a unique password of 14-256 characters, then repeat it. Password characters are hidden. Do not paste it into chat or put it into a command. Use your password manager to keep it.

The script prints a success message, never the password. Bootstrap is closed after the first success. A second attempt must fail. Docker administrative access on this computer remains powerful: protect the Windows account and Docker access.

## Sign in and create staff accounts

In the same PowerShell window run:

```powershell
cd mobile-app
flutter build web --release
cd ..
python .\serve_web.py
```

If Flutter or Python is not installed, stop and ask IT to install the project prerequisites rather than skipping the build. Keep this window open, open Chrome and enter `http://127.0.0.1:3000`. Sign in with the new admin credentials. Refreshing the page signs you out because tokens live in memory, not browser storage.

Open Accounts. Click CREATE ACCOUNT, choose the staff username, type and repeat its password, then Save. New accounts are ordinary operators. Operators can use site/camera/NVR/staff/alert workflows and explicit inference controls, but cannot manage accounts or export admin-only embeddings. No one can change account roles. Accounts provides Reset password and Disable/Enable. Logout signs out all sessions of that account, including retained refresh tokens. Password changes and disable invalidate access/refresh/WebSocket sessions and stop live media through a checked relay, normally within a few seconds. Active media renews its internal lease after current account authorization, and worker leases renew only while the worker reports that camera running. Idle/abandoned leases expire. No manual STOP/START is required for renewal. Existing browser UI may remain visible until the next request.

If login fails, check the generic username/password message. After five wrong attempts the account is locked for 15 minutes. Wait or ask the admin to reset it. A disabled-account message is shown only after the correct password is supplied.

## Add the first camera

1. Choose the correct factory/site at the top.
2. Open Cameras, then Add Camera.
3. Choose the real vendor, enter a useful name, the fixed numeric camera IP, TCP RTSP port (usually 554), channel, username and password. For the tested Dahua use the substream path `/cam/realmonitor?channel=1&subtype=0` if those channel settings match your camera.
4. Click Test connection. Only treat it as passed when all stages pass, including a decoded frame. A TCP connection or saved record is not a working picture.
5. Save. Open VIEW STREAM. Wait for an actual picture, not CONNECTING.
6. Click START INFERENCE only when ready. Check Actual worker zones/runtime and real events. Click STOP INFERENCE to stop the worker.

Only `rtsp://` with a fixed numeric IP is supported in this hardened local version. Hostnames and RTSPS are deliberately rejected. Redirects, metadata/link-local, multicast and unspecified targets are blocked. The guard uses interleaved RTSP-over-TCP. The known camera IP `10.10.10.110` fits this restriction. Do not expose the internal relay or go2rtc ports to your network.

## Restricted-zone test

The demo worker uses the whole frame as its configured restricted area. Check Actual worker zones before testing. Use one camera first. Have an authorized person enter and leave the frame safely, then check for a real restricted-area event and snapshot. Compare the timestamp/camera/site and actual picture. Do not infer success just from a green health badge. COCO person detection is not PPE detection, identity recognition or a security certification. Staff enrollment currently saves a photo and placeholder vectors, not working camera-to-person recognition. Multi-camera capacity has not been measured.

## Back up and recover the encryption key

The camera URL and NVR credentials are encrypted using `EDGED_ENCRYPTION_KEY` in the existing `.env`. That key is not in Git. The app needs the same key after a reinstall or restore. The key must contain at least 32 characters. An existing shorter key is rejected, never silently regenerated; ask IT to plan an explicit migration.

Have IT store the complete `.env` and matching database backup in an encrypted backup location, separate from the computer, with access limited to the responsible IT person. `.local-backups` inside the project is only a convenience copy. Never send `.env`, its backup, database dumps or passwords in chat, screenshots or email.

If startup reports an encryption/key failure:

1. Stop. Do not delete camera records, database volumes or `.env`.
2. Ask IT to restore the matching original `.env` from the secure backup, then run provisioning again.
3. If the original key is lost, the encrypted camera/NVR credentials cannot be recovered. IT must plan explicit re-entry of those camera credentials. Do not silently rotate the key or erase operational data.

If the only admin password is lost, bootstrap does not reopen. There is no backdoor/default login. Ask IT for a deliberate local account recovery procedure. This release does not yet provide a tested lost-admin recovery wizard.

## Verification boundary

Linux-hosted PostgreSQL/API/worker/go2rtc and Chromium were tested. PowerShell was parser/fixture tested on PowerShell 7, not executed on Windows 5.1 or your PC. The real factory network/camera and a full Docker Desktop upgrade remain local acceptance checks. Do not deploy this as production-certified software.

## If the internal video gateway cannot delete a session producer

The relay first closes the media path and drops its camera credential mapping, then retries go2rtc producer deletion three times. If all attempts fail it logs a generic warning; the closed relay still prevents that producer from receiving camera media, but a stale producer entry can remain in go2rtc. This release has no persistent cross-restart cleanup queue. IT should check gateway health and restart only the `go2rtc` service after the fault is fixed. That restart interrupts current viewers, not the AI worker. New live producers are created on demand when viewers reconnect. Do not expose gateway administration ports or delete database volumes as a cleanup step.
