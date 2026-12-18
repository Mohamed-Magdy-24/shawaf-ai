import http.server
import threading

import pytest
from worker.edge_http import EdgeHTTPError, http_get, http_post, is_permanent_rejection


@pytest.mark.parametrize("url", ["file:///etc/passwd", "ftp://x/y", "gopher://x", "//x/y", "/etc/passwd"])
def test_only_http_urls_are_allowed(url):
    with pytest.raises(ValueError):
        http_get(url, "t")
    with pytest.raises(ValueError):
        http_post(url, "t", {})


def _serve(status):
    class Handler(http.server.BaseHTTPRequestHandler):
        def do_GET(self):
            self.send_response(status)
            self.end_headers()

        def do_POST(self):
            self.rfile.read(int(self.headers.get("Content-Length") or 0))
            self.send_response(status)
            self.end_headers()

        def log_message(self, *args):
            pass

    server = http.server.HTTPServer(("127.0.0.1", 0), Handler)
    threading.Thread(target=server.serve_forever, daemon=True).start()
    return server, f"http://127.0.0.1:{server.server_address[1]}"


@pytest.mark.parametrize("status", [400, 401, 403, 404, 500, 503])
def test_http_errors_surface_their_status(status):
    # Callers must be able to tell a permanent refusal (4xx) from a transient
    # failure; urllib raises the same HTTPError type for both.
    server, base = _serve(status)
    try:
        with pytest.raises(EdgeHTTPError) as caught:
            http_post(base + "/x", "t", {})
        assert caught.value.status == status
        with pytest.raises(EdgeHTTPError) as caught:
            http_get(base + "/x", "t")
        assert caught.value.status == status
    finally:
        server.shutdown()


@pytest.mark.parametrize("status,permanent", [
    (400, True), (401, True), (403, True), (404, True), (409, True), (422, True),
    (429, False),  # throttling: the payload may be fine a moment later
    (500, False), (502, False), (503, False),
])
def test_permanent_rejection_classification(status, permanent):
    assert is_permanent_rejection(EdgeHTTPError(status, "http://x")) is permanent
    assert is_permanent_rejection(ConnectionError("down")) is False
    assert is_permanent_rejection(RuntimeError("boom")) is False


def test_redirects_are_refused_and_token_not_forwarded():
    # A 302 must surface as an error and the redirect target must never be
    # contacted: urllib's default opener would re-send the Authorization
    # header to the target, even cross-host.
    hits = []

    class Handler(http.server.BaseHTTPRequestHandler):
        def do_GET(self):
            hits.append((self.path, self.headers.get("Authorization")))
            if self.path == "/redir":
                self.send_response(302)
                self.send_header("Location", "/target")
                self.end_headers()
            else:
                self.send_response(200)
                self.end_headers()
                self.wfile.write(b"{}")

        def log_message(self, *args):
            pass

    server = http.server.HTTPServer(("127.0.0.1", 0), Handler)
    threading.Thread(target=server.serve_forever, daemon=True).start()
    base = f"http://127.0.0.1:{server.server_address[1]}"
    try:
        with pytest.raises(EdgeHTTPError) as caught:
            http_get(base + "/redir", "secret-token")
        assert caught.value.status == 302
        assert [path for path, _ in hits] == ["/redir"]
    finally:
        server.shutdown()
