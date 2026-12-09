# HTTPS and phone access

The `proxy` service (Caddy) serves the web console and the API on one secure address:
**https://localhost:8443**. Its certificate comes from its own local authority, so browsers warn until
you trust that authority once.

## On the PC
1. Build the web console once: `cd mobile-app; flutter build web --release --no-web-resources-cdn`
   (the proxy serves `mobile-app/build/web`).
2. `cd deploy; docker compose -f docker-compose.local.yml up -d --build`
3. `powershell -ExecutionPolicy Bypass -File deploy\windows\enable-https.ps1` (installs the certificate for your Windows user).
4. Open https://localhost:8443. The old http://localhost:3000 console still works.

## From a phone on the same network
1. `powershell -ExecutionPolicy Bypass -File deploy\windows\enable-lan-access.ps1`
   It finds the PC's LAN address, adds it to the certificate, opens the firewall (private networks only)
   for TCP 8443 and TCP/UDP 8555, and sets the live-video address (`GO2RTC_WEBRTC_CANDIDATE`).
2. Send `deploy\shawaf-local-root.crt` (made by enable-https.ps1) to the phone (cable, Drive or chat).
3. In the app: Server address > "Install PC certificate (.crt)" and pick that file. Installing it in Android settings is not enough, the app keeps its own copy.
4. In the same box type the PC address, for example `10.10.10.199`. With no port the app uses `https://<address>:8443`. (A bare address used to mean http on port 80, where nothing listens.)
5. Phone and PC must be on the same Wi-Fi. If it still cannot connect, run `enable-lan-access.ps1` again and check that the Windows network is set to Private.
The firewall rules only accept connections from your own network segment (`LocalSubnet`). To narrow it further add `-RemoteAddress <phone address>`. Do not run this on a company or factory network without approval from its IT team: it makes the PC reachable by other devices there.
To switch LAN access off again (removes the firewall rules and the .env values): `enable-lan-access.ps1 -Off`. Without it everything stays on this PC only.

## Direct HTTPS on edged, with the app pinning the authority

The proxy above is one secure door. edged can also serve HTTPS itself, on its own listener,
with a certificate from a local authority the PC owns. That is the door the phone app can
*pin*: once the app has the authority's fingerprint, it trusts only certificates from that
authority — a different certificate, even one a phone was tricked into trusting system-wide,
no longer works for the Shawaf server.

1. `powershell -ExecutionPolicy Bypass -File deploy\windows\enable-server-tls.ps1`
   It creates `certs\ca.crt`/`ca.key` and `certs\server.crt`/`server.key` (re-running is safe:
   the authority is kept), points edged at the pair, restarts edged, checks the new listener,
   and prints the authority's SHA-256 fingerprint. Plain http keeps working throughout.
2. On each phone, send `certs\ca.crt` (never `ca.key`) and install it in the app:
   Server address > "Install PC certificate (.crt)". The app shows the fingerprint and asks
   you to confirm it matches the one the script printed **before** it trusts anything.
3. In the same box set the server address to the full address the script printed, for example
   `https://10.10.10.199:8444`. From then on the app defaults to https for that PC: a typed
   address with a port also means https while a PC certificate is installed. Plain http stays
   available only as the explicit "Allow plain http" option in the same dialog.
4. The WebSocket channel follows the same address, so it becomes `wss://` automatically.

What this does not change: live video (WebRTC via go2rtc on 8555) has its own transport and
is not covered by this certificate; the worker still talks to edged over the private Docker
network; and the proxy on 8443 keeps serving the web console exactly as before.

## Status
Proven in the sandbox: the same Caddyfile in front of the real edged: HTTPS with a local CA, one
certificate valid for several names, API/healthz proxied, hidden files 404, unknown routes fall back to the console.
Also proven in the sandbox: `edged gen-local-ca` issues a verifiable chain (checked with openssl),
is idempotent, and the edged HTTPS listener serves a request that verifies against the local CA
while refusing a client that does not trust it (Go tests in backend/cmd/edged).
NOT proven: Docker, the Windows scripts, a real browser and a real phone trusting the certificate.
Not set: a Content-Security-Policy header (it could not be tested against the real console in a browser).
