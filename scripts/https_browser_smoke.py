"""Real-browser smoke test of the HTTPS console: sign in over https and check there are no CSP errors.
Needs: playwright + Chrome, the Caddy proxy (or deploy/caddy/Caddyfile.local run locally) in front of edged,
the web build in mobile-app/build/web, and an operator login.
  SHAWAF_URL=https://localhost:8443/ SHAWAF_USER=... SHAWAF_PASS=... python3 scripts/https_browser_smoke.py
Prints PASS/FAIL. The login form is a Flutter canvas, so fields are focused by clicking their position."""
import os, sys
from playwright.sync_api import sync_playwright
url = os.environ.get("SHAWAF_URL", "https://localhost:8443/")
user, pw = os.environ["SHAWAF_USER"], os.environ["SHAWAF_PASS"]
csp, api = [], []
with sync_playwright() as p:
    b = p.chromium.launch(executable_path=os.environ.get("CHROME", "/usr/bin/google-chrome"),
                          args=["--no-sandbox", "--use-gl=swiftshader", "--enable-unsafe-swiftshader"])
    pg = b.new_context(ignore_https_errors=True, viewport={"width": 1280, "height": 800}).new_page()
    pg.on("console", lambda m: csp.append(m.text[:200]) if ("Content Security" in m.text or m.type == "error") else None)
    pg.on("response", lambda r: api.append((r.status, r.url)) if "/api/" in r.url else None)
    pg.goto(url, wait_until="networkidle", timeout=60000); pg.wait_for_timeout(3000)
    pg.mouse.click(640, 378); pg.wait_for_timeout(1500)
    pg.keyboard.type(user); pg.keyboard.press("Tab"); pg.keyboard.type(pw); pg.keyboard.press("Enter")
    pg.wait_for_timeout(9000)
    landed = pg.url
    b.close()
ok_login = any(s == 200 and u.endswith("/api/v1/auth/login") for s, u in api)
same_origin = all(u.startswith(url.rstrip("/")) for _, u in api) and bool(api)
print(("PASS" if ok_login else "FAIL"), "sign-in over https returned 200")
print(("PASS" if same_origin else "FAIL"), "all API calls went to the same https origin")
print(("PASS" if not csp else "FAIL"), "no CSP/console errors", csp[:3])
print(("PASS" if "/overview" in landed else "FAIL"), "landed on the overview page:", landed)
sys.exit(0 if ok_login and same_origin and not csp and "/overview" in landed else 1)
