# Shawaf AI — Workstation Live-Test & Identity Enablement Guide

**Authority**: `OWNER_AUTHORIZATION_LOCAL_DEV.md` (Updated 2026-11-17)  
**Governance State**: Workstation Live-Testing Authorized for SPK-01 (ZKTeco), SPK-03 (NVR/Camera RTSP), SPK-04 (SQL Server), DEC-03..08, and Face Recognition / Employee Identification ("Who & Where").  
**Sole Remaining Restriction**: Server/GPU hardware procurement (`BLK-002` / `OQ-011`) remains DEFERRED; entire stack executes on Owner's workstation/PC.  
**Multi-Site Isolation**: Sites strictly isolated via PostgreSQL 16 Row Level Security (RLS) under codes `BNF` and `RNF`.

---

## 1. Quickstart: Launching the Workstation Edge Stack

The full edge surveillance stack runs via Docker Compose on the workstation:

```bash
cd Industrial_AI_Surveillance_Project
docker compose -f deploy/docker-compose.local.yml up -d
```

### Stack Components & Health Endpoints

| Container | Service | Port / Protocol | Health / Verification |
| :--- | :--- | :--- | :--- |
| `surv_postgres` | PostgreSQL 16 with RLS | `localhost:5432` | `psql -U app_runtime -d surveillance` |
| `surv_go2rtc` | WebRTC / RTSP Restreamer | `localhost:1984` | `http://localhost:1984/` |
| `surv_mediamtx` | RTSP Simulation Gateway | `localhost:8554` | `rtsp://localhost:8554/` |
| `surv_edged` | Core Daemon & Outbox Engine | `localhost:8080` (HTTP), `50051` (gRPC) | `http://localhost:8080/healthz` |
| `surv_camsim` | Synthetic Camera Simulator | Internal loop | `rtsp://mediamtx:8554/cam_bnf_gate_01` |
| `surv_ai_worker` | CV Safety Worker (YOLOX) | Edge Ingestion | Consumes RTSP, submits structured events |

---

## 2. Onboarding NVRs and Real IP Cameras

Administrators and Security Managers (`role: security_manager`, `role: senior_management`, `role: admin`) can onboard cameras and NVRs either through the Flutter UI (`Onboard Camera Screen`) or via authenticated REST endpoints.

### 2.1 Testing Appliance Reachability (Probe)

Before persisting an appliance, probe the RTSP socket to verify network routing, latency, and RTSP handshake without storing plaintext credentials:

```bash
curl -X POST http://localhost:8080/api/v1/sites/11111111-1111-1111-1111-111111111111/cameras/test-connection \
  -H "Authorization: Bearer <JWT_TOKEN>" \
  -H "Content-Type: application/json" \
  -d '{
    "vendor": "HIKVISION",
    "host_ip": "192.168.1.50",
    "port": 554,
    "channel": 1,
    "username": "admin",
    "password": "factoryCameraPassword123"
  }'
```

**Expected Response**:
```json
{
  "reachable": true,
  "sanitized_url": "rtsp://***:***@192.168.1.50:554/Streaming/Channels/102",
  "latency_ms": 14.2,
  "rtsp_status": "RTSP/1.0 200 OK"
}
```

### 2.2 Vendor URL Construction Heuristics

The daemon automatically maps appliance presets into sub-stream RTSP paths:

- **Hikvision**: `rtsp://[user]:[pass]@[ip]:[port]/Streaming/Channels/[channel]02`

### Hikvision notes
- Channel number: the path is the channel number followed by `01` (main) or `02` (sub). Camera 1 is `101` and `102`. Cameras on an NVR numbered 33 and up (IP channels) keep their number: channel 33 is `3301` and `3302`. The add-camera form and the NVR page build these for you.
- Ports: RTSP is 554. ONVIF is on port 80 by default. Port 8080 is blocked by the server's camera-address policy, so an ONVIF service on 8080 must be moved to 80 or another port.
- H.265: many Hikvision cameras send H.265 by default. Browsers often cannot play it. The server registers an H.264 converter (ffmpeg inside go2rtc) next to every live stream, so go2rtc converts only when the viewer needs it. Set `GO2RTC_H264_FALLBACK=off` to turn that off. Converting uses CPU on the server, so for many cameras set the camera sub stream to H.264.
- ONVIF: in Add camera, enter the address, user and password and press Detect. The server asks the camera for its brand, streams, codec and size, and fills the path from the stream you pick. The camera user needs ONVIF rights, and the camera clock may differ (the server corrects for it).
- Not yet tested against a real Hikvision camera or NVR. Run the connection test and watch the live view on one camera first.
- The site's recorder is a Hikvision DS-96128NXI-S16 (128-channel NVR, firmware V5.03.417 build 260729). Streams and ISAPI calls go to the NVR, not to each camera: the RTSP path uses the NVR's channel number, ISAPI runs on the NVR address, and both support the 128-channel range. Firmware V5 exposes ISAPI and ONVIF; keep the recorder's firmware in mind when a call differs from the camera-only documentation. Do not put the recorder's serial number in the repository.

