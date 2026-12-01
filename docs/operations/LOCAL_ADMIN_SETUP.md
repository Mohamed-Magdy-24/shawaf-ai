# Local Windows setup and test

This update removes all old application accounts once. Old passwords will no longer work. Camera/event/employee records are kept. New installations have no accounts and no sample cameras. There is no public signup, no web bootstrap page and no role editor.

Paste one command at a time, wait for it to finish, then go to the next step. These are PowerShell commands, not text to paste into the app. Never paste terminal output back into PowerShell.

## 1. Before you start

1. Close the coding assistant so it cannot edit files during the update.
2. Keep Docker Desktop running. Leave existing Docker volumes and the repository's `.env` file alone. Never use `docker compose down -v`.
3. Ask your IT person to keep a secure backup of the existing database and `.env` before applying the update. The script makes a local `.env` backup, but that is not a separate disaster-recovery backup.
4. Open the Shawaf project folder in File Explorer. Click the address bar, type `powershell`, then press Enter. The window must open in the project folder.
5. Check for local changes:

```powershell
git status --short
```

If it prints any changed files, stop and ask for help instead of discarding them. If it prints nothing, download the reviewed update:

```powershell
git pull --ff-only
```

If it fails, stop. Do not run provisioning on a partial update.

## 2. Rebuild services and apply the account migration

Paste this into that PowerShell window, then press Enter:

```powershell
powershell -NoProfile -ExecutionPolicy Bypass -File .\deploy\windows\provision-local.ps1
```

Wait for `Local provisioning complete`. The script retains existing secrets, applies migration 00008 (the one-time account cleanup), rebuilds the backend and AI worker, and recreates services. Backend startup upgrades encrypted-camera storage. Existing earlier schema migrations are assumed present from the previous setup; do not manually reset the database. The script checks API and PostgreSQL health before declaring completion. It does not start camera inference. If it stops on a missing key or encryption failure, do not generate a replacement key. Follow the recovery section below.

## 3. Create your IT admin

Run:

```powershell
powershell -NoProfile -ExecutionPolicy Bypass -File .\deploy\windows\bootstrap-admin.ps1
```

Type a username of 3-64 letters/numbers, dots, underscores or hyphens. The first character must be a letter or number. Type a unique password of 14-256 characters, then repeat it. Password characters are hidden. Do not paste it into chat or put it into a command. Use your password manager to keep it.

The script prints a success message, never the password. Bootstrap is closed after the first success. A second attempt must fail. Docker administrative access on this computer remains powerful: protect the Windows account and Docker access.

## 4. Build the console, sign in and create staff accounts

In the same PowerShell window, enter the console folder:

```powershell
cd mobile-app
```

Build it and wait for the build to finish successfully:

```powershell
flutter build web --release --no-web-resources-cdn
```

Return to the project folder:

```powershell
cd ..
```

Start the local web server:

```powershell
python .\serve_web.py
```

If Flutter or Python is not installed, stop and ask IT to install the project prerequisites rather than skipping the build. Keep this window open, open Chrome and enter `http://127.0.0.1:3000`. Sign in with the new admin credentials. Refreshing the page signs you out because tokens live in memory, not browser storage.

Open Accounts. Click CREATE ACCOUNT, choose the staff username, type and repeat its password, then Save. New accounts are ordinary operators. Operators can use site/camera/NVR/staff/alert workflows and explicit inference controls, but cannot manage accounts. No one can change account roles. Accounts provides Reset password and Disable/Enable. Logout signs out all sessions of that account, including retained refresh tokens. Password changes and disable invalidate access/refresh/WebSocket sessions and stop live media through a checked relay, normally within a few seconds. Active media renews its internal lease after current account authorization, and worker leases renew only while the worker reports that camera running. Idle/abandoned leases expire. No manual STOP/START is required for renewal. Existing browser UI may remain visible until the next request.

If login fails, check the generic username/password message. After five wrong attempts the account is locked for 15 minutes. Wait or ask the admin to reset it. A disabled-account message is shown only after the correct password is supplied.

## 5. Add the first Dahua camera

1. Choose the correct factory/site at the top.
2. Open Cameras, then Add Camera.
3. Type a useful camera name, such as Factory entrance. In Device IP / Host type `10.10.10.110` and in RTSP Port type `554`. In FPS Target type your own whole number from 1 to 60 (for example `5`). Nothing is filled in for you. Type the camera's actual username and password locally in the app, never in chat. This is the camera login, not the new Shawaf admin login.
4. In RTSP stream path type the path from the camera or NVR manual, for example `/cam/realmonitor?channel=1&subtype=0` for a Dahua main stream. The path is required. If camera IT confirms another channel or substream, type that camera's own path. The same path is used for test and save.
5. Click TEST CONNECTION (shown only when you are signed in as the administrator). Only treat it as passed when all stages pass, including a decoded frame. A TCP connection or saved record is not a working picture.
6. Click SAVE CAMERA (NO AUTO-START). Open VIEW STREAM. Wait for an actual picture, not CONNECTING.
7. Click START INFERENCE only when ready. Check Actual worker zones/runtime and real events. Click STOP INFERENCE to stop the worker.

