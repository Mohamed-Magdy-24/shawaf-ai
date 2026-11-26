"""Serve the built local console on loopback only, from this checkout.

Only the built files are served. Directory listings, hidden files (.env, .git, ...),
source maps and non-GET methods are refused, and every response carries browser
security headers. tests/security/test_web_exposure.py fails if any of that regresses.
"""
import gzip
import http.server
import mimetypes
import os
from pathlib import Path

DIRECTORY = Path(__file__).resolve().parent / 'mobile-app' / 'build' / 'web'
# Where the browser may send API and WebSocket calls (host:port of edged). Match API_BASE_URL at build time.
API_HOST = os.environ.get('SHAWAF_API_HOST', '127.0.0.1:8080')


def csp(api_host: str = API_HOST) -> str:
    return '; '.join([
        "default-src 'self'",
        "script-src 'self' 'unsafe-inline' 'wasm-unsafe-eval'",
        "style-src 'self' 'unsafe-inline'",
        "img-src 'self' data: blob:",
        "font-src 'self' data:",
        f"connect-src 'self' http://{api_host} ws://{api_host}",
        "media-src 'self' blob:",
        "worker-src 'self' blob:",
        "object-src 'none'",
        "base-uri 'self'",
        "form-action 'self'",
        "frame-ancestors 'none'",
    ])


def is_blocked(url_path: str) -> bool:
    """True for paths that must never be served: hidden files and folders, source maps, backups."""
    from urllib.parse import unquote
    path = unquote(url_path.split('?')[0].split('#')[0])
    if '\x00' in path or '\\' in path:
        return True
    for part in path.split('/'):
        if part.startswith('.') or part.endswith(('.map', '~', '.bak', '.py', '.env')):
            return True
    return False


COMPRESSIBLE = ('.js', '.wasm', '.json', '.html', '.css', '.svg', '.otf', '.ttf', '.frag', '.txt', '.symbols')
MIN_GZIP_BYTES = 1024


def make_handler(directory: Path, api_host: str = API_HOST):
    gz_cache = {}  # path -> (mtime_ns, size, compressed bytes); built once per file version

    class Handler(http.server.SimpleHTTPRequestHandler):
        server_version = 'ShawafWeb'
        sys_version = ''

        def __init__(self, *args, **kwargs):
            super().__init__(*args, directory=str(directory), **kwargs)

        def send_head(self):
            if is_blocked(self.path):
                self.send_error(404)
                return None
            return super().send_head()

        def _gzip_target(self):
            # Return the file to send gzipped, or None when the client or the file does not qualify.
            if 'gzip' not in self.headers.get('Accept-Encoding', ''):
                return None
            if is_blocked(self.path):
                return None
            fs_path = Path(self.translate_path(self.path))
            if fs_path.is_dir():
                fs_path = fs_path / 'index.html'
            if not fs_path.is_file() or fs_path.suffix not in COMPRESSIBLE:
                return None
            if fs_path.stat().st_size < MIN_GZIP_BYTES:
                return None
            return fs_path

        def _serve_gzip(self, fs_path, head_only):
            st = fs_path.stat()
            hit = gz_cache.get(str(fs_path))
            if not hit or hit[0] != st.st_mtime_ns or hit[1] != st.st_size:
                hit = (st.st_mtime_ns, st.st_size, gzip.compress(fs_path.read_bytes(), compresslevel=6, mtime=0))
                gz_cache[str(fs_path)] = hit
            body = hit[2]
            etag = '"%x-%x-gz"' % (st.st_mtime_ns, st.st_size)
            if self.headers.get('If-None-Match') == etag:
                self.send_response(304)
                self.send_header('ETag', etag)
                self.end_headers()
                return
            self.send_response(200)
            ctype = {'.wasm': 'application/wasm', '.js': 'text/javascript'}.get(fs_path.suffix) or mimetypes.guess_type(str(fs_path))[0] or 'application/octet-stream'
            self.send_header('Content-Type', ctype)
            self.send_header('Content-Encoding', 'gzip')
            self.send_header('Vary', 'Accept-Encoding')
            self.send_header('ETag', etag)
            self.send_header('Content-Length', str(len(body)))
            self.end_headers()
            if not head_only:
                self.wfile.write(body)

        def do_GET(self):
            target = self._gzip_target()
            if target is None:
                return super().do_GET()
            self._serve_gzip(target, head_only=False)

        def do_HEAD(self):
            target = self._gzip_target()
            if target is None:
                return super().do_HEAD()
            self._serve_gzip(target, head_only=True)

        def list_directory(self, path):
            self.send_error(404)
            return None

        def _refuse(self):
            self.send_error(405)

        do_POST = do_PUT = do_DELETE = do_PATCH = do_OPTIONS = _refuse

        def end_headers(self):
            # Engine files and assets rarely change: let the browser keep them. The app bundle and
            # index are always revalidated (Last-Modified gives a cheap 304), so a new build shows up at once.
            path = self.path.split('?')[0]
            if path.startswith(('/canvaskit/', '/assets/', '/icons/')):
                self.send_header('Cache-Control', 'public, max-age=604800')
            else:
                self.send_header('Cache-Control', 'no-cache')
            self.send_header('X-Content-Type-Options', 'nosniff')
            self.send_header('X-Frame-Options', 'DENY')
            self.send_header('Referrer-Policy', 'no-referrer')
            self.send_header('Permissions-Policy', 'camera=(), microphone=(), geolocation=()')
            self.send_header('Content-Security-Policy', csp(api_host))
            super().end_headers()

    return Handler


if __name__ == '__main__':
    if not (DIRECTORY / 'index.html').is_file():
        raise SystemExit('Build the console first: cd mobile-app, then flutter build web --release --no-web-resources-cdn')
    with http.server.ThreadingHTTPServer(('127.0.0.1', 3000), make_handler(DIRECTORY)) as server:
        print('Open http://127.0.0.1:3000. Keep this window open.')
        server.serve_forever()