- **Dahua**: `rtsp://[user]:[pass]@[ip]:[port]/cam/realmonitor?channel=[channel]&subtype=1`
- **Tiandy**: `rtsp://[user]:[pass]@[ip]:[port]/video2`
- **Generic / Custom**: `rtsp://[user]:[pass]@[ip]:[port]/[custom_path]`

### 2.3 Registering a Camera Appliance

```bash
curl -X POST http://localhost:8080/api/v1/sites/11111111-1111-1111-1111-111111111111/cameras \
  -H "Authorization: Bearer <JWT_TOKEN>" \
  -H "Content-Type: application/json" \
  -d '{
    "name": "BNF North Perimeter Gate",
    "vendor": "HIKVISION",
    "host_ip": "192.168.1.50",
    "port": 554,
    "channel": 1,
    "username": "admin",
    "password": "factoryCameraPassword123",
    "fps_target": 15,
    "zones": ["bnf_zone_restricted_01"]
  }'
```

*Note: All RTSP credentials are encrypted via AES-256-GCM using `EDGED_ENCRYPTION_KEY` in PostgreSQL and scrubbed in all API representations.*

---

## 3. Personnel Enrollment & "Who & Where" Presence

### 3.1 Single Employee Enrollment (with Photo)

Upload an employee RGB reference photo via multipart form:

```bash
curl -X POST http://localhost:8080/api/v1/sites/11111111-1111-1111-1111-111111111111/employees \
  -H "Authorization: Bearer <JWT_TOKEN>" \
  -F "employee_id=EMP-1042" \
  -F "full_name=Tarek Mahmoud" \
  -F "department=OPERATIONS" \
  -F "photo=@/path/to/employee_photo.jpg"
```

The system:
1. Accepts a JPEG or PNG photo, up to 5 MB.
2. Securely persists photo to `/var/lib/surveillance/evidence/{site_id}/employees/{employee_id}.jpg`.
3. Does not compute or store any face embedding. Face matching is not built yet, and the embeddings export returns HTTP 501.

### 3.2 Bulk CSV Import

```bash
curl -X POST http://localhost:8080/api/v1/sites/11111111-1111-1111-1111-111111111111/employees/import \
  -H "Authorization: Bearer <JWT_TOKEN>" \
  -H "Content-Type: text/csv" \
  --data-binary @employees_bnf.csv
```

CSV format:
```csv
employee_id,full_name,department
EMP-201,Ahmed Mansour,OPERATIONS
EMP-202,Hossam Samir,SAFETY
EMP-203,Mona Gamal,LOGISTICS
```

### 3.3 Querying Real-Time Presence ("Who & Where")

```bash
curl -X GET http://localhost:8080/api/v1/sites/11111111-1111-1111-1111-111111111111/presence \
  -H "Authorization: Bearer <JWT_TOKEN>"
```

**Response**:
```json
{
  "site_id": "11111111-1111-1111-1111-111111111111",
  "total_present": 1,
  "presence": [
    {
      "site_id": "11111111-1111-1111-1111-111111111111",
      "employee_id": "EMP-201",
      "full_name": "Ahmed Mansour",
      "department": "OPERATIONS",
      "camera_id": "bnf_cam_01",
      "zone_id": "bnf_zone_restricted_01",
      "confidence": 0.94,
      "last_seen_at": "2026-11-17T10:15:30Z"
    }
  ]
}
```

---

## 4. Flutter Web & Cross-Platform Client

The Flutter application runs in desktop browsers or mobile devices:

```bash
cd mobile-app
flutter run -d chrome --web-port 3000
```

### Navigation & Screens
- **Alert Inbox**: Displays real-time SEV1/SEV2/SEV3 safety alerts with countdown timer and state workflow (NEW -> ACKNOWLEDGED -> RESOLVED / DISMISSED).
- **Cameras**: Live WebRTC feeds with polygon safety exclusion overlays.
- **Onboard Camera Screen**: typed-in address and stream path, admin-only reachability testing, and interactive polygon zone drawing.
- **Personnel & Presence Screen**:
  - *Who & Where Tab*: Real-time location of identified employees across cameras.
  - *Enrolled Directory Tab*: Identity directory with Single Enrollment and Bulk CSV Import.

### Live view start time
- The picture can only start at the camera's next key frame (I frame). The wait is on average half of the camera's I-frame interval. Measured end to end (browser, edged, relay, simulated camera with a 2 s I-frame interval): median about 0.9 s, 0.7 to 1.5 s range. The server side (lookup, relay, answer) takes about 10 to 16 ms.
- Live views open the camera's sub stream, not the main stream. The server switches the saved Dahua or Hikvision URL to its sub stream (subtype=1, or a channel ending in 02). A camera with no such stream falls back to the saved URL. Other makers use the saved URL as it is.
- For the fastest start set the camera's sub stream I-frame interval to 1 second (equal to its frame rate, for example 25 at 25 fps). Many cameras ship with 2 to 4 seconds, and "smart" or "+" codecs (H.264+, H.265+) can use far more, which makes the picture appear late.