Only `rtsp://` with a fixed numeric IP is supported in this hardened local version. Hostnames and RTSPS are deliberately rejected. Redirects, metadata/link-local, multicast and unspecified targets are blocked. The guard uses interleaved RTSP-over-TCP. The known camera IP `10.10.10.110` fits this restriction. Do not expose the internal relay or go2rtc ports to your network.

## 6. Prove a real CRITICAL restricted-zone event

The demo worker uses the whole frame as its configured restricted area. Check Actual worker zones before testing. Use one camera first.

1. Open the saved camera and wait for a real picture. Click START INFERENCE once.
2. Click ACTUAL WORKER ZONES. Confirm the camera is running/online, decoded FPS is moving, and the polygon covers the whole frame. If it does not, stop and ask for help. Do not assume the detector is working.
3. With permission, have one person enter the picture safely, stand clearly visible for several seconds, then leave. Do not enter a dangerous working area for this test.
4. Open Alerts/Inbox for the same site and open the new alert. It must be a real `restricted_zone.entry.detected` event with severity `CRITICAL`, the correct camera/site/time, and a snapshot of that person. The app may label CRITICAL as SEV1. If there is no new event or snapshot, the test has not passed.
5. Acknowledge the alert, then resolve it. Refresh the list and confirm its state stays resolved. If an action fails, keep the error and stop calling that action successful.
6. Return to the camera and click STOP INFERENCE when the trial is finished. Confirm runtime reports stopped. Saving a camera or opening video alone never starts detection.

Compare the timestamp/camera/site and actual picture. Do not infer success just from a green health badge. COCO person detection is not PPE detection, identity recognition or a security certification. Staff enrollment saves a photo and employee record only. Camera-to-person recognition is not built, and no placeholder vectors are stored. Multi-camera capacity has not been measured.

## 6b. Adding a camera: what you must enter, and who can test it

- Add camera has no prefilled values. You must type the device address, the RTSP stream path and the FPS target (a whole number from 1 to 60). The server rejects a camera without them. The hints on screen are examples only.
- Only an administrator sees TEST CONNECTION. Operators do not see the button. Operators can still save a camera, but a camera should be tested by an administrator first. The test allows ports 1 to 65535 and gives up after 6 seconds.
- Existing cameras (for example cam_d51) keep the FPS target already stored for them and need no change. A camera that has no stored target shows "not set".
- The database now keeps future event partitions ready: edged creates the next 36 months on start and once a day. No manual step is needed. Provisioning applies migration 00011 once as the database superuser.

## 7. If video or inference does not work

### The AI worker needs a real model file

The worker no longer starts without a real model, and it no longer falls back to the test models. The model is `data/models/yolox_nano_fp32.onnx` (YOLOX-Nano, about 3.6 MB). It is part of the repository, and the local compose file mounts the `data/models` folder into the worker as `/app/models`. A normal `git pull` keeps it, so your existing install needs no new step. Its SHA-256 must be `c789161ed43c8269fcd4e67c67eeeb4e80c622da2eb296a20bc6007bd18a0b7d`.

Check it from the project folder:

```powershell
(Get-FileHash .\data\models\yolox_nano_fp32.onnx -Algorithm SHA256).Hash
```

If the file is missing or the hash differs, restore it from git. Do not copy another file over it:

```powershell
git checkout -- data/models/yolox_nano_fp32.onnx
```

Then rebuild the worker (`docker compose --env-file .env -f deploy/docker-compose.local.yml up -d --build ai-worker`). If the worker container keeps restarting, read its log: `docker compose --env-file .env -f deploy/docker-compose.local.yml logs --tail 50 ai-worker`. The line "Refusing to start inference without a model" means the file is not visible inside the container. Events now record the model file name and `sha256:` plus the first 12 characters of its hash as the model version.

Keep the web-server PowerShell window open. Open a SECOND PowerShell window from the project folder in File Explorer, the same way as step 1. Do not run diagnostics from the `mobile-app` subfolder.

First check the services are running:

```powershell
docker compose --env-file .env -f deploy/docker-compose.local.yml ps
```

Then read only the relay rejection lines from the backend container log:

```powershell
docker compose --env-file .env -f deploy/docker-compose.local.yml logs --tail 200 edged | Select-String -SimpleMatch '[RTSPGuard]'
```

