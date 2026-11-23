# Bounded security review, not a production certification

Implemented locally: manager-only camera probe/register/start, site checks,
shared resolved-first-target policy, two simultaneous backend probes, one worker
pipeline by default, dedicated control token separate from ingestion, no host
control port, bind to container interface, internal HTTP redirect refusal,
RTSP userinfo and complete query redaction, required Compose secrets. Inventory
save does not start inference. Compose has no preloaded go2rtc streams and
explicitly overrides camera startup environment variables to empty values.

Remaining risks:
- Controlled local RTSP 302 tests proved ffmpeg 4.4.2 and go2rtc 1.9.15 contact
  a secondary RTSP endpoint. ffmpeg whitelist blocks non-RTSP transport schemes
  (rtsp/rtsps/tcp/tls/rtp/udp retained for RTSP and RTSPS), but does NOT disable
  redirects to another reachable RTSP target. No disable option was found in
  ffmpeg's RTSP demuxer. go2rtc source follows 301/302 and restores authentication.
  An authenticated camera-management operator can register an attacker-controlled
  RTSP source which redirects. This permits reachable-host connection attempts,
  and potentially forwarding camera credentials. Raw arbitrary response bodies
  are not returned by the camera probe, but SDP/codec/decode results are observable.
  DNS rebinding between validation and worker/gateway connect is also residual.
- This deployment deliberately permits private LAN and loopback cameras. It must
  not be offered as a general-purpose untrusted URL fetcher.
- Optional deployment hardening: firewall/DOCKER-USER or orchestration egress
  policy should allow ai-worker/go2rtc/edged only to approved camera IPs and RTSP
  ports, plus required private service ports, and deny metadata/link-local and
  other destinations. Apply rules outside the containers and preserve established
  traffic. No host-specific firewall rules are auto-installed or claimed tested.
- Camera stream URLs (including passwords) remain plaintext in the local DB.
  NVR appliance password uses the existing encryption layer, but this does not
  encrypt camera stream URLs. Use encrypted disk/DB backups and a private trusted
  deployment; at-rest camera secret encryption is not established.
- Required secrets now fail Compose config before startup if missing. Existing
  users must populate .env keys, including new independent WORKER_CONTROL_TOKEN.
  Do not copy placeholder strings as real secrets. Existing database passwords
  must match the DB roles; changing .env does not rotate existing DB passwords.
- Physical camera brands/firmware, actual PC capacity, outside-LAN WebRTC ICE,
  production threat model and all forms of malicious camera/codec data are not
  certified by these tests. The final screen/control matrix lists evidence gaps.

## Deployment condition for unresolved RTSP redirect behavior
Only use trusted, fixed-IP cameras on an isolated camera network. Do not enter
untrusted sources. Until a tested host-level destination allowlist is installed,
the application alone cannot enforce this condition or prevent redirected RTSP
connections and camera credential forwarding. This is a conditional local demo,
not approval for exposure to an untrusted network.
