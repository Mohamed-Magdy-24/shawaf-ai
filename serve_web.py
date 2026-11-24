"""Serve the built local console on loopback only, from this checkout."""
import http.server
import functools
from pathlib import Path

DIRECTORY = Path(__file__).resolve().parent / 'mobile-app' / 'build' / 'web'

class Handler(http.server.SimpleHTTPRequestHandler):
    def __init__(self, *args, **kwargs):
        super().__init__(*args, directory=str(DIRECTORY), **kwargs)
    def end_headers(self):
        self.send_header('Cache-Control', 'no-store')
        self.send_header('X-Content-Type-Options', 'nosniff')
        super().end_headers()

if __name__ == '__main__':
    if not (DIRECTORY / 'index.html').is_file():
        raise SystemExit('Build the console first: cd mobile-app, then flutter build web --release')
    with http.server.ThreadingHTTPServer(('127.0.0.1', 3000), Handler) as server:
        print('Open http://127.0.0.1:3000. Keep this window open.')
        server.serve_forever()