The relay writes to the backend's normal container log, not a separate file. You can also open Docker Desktop, Containers, `surv_edged`, then Logs and search for RTSPGuard. Repeat TEST CONNECTION once, note the time, then run the command again. A typical safe line is `rejected reason=transport_rejected`. These lines contain fixed reason codes only, never the camera address, URL or password.

| Reason code | What to check |
|---|---|
| upstream_connect_failed | Camera power, cable, VPN/routing and port. Test from this PC's network. |
| camera_auth_rejected | Actual camera username/password and camera lockout. Do not keep guessing. |
| camera_auth_unsupported | Camera authentication mode needs review. Do not turn authentication off. |
| sdp_control_rejected or redirect_rejected | Camera returned an unsupported target/control. Do not disable the guard. |
| transport_rejected | Camera did not return usable TCP interleaved transport. |
| sdp_invalid or response_header_invalid or protocol_invalid | Camera's reply could not be accepted. Give IT the reason and test time. |
| request_target_rejected | Decoder used an unknown or unsafe media control. |
| authorization_rejected or lease_unavailable | Sign in again, reopen the player and retry. Account access or session may have ended. |
| sdp_control_limit or packet_size_invalid | Reply exceeded the relay safety limits. Ask IT to review it. |

No RTSPGuard line does not prove the camera works. Check the test's five-stage result and actual picture. For other backend failures, read the recent backend log locally:

```powershell
docker compose --env-file .env -f deploy/docker-compose.local.yml logs --tail 100 edged
```

If video works but no CRITICAL event appears, read the worker log locally:

```powershell
docker compose --env-file .env -f deploy/docker-compose.local.yml logs --tail 100 ai-worker
```

If only the live player fails, read the internal gateway log locally:

```powershell
docker compose --env-file .env -f deploy/docker-compose.local.yml logs --tail 100 go2rtc
```

Other services' logs can contain sensitive data. Read them locally; do not paste full logs, camera URLs, tokens or `.env` into chat. Share only the relay reason code, failed test stage and time, or a screenshot with secrets hidden. Do not use `docker compose config` as a diagnostic to share: it can expand secrets. Do not delete volumes, reset accounts or rotate the encryption key to fix video.

## 8. Back up and recover the encryption key

The camera URL and NVR credentials are encrypted using `EDGED_ENCRYPTION_KEY` in the existing `.env`. That key is not in Git. The app needs the same key after a reinstall or restore. The key must contain at least 32 characters. An existing shorter key is rejected, never silently regenerated; ask IT to plan an explicit migration.

Have IT store the complete `.env` and matching database backup in an encrypted backup location, separate from the computer, with access limited to the responsible IT person. `.local-backups` inside the project is only a convenience copy. Never send `.env`, its backup, database dumps or passwords in chat, screenshots or email.

If startup reports an encryption/key failure:

1. Stop. Do not delete camera records, database volumes or `.env`.
2. Ask IT to restore the matching original `.env` from the secure backup, then run provisioning again.
3. If the original key is lost, the encrypted camera/NVR credentials cannot be recovered. IT must plan explicit re-entry of those camera credentials. Do not silently rotate the key or erase operational data.

If the only admin password is lost, bootstrap does not reopen. There is no backdoor/default login. Ask IT for a deliberate local account recovery procedure. This release does not yet provide a tested lost-admin recovery wizard.

## 9. What is not built or not verified

Built and locally exercised: account bootstrap/administration, manual camera registration, digest-authenticated video decoding, live player, explicit worker START/STOP, person-in-restricted-zone event/snapshot, alert workflow, analytics and web export. Enrollment stores photos and placeholder vectors, not working biometric identity matching.

Not built: face recognition/camera-to-enrolled-person matching, fire/robbery detection, PPE detection, automatic network scanning for cameras (ONVIF detection of one camera you name is built), a role editor or a tested lost-only-admin recovery wizard. The restricted zone for this demo is the whole frame, not a finished zone editor.

Linux-hosted PostgreSQL/API/worker/go2rtc and Chromium were tested. PowerShell was parser/fixture tested on PowerShell 7, not executed on Windows 5.1 or your PC. The real factory network/camera and a full Docker Desktop upgrade remain local acceptance checks. Do not deploy this as production-certified software.

## If the internal video gateway cannot delete a session producer

The relay first closes the media path and drops its camera credential mapping, then retries go2rtc producer deletion three times. If all attempts fail it logs a generic warning; the closed relay still prevents that producer from receiving camera media, but a stale producer entry can remain in go2rtc. This release has no persistent cross-restart cleanup queue. IT should check gateway health and restart only the `go2rtc` service after the fault is fixed. That restart interrupts current viewers, not the AI worker. New live producers are created on demand when viewers reconnect. Do not expose gateway administration ports or delete database volumes as a cleanup step.
