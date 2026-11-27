"""The one place the worker talks plain HTTP to edged. Only http and https URLs are allowed, so a bad
configuration value can never turn into a file: or ftp: read, and the bearer token never goes anywhere else."""
import json
import urllib.parse
import urllib.request
from typing import Optional


def _checked(url: str) -> str:
    if urllib.parse.urlparse(url).scheme not in ("http", "https"):
        raise ValueError("edged URL must start with http:// or https://")
    return url


def http_get(url: str, token: str, timeout: float = 5) -> dict:
    req = urllib.request.Request(_checked(url), headers={"Authorization": f"Bearer {token}"})
    with urllib.request.urlopen(req, timeout=timeout) as r:  # nosec B310 - scheme checked above
        return json.loads(r.read().decode())


def http_post(url: str, token: str, payload: dict, timeout: float = 5) -> None:
    req = urllib.request.Request(_checked(url), data=json.dumps(payload).encode(), method="POST",
                                 headers={"Authorization": f"Bearer {token}", "Content-Type": "application/json"})
    with urllib.request.urlopen(req, timeout=timeout) as r:  # nosec B310 - scheme checked above
        if r.status >= 300:
            raise RuntimeError(f"edged rejected the request: {r.status}")
