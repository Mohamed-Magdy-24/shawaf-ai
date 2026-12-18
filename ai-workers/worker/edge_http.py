"""The one place the worker talks plain HTTP to edged. Only http and https URLs are allowed, so a bad
configuration value can never turn into a file: or ftp: read, and the bearer token never goes anywhere else."""
import json
import urllib.error
import urllib.parse
import urllib.request
from typing import Optional


class EdgeHTTPError(RuntimeError):
    """edged answered with an HTTP error status. ``status`` carries the code so a caller can tell a
    permanent refusal of the payload itself (4xx) from a transient server or network failure."""

    def __init__(self, status: int, url: str):
        super().__init__(f"edged rejected the request: {status}")
        self.status = status
        self.url = url


def is_permanent_rejection(exc: BaseException) -> bool:
    """True when edged refused the payload itself (a 4xx other than 429): the same bytes will be
    refused again, so retrying them can only wedge the queue behind them. A 429 is throttling —
    the payload may well be fine a moment later — and 5xx/network failures are transient."""
    return isinstance(exc, EdgeHTTPError) and 400 <= exc.status < 500 and exc.status != 429


def _checked(url: str) -> str:
    if urllib.parse.urlparse(url).scheme not in ("http", "https"):
        raise ValueError("edged URL must start with http:// or https://")
    return url


class _NoRedirect(urllib.request.HTTPRedirectHandler):
    """Never follow a redirect: urllib would forward the bearer token to the
    target, even cross-host. edged answers directly; a 3xx is an error."""

    def redirect_request(self, req, fp, code, msg, headers, newurl):
        raise EdgeHTTPError(code, req.full_url)


_opener = urllib.request.build_opener(_NoRedirect)


def http_get(url: str, token: str, timeout: float = 5) -> dict:
    req = urllib.request.Request(_checked(url), headers={"Authorization": f"Bearer {token}"})
    try:
        with _opener.open(req, timeout=timeout) as r:  # nosec B310 - scheme checked, redirects refused
            return json.loads(r.read().decode())
    except urllib.error.HTTPError as e:
        raise EdgeHTTPError(e.code, url) from e


def http_post(url: str, token: str, payload: dict, timeout: float = 5) -> None:
    req = urllib.request.Request(_checked(url), data=json.dumps(payload).encode(), method="POST",
                                 headers={"Authorization": f"Bearer {token}", "Content-Type": "application/json"})
    try:
        with _opener.open(req, timeout=timeout) as r:  # nosec B310 - scheme checked, redirects refused
            if r.status >= 300:
                raise EdgeHTTPError(r.status, url)
    except urllib.error.HTTPError as e:
        raise EdgeHTTPError(e.code, url) from e
