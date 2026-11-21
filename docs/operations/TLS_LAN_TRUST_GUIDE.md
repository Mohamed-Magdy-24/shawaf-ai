# Industrial Safety LAN TLS Trust Deployment Guide
# Shawaf AI Platform — Operations Manual

## 1. Context & Operational Constraints
In factory environments (e.g. BNF Beni Suef, RNF 10th of Ramadan), control tablets and edge servers communicate over an isolated local area network (LAN) without public DNS or direct internet connectivity.
To satisfy enterprise security and zero-trust standards, all communications between the Flutter mobile/tablet client and the Edge Daemon (`edged`) MUST be encrypted using TLS 1.3 / 1.2 with mutual trust.

This document details the complete end-to-end procedure for establishing an internal Private Key Infrastructure (PKI), provisioning server certificates for reverse proxies (Caddy/Nginx), and trusting the Root Certificate Authority (CA) on operational Android tablets.

---

## 2. Option A: Rapid Factory Setup via `mkcert` (Pilot / Staging)

`mkcert` creates a locally trusted CA for zero-config internal domains and IP addresses.

### 2.1 Step 1: Install and Initialize Local CA
On the edge server or deployment workstation:
```bash
# Install mkcert (Linux / macOS / Windows Chocolatey)
choco install mkcert   # Windows
# or: apt install libnss3-tools && wget https://github.com/FiloSottile/mkcert/releases/...

# Initialize the internal CA
mkcert -install
```
The root CA file `rootCA.pem` is generated in the system's CA directory (e.g. `%LOCALAPPDATA%\mkcert` or `~/.local/share/mkcert`).

### 2.2 Step 2: Generate Server Certificates for Factory IPs
Generate certificates covering both the factory LAN IP and local hostname:
```bash
mkcert -cert-file deploy/certs/server.crt \
       -key-file deploy/certs/server.key \
       "192.168.10.50" "192.168.20.50" "edged.lan" "localhost" "127.0.0.1"
```

---

## 3. Option B: Enterprise Industrial Setup via Smallstep CA (`step-ca`) (Production)

For production enterprise deployment with automated rotation:
```bash
# Initialize air-gapped step-ca
step ca init --name "Shawaf Industrial CA" \
             --dns "ca.industrial.lan,192.168.10.1" \
             --address ":9000" \
             --provisioner "admin@shawaf.ai"

# Issue edge daemon certificate
step ca certificate edged.industrial.lan \
     deploy/certs/server.crt \
     deploy/certs/server.key \
     --san 192.168.10.50 --san 192.168.20.50
```

---

## 4. Deploying to Reverse Proxies

### 4.1 Caddy Deployment (`deploy/docker-compose.prod.yml`)
Mount certificates into Caddy:
```yaml
services:
  caddy:
    image: caddy:2-alpine
    ports:
      - "443:443"
      - "80:80"
    volumes:
      - ./caddy/Caddyfile:/etc/caddy/Caddyfile:ro
      - ./certs:/certs:ro
```
In `deploy/caddy/Caddyfile`:
```caddy
:443 {
    tls /certs/server.crt /certs/server.key
    reverse_proxy edged:8080
}
```

### 4.2 Nginx Deployment (`deploy/nginx/nginx.conf`)
```yaml
services:
  nginx:
    image: nginx:alpine
    ports:
      - "443:443"
      - "80:80"
    volumes:
      - ./nginx/nginx.conf:/etc/nginx/nginx.conf:ro
      - ./certs:/etc/ssl/certs:ro
```

---

## 5. Android Tablet Certificate Trust Setup

Android requires explicit trust configuration for private/custom Root CAs.

### 5.1 Installing Root CA onto Android Tablets
1. Copy `rootCA.pem` (or `root_ca.crt`) to tablet storage via USB or secure MDM (e.g. SOTI MobiControl, Microsoft Intune).
2. On Android device, navigate to:
   **Settings** > **Security** > **Encryption & credentials** > **Install a certificate** > **CA certificate**.
3. Select `rootCA.pem` and confirm installation (device PIN required).
4. Label as `Shawaf Industrial Root CA`.

### 5.2 Flutter Android App Network Security Configuration
Ensure `mobile-app/android/app/src/main/res/xml/network_security_config.xml` includes user certificates for the factory intranet:
```xml
<?xml version="1.0" encoding="utf-8"?>
<network-security-config>
    <base-config cleartextTrafficPermitted="false">
        <trust-anchors>
            <certificates src="system" />
            <certificates src="user" />
        </trust-anchors>
    </base-config>
    <domain-config>
        <domain includeSubdomains="true">192.168.10.50</domain>
        <domain includeSubdomains="true">edged.lan</domain>
        <trust-anchors>
            <certificates src="user" />
            <certificates src="system" />
        </trust-anchors>
    </domain-config>
</network-security-config>
```
Reference in `mobile-app/android/app/src/main/AndroidManifest.xml`:
```xml
<application
    android:networkSecurityConfig="@xml/network_security_config"
    ... >
```

---

## 6. Verification Checklist

1. **Verify TLS Handshake**:
   ```bash
   curl -vk https://192.168.10.50/healthz --cacert rootCA.pem
   # Must return HTTP 200 with TLS 1.3 negotiated
   ```
2. **Verify WebSocket Secure (WSS)**:
   Verify connection to `wss://192.168.10.50/api/v1/ws?ticket=...` establishes without TLS trust errors.
3. **Verify WebRTC SDP Proxy**:
   Verify `POST https://192.168.10.50/api/v1/sites/.../cameras/.../webrtc` returns 200 with answer SDP.
4. **Certificate Expiry Monitoring**:
   Set alert at 30 days prior to certificate expiration. Rotate using automated script or MDM push.
