# Actual local browser evidence

Chromium drove the built Flutter web application against a real Go API and real
Postgres. Test operator login was used; production/factory credentials were not
used. The RTSP stream was a real authenticated local server publishing the
Ultralytics bus test image, not a physical factory camera.

- Screens in this folder were actually rendered. Navigation fetched actual API
  responses, including a real unavailable-worker state in the initial sweep.
- `nvr-saved` shows selected channels 1 and 2 persisted through the form, with
  explicit inference NOT started. Empty-channel save was rejected first. Probes
  were exercised, but channel decode results were not preserved before SAVE
  replaced the list. Do not infer successful channel video from registration.
- `webrtc.json` records a real browser RTCPeerConnection through the authenticated
  backend gateway to real go2rtc 1.9.15. A video element decoded 640x360 frames.
  `webrtc-frame.png` shows the decoded test image. This is a transport harness,
  not proof that every Flutter player state is correct.
- `app-camera-detail` captures an older, stopped proof camera's STALE state. A
  later attempt to target the current camera's VIEW STREAM control timed out
  in automation. Flutter START/STOP/reconnect buttons are not yet certified by
  browser control tests, even though API/worker start and stop passed separately.
- `results.json` is from a completed earlier sweep, not from the later automation
  attempts. Several capture passes overwrite screenshots. Do not compare their
  timestamps as a single uninterrupted test.
- User's Windows machine, pinned Docker image, physical NVR, external-network ICE,
  mobile widths, and every screen/control good+bad combination remain unverified.

Known visual limitations: long inventory headings truncate in KPI cards; dense
navigation is desktop-oriented. These screenshots are evidence, not a design pass.

## Unverified continuation checkpoint
Flutter receive-only transceiver, ICE gathering wait, and streamless-track attach
are now patched. Latest browser run selected the current camera using a
newest-first test ID and confirmed video element width=640,height=360,readyState=4.
However the screenshot still shows the connecting surface, so visible Flutter
pixels are NOT verified. Earlier HUD-only blank screenshots were not a pass.
START/STOP/reconnect buttons were clicked with actual runtime assertions in
inference-buttons.json, but bad-state combinations remain incomplete.
Windows provision-local.ps1 is a draft: ASCII/parser checked only, no real Windows
or Docker execution. Do not run until its follow-up review is complete.
NVR added spacing is built but not yet visually inspected in this checkpoint.

## Visible Flutter player result, 17:30 checkpoint
A subsequent current-camera run waited for actual video readiness before capture.
`app-camera-detail.png` was directly inspected: the real Flutter viewport shows
the bus/person frame, not a helper overlay. Video element reports 640x360 and
readyState 4; current-camera ID matched. STOP gave empty runtime, START restored
the selected camera, and reconnect produced successful SDP. These are good-path
checks. Wrong-role/unavailable-worker player-button combinations remain partial.
`nvr-spacing.png` was inspected after the spacing change: fields are separated,
all labels/buttons readable at desktop width. Physical NVR and mobile layout are
not verified. UI manual two-channel save remains the earlier separate proof.
