"""Fetches which safety rules the site switched on, in the background, so the video loop never waits for the network."""
import json
import threading
from typing import List


class SafetyRulesSource:
    def __init__(self, base_url: str, token: str, site_id, refresh_sec: float = 30.0, get=None):
        base = (base_url or "").strip().rstrip("/")
        if base and "://" not in base:
            base = "http://" + base
        self.base, self.token, self._site = base, token, site_id
        self.refresh = refresh_sec
        self._get = get or self._http_get
        self._next = 0.0
        self._busy = False
        self.enabled: List[str] = []   # off until the server says otherwise

    def _site_id(self) -> str:
        return (self._site() if callable(self._site) else self._site) or ""

    def poll(self, now: float) -> None:
        if now < self._next or self._busy or not self.base or not self.token or not self._site_id():
            return
        self._next = now + self.refresh
        self._busy = True
        threading.Thread(target=self._fetch, daemon=True).start()

    def _fetch(self) -> None:
        try:
            from urllib.parse import quote
            data = self._get(f"{self.base}/api/v1/edge/safety-rules?site_id={quote(self._site_id())}", self.token)
            self.enabled = [str(x) for x in data.get("enabled", [])]
        except Exception:
            pass   # keep what we had
        finally:
            self._busy = False

    def is_on(self, rule: str) -> bool:
        return rule in self.enabled

    @staticmethod
    def _http_get(url: str, token: str) -> dict:
        import urllib.request
        req = urllib.request.Request(url, headers={"Authorization": f"Bearer {token}"})
        with urllib.request.urlopen(req, timeout=5) as r:
            return json.loads(r.read().decode())


class KeepClearSource:
    """Asks the server for the camera's keep-clear area now and then, so an area drawn in the app applies within a minute."""

    def __init__(self, base_url: str, token: str, site_id, camera_id: str, refresh_sec: float = 30.0, get=None):
        base = (base_url or "").strip().rstrip("/")
        if base and "://" not in base:
            base = "http://" + base
        self.base, self.token, self._site, self.camera_id = base, token, site_id, camera_id
        self.refresh = refresh_sec
        self._get = get or SafetyRulesSource._http_get
        self._next = 0.0
        self._busy = False
        self.area = None   # list of (x, y) corners, or None when nothing is drawn

    def _site_id(self) -> str:
        return (self._site() if callable(self._site) else self._site) or ""

    def poll(self, now: float) -> None:
        if now < self._next or self._busy or not self.base or not self.token or not self._site_id():
            return
        self._next = now + self.refresh
        self._busy = True
        threading.Thread(target=self._fetch, daemon=True).start()

    def _fetch(self) -> None:
        try:
            from urllib.parse import quote
            url = f"{self.base}/api/v1/edge/keep-clear?site_id={quote(self._site_id())}&camera_id={quote(self.camera_id)}"
            raw = self._get(url, self.token).get("area")
            self.area = [(float(p[0]), float(p[1])) for p in raw] if raw else None
        except Exception:
            pass   # keep the area we have
        finally:
            self._busy = False
