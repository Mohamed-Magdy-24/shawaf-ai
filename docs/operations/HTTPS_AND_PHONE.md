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
2. Send `deploy\shawaf-local-root.crt` (made by enable-https.ps1) to the phone and install it as a CA certificate.
3. In the app, set the server to `https://<PC address>:8443`.
To switch LAN access off again: `enable-lan-access.ps1 -Off`. Without it everything stays on this PC only.

## Status
Proven in the sandbox: the same Caddyfile in front of the real edged: HTTPS with a local CA, one
certificate valid for several names, API/healthz proxied, hidden files 404, unknown routes fall back to the console.
NOT proven: Docker, the Windows scripts, a real browser and a real phone trusting the certificate.
Not set: a Content-Security-Policy header (it could not be tested against the real console in a browser).
