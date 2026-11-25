"""Serve the built local console on loopback only, from this checkout."""
import http.server
import functools
from pathlib import Path

DIRECTORY = Path(__file__).resolve().parent / 'mobile-app' / 'build' / 'web'

class Handler(http.server.SimpleHTTPRequestHandler):
    def __init__(self, *args, **kwargs):
        super().__init__(*args, directory=str(DIRECTORY), **kwargs)
    def end_headers(self):
        # Engine files and assets rarely change: let the browser keep them. The app bundle and
        # index are always revalidated (Last-Modified gives a cheap 304), so a new build shows up at once.
        path = self.path.split('?')[0]
        if path.startswith(('/canvaskit/', '/assets/', '/icons/')):
            self.send_header('Cache-Control', 'public, max-age=604800')
        else:
            self.send_header('Cache-Control', 'no-cache')
        self.send_header('X-Content-Type-Options', 'nosniff')
        super().end_headers()

if __name__ == '__main__':
    if not (DIRECTORY / 'index.html').is_file():
        raise SystemExit('Build the console first: cd mobile-app, then flutter build web --release')
    with http.server.ThreadingHTTPServer(('127.0.0.1', 3000), Handler) as server:
        print('Open http://127.0.0.1:3000. Keep this window open.')
        server.serve_forever()
