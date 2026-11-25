# Your test on Windows: enroll yourself, record the incident, follow you between cameras

Status: written from the code and a Linux sandbox. These exact steps have NOT been run on a Windows PC with Docker. Where a step is unproven it says so.

Run one PowerShell command at a time, in the project folder (File Explorer, click the address bar, type `powershell`, press Enter).

## A. Update and start

1. `git status --short`  (you should see nothing; if it lists files, stop and ask)
2. `git pull --ff-only`  (you should see the update download, no error)
3. Make the face model folder: `New-Item -ItemType Directory -Force data\models\face`
4. Download the face detector (MIT licence): `Invoke-WebRequest https://github.com/opencv/opencv_zoo/raw/main/models/face_detection_yunet/face_detection_yunet_2023mar.onnx -OutFile data\models\face\yunet.onnx`
5. Download the face recogniser (Apache-2.0): `Invoke-WebRequest https://huggingface.co/imagent/auraface-onnx/resolve/main/auraface.onnx -OutFile data\models\face\auraface.onnx`  (about 260 MB, wait for the prompt to return)
6. Check the files are the exact reviewed ones: `Get-FileHash data\models\face\yunet.onnx, data\models\face\auraface.onnx -Algorithm SHA256 | Format-List Path, Hash`
   You should see yunet `8F2383E4DD3CFBB4553EA8718107FC0423210DC964F9F4280604804ED2552FA4` and auraface `D2C9D76203C75749D9FEE70353EB7698894F751CD9B6F562752596C553222C01`. If either differs, delete the file and stop. The worker also refuses a file that does not match.
7. For the two-camera test (section C) open `.env` and change `WORKER_MAX_PIPELINES=1` to `WORKER_MAX_PIPELINES=2`. Skip this for a one-camera test.
8. `powershell -NoProfile -ExecutionPolicy Bypass -File .\deploy\windows\provision-local.ps1`  (wait for `Local provisioning complete`)
9. Create the IT admin account (first install only). On a fresh install no account exists yet and there is no default password.
   Run: `powershell -NoProfile -ExecutionPolicy Bypass -File .\deploy\windows\bootstrap-admin.ps1`
   It asks three things, one after the other: a username (letters, numbers, dot, underscore, hyphen, 3 to 64 characters), a password (14 to 256 characters, nothing shows while you type), and the same password again.
   Success: the script prints "First admin created. Bootstrap is now closed. Sign in with the password you entered." It works once only. If you run it again it stops with "already-initialized" and changes nothing.
10. Open http://127.0.0.1:3000 (or the address your setup guide gives) and sign in with the username and password from step 9.
11. Create your first site in the app. The site list starts empty: no demo sites or cameras are installed.
12. To change the admin password later: Settings, Accounts, press "Reset password" on your own row and type a new one (14 or more characters).

## B. Enroll yourself

1. Open Team, press Enroll.
2. Type your name and employee ID, save.
3. Open your card, add 3 to 5 photos of your face: front, slightly left, slightly right, good light, no sunglasses. You should see the photo count go up. Photos are stored encrypted and only the admin can see them.
4. Open Settings, Identity. Turn on Face matching. Turn on Cross-camera linking. Both start OFF. You should see "Last changed by <your account>".
5. Add your camera (Cameras, Add camera), press Test connection, then start it. You should see live video and "streaming".

## C. Cross-camera test with one real camera

The system links a person between cameras by appearance and time (default: within 120 s). It cannot tell a real second camera from a second entry, so you can simulate the second view. Pick one:

- Option 1, same stream twice: add a second camera entry with the same RTSP address and a different name. Needs `WORKER_MAX_PIPELINES=2`. This proves the linking and the combined clip. It does NOT prove you moved between two places, because both entries see the same moment. Not run by me on Windows. I did not check whether the app allows a duplicate address; if it refuses, use option 2.
- Option 2, a recorded file as camera 2: record 20 s of yourself on your phone, then publish it as a stream (needs ffmpeg installed): `ffmpeg -re -stream_loop -1 -i C:\path\clip.mp4 -c:v libx264 -preset ultrafast -pix_fmt yuv420p -f rtsp -rtsp_transport tcp rtsp://127.0.0.1:8554/clip2`. Add a camera with the address `rtsp://mediamtx:8554/clip2` (the worker runs inside Docker, so it reaches the stream by that name). Not run by me on Windows. The sandbox used a host IP address instead.
- Real walking test: with one camera you can only test "leave view and come back". Walk out of view, wait under 120 s, walk back. It should stay one journey.

## D. Run the test

1. Walk into the camera view and stay clearly visible for about 5 s, face toward the camera.
2. Cross a safety zone you drew (Cameras, your camera, Worker zones), or trigger whatever violation you configured.
3. Wait about 30 s after you leave the zone.

## E. Passed or failed

Pass:
- Violations shows a new event for that camera with your name and a "lead to confirm" confidence. A face match is only a lead, never a final identification.
- Open the event: the incident video plays. It starts a few seconds before the violation and runs while you stay in view.
- Walk away and come back inside the grace period: the same incident continues. Come back after it closed: a NEW incident opens.
- Cross-camera: Presence or Timeline shows one journey with sightings on both cameras.
- Settings, Identity shows who last changed the switches; the audit trail records it.

Fail, and what it means:
- Event says "person" with no name: face too small, blurry or turned (quality gate), or Face matching is off, or the model files were refused (hash mismatch). Check the worker log: `docker compose -f deploy/docker-compose.local.yml logs ai-worker --tail 50`.
- No video: the camera did not stay streaming; check the camera card.
- Two journeys instead of one: appearance changed too much (clothes, light) or the gap passed 120 s. Person re-identification is a colour histogram only, so a different outfit will not link.
- Matches the wrong person: lower trust, raise nothing; tell me. Real accuracy on your camera is unproven.

Switch both identity switches off when finished.
