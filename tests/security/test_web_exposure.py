"""Fails if the local web server or deploy files expose secrets, source, listings or extra ports."""
import http.client
import re
import tempfile
import threading
from pathlib import Path
import http.server

import serve_web

ROOT = Path(__file__).resolve().parents[2]


def _serve(tmp):
    (tmp / 'index.html').write_text('<html>ok</html>')
    (tmp / 'main.dart.js').write_text('var a=1;')
    (tmp / 'assets').mkdir()
    (tmp / 'assets' / 'x.txt').write_text('x')
    (tmp / '.env').write_text('SECRET=1')
    (tmp / '.git').mkdir()
    (tmp / '.git' / 'config').write_text('[core]')
    (tmp / 'main.dart.js.map').write_text('{}')
    (tmp / 'app.js.map').write_text('{}')
    srv = http.server.ThreadingHTTPServer(('127.0.0.1', 0), serve_web.make_handler(tmp))
    threading.Thread(target=srv.serve_forever, daemon=True).start()
    return srv


def _get(srv, path, method='GET'):
    c = http.client.HTTPConnection('127.0.0.1', srv.server_address[1], timeout=5)
    c.request(method, path)
    r = c.getresponse()
    body = r.read()
    return r.status, dict(r.getheaders()), body


def test_hidden_files_maps_and_listings_are_refused():
    with tempfile.TemporaryDirectory() as d:
        srv = _serve(Path(d))
        try:
            assert _get(srv, '/')[0] == 200
            assert _get(srv, '/main.dart.js')[0] == 200
            for p in ['/.env', '/.git/config', '/.git/', '/main.dart.js.map', '/app.js.map',
                      '/assets/', '/%2eenv', '/%2e%2e/%2e%2e/etc/passwd',
                      '/..%2f..%2fetc/passwd', '/.env%00.js', '/serve_web.py', '/x/..%5c.env']:
                status, _, body = _get(srv, p)
                assert status in (400, 404), (p, status)
                assert b'SECRET=1' not in body and b'Directory listing' not in body
        finally:
            srv.shutdown()


def test_security_headers_and_no_version_banner():
    with tempfile.TemporaryDirectory() as d:
        srv = _serve(Path(d))
        try:
            status, h, _ = _get(srv, '/')
            h = {k.lower(): v for k, v in h.items()}
            assert h['x-frame-options'] == 'DENY'
            assert h['x-content-type-options'] == 'nosniff'
            assert 'referrer-policy' in h
            assert "frame-ancestors 'none'" in h['content-security-policy']
            assert "object-src 'none'" in h['content-security-policy']
            assert 'python' not in h.get('server', '').lower()
            assert _get(srv, '/', 'POST')[0] == 405
            assert _get(srv, '/', 'TRACE')[0] in (405, 501)
        finally:
            srv.shutdown()


def _published_ports(path):
    ports = []
    for m in re.finditer(r'^\s*-\s*["\']?([^"\'\s]*\d+:\d+(?:/\w+)?)["\']?\s*$', path.read_text(), re.M):
        ports.append(m.group(1))
    return ports


def test_compose_publishes_only_loopback_and_never_internal_services():
    for name in ['docker-compose.local.yml', 'docker-compose.prod.yml']:
        for spec in _published_ports(ROOT / 'deploy' / name):
            # ${NAME:-127.0.0.1} is loopback unless the user opts in to LAN access (enable-lan-access.ps1)
            spec = re.sub(r'\$\{[A-Z0-9_]+:-(127\.0\.0\.1)\}', r'\1', spec)
            parts = spec.split(':')
            if name.endswith('prod.yml') and parts[0] in ('80', '443'):
                continue  # the reverse proxy is the only intended LAN entry point
            assert parts[0] == '127.0.0.1', f'{name} publishes {spec} beyond loopback'
            assert parts[-1].split('/')[0] not in ('1984', '9997'), f'{name} publishes internal port {spec}'


def test_proxy_configs_deny_hidden_files_and_maps():
    assert re.search(r'\*\.map', (ROOT / 'deploy/caddy/Caddyfile').read_text())
    assert re.search(r'\\\.map', (ROOT / 'deploy/nginx/nginx.conf').read_text())


def test_no_env_keys_or_source_maps_tracked():
    import subprocess
    files = subprocess.run(['git', 'ls-files'], cwd=ROOT, capture_output=True, text=True).stdout.split('\n')
    bad = [f for f in files if f and (Path(f).name in ('.env',) or f.endswith(('.pem', '.key', '.p12', '.map')))]
    assert not bad, bad


def test_built_bundle_contains_no_secrets_if_built():
    build = ROOT / 'mobile-app' / 'build' / 'web'
    if not build.is_dir():
        import pytest
        pytest.skip('web build not present')
    pat = re.compile(rb'eyJ[A-Za-z0-9_-]{15,}\.[A-Za-z0-9_-]{15,}|AKIA[0-9A-Z]{16}|sk_(?:live|test)_[A-Za-z0-9]{10,}|-----BEGIN [A-Z ]*PRIVATE KEY|ghp_[A-Za-z0-9]{20,}')
    hits = [str(p) for p in build.rglob('*') if p.is_file() and p.suffix in ('.js', '.html', '.json') and pat.search(p.read_bytes())]
    assert not hits, hits
    assert not (build / '.env').exists()


def test_text_assets_are_gzipped_and_identical_when_decompressed():
    import gzip
    with tempfile.TemporaryDirectory() as d:
        tmp = Path(d)
        srv = _serve(tmp)
        (tmp / 'big.js').write_text('var x = "abc";' * 5000)
        try:
            c = http.client.HTTPConnection('127.0.0.1', srv.server_address[1], timeout=5)
            c.request('GET', '/big.js', headers={'Accept-Encoding': 'gzip'})
            r = c.getresponse(); body = r.read()
            assert r.getheader('Content-Encoding') == 'gzip'
            assert len(body) < 2000
            assert gzip.decompress(body) == (tmp / 'big.js').read_bytes()
            assert 'javascript' in r.getheader('Content-Type')
            c.request('GET', '/big.js')  # client without gzip gets the plain file
            r = c.getresponse(); plain = r.read()
            assert r.getheader('Content-Encoding') is None and plain == (tmp / 'big.js').read_bytes()
            for p in ['/.env', '/main.dart.js.map']:
                c.request('GET', p, headers={'Accept-Encoding': 'gzip'})
                r = c.getresponse(); r.read()
                assert r.status == 404
        finally:
            srv.shutdown()
