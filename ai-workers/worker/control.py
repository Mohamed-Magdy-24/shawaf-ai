"""Private Docker-network control API. Never returns stream credentials."""
import hmac
import json
import os
import socket
import threading
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
from urllib.parse import urlparse, parse_qs
from worker.target_policy import validate_camera_target


def start_control_server(supervisor, bind=None, port=8091):
    if bind is None:
        bind = os.getenv('WORKER_CONTROL_BIND') or socket.gethostbyname(socket.gethostname())
    capacity = int(os.getenv('WORKER_MAX_PIPELINES', '1'))
    if capacity < 1:
        raise ValueError('WORKER_MAX_PIPELINES must be positive')
    lock = threading.RLock()

    class Handler(BaseHTTPRequestHandler):
        def log_message(self, *args):
            pass  # Request payloads and credentials must never be logged.

        def reply(self, code, data):
            body = json.dumps(data).encode()
            self.send_response(code)
            self.send_header('Content-Type', 'application/json')
            self.send_header('Content-Length', str(len(body)))
            self.end_headers()
            self.wfile.write(body)

        def authorized(self):
            expected = os.getenv('WORKER_CONTROL_TOKEN', '')
            supplied = self.headers.get('Authorization', '')
            return bool(expected) and hmac.compare_digest(supplied, 'Bearer ' + expected)

        def do_GET(self):
            if not self.authorized():
                return self.reply(401, {'error': 'worker authentication required'})
            parsed = urlparse(self.path)
            if parsed.path == '/detections':
                cid = (parse_qs(parsed.query).get('camera_id') or [''])[0]
                with lock:
                    pipe = supervisor.pipelines.get(cid)
                    if pipe is None or not pipe._running:
                        return self.reply(200, {'site_id': supervisor.config.site_id, 'running': False, 'overlay': None})
                    return self.reply(200, {'site_id': supervisor.config.site_id, 'running': True,
                                            'overlay': pipe.get_overlay()})
            if self.path != '/runtime':
                return self.reply(404, {'error': 'not found'})
            with lock:
                pipelines = list(supervisor.pipelines.values())
                cameras = []
                for pipe in pipelines:
                    health = pipe.get_health()
                    cameras.append({'camera_id': pipe.camera_id, 'zone_id': pipe.zone_id,
                                    'polygon': pipe.restricted_polygon, 'running': pipe._running,
                                    'fps_decoded': health.fps_decoded,
                                    'online': health.online})
            return self.reply(200, {'site_id': supervisor.config.site_id,
                                    'model_loaded': supervisor.detector.is_loaded(),
                                    'cameras': cameras})

        def do_POST(self):
            if not self.authorized():
                return self.reply(401, {'error': 'worker authentication required'})
            if self.path not in ('/cameras/start', '/cameras/stop'):
                return self.reply(404, {'error': 'not found'})
            try:
                size = int(self.headers.get('Content-Length', '0'))
                if size <= 0 or size > 32768:
                    return self.reply(400, {'error': 'invalid payload size'})
                data = json.loads(self.rfile.read(size))
                requested_site = data.get('site_id')
                if not isinstance(requested_site, str) or not requested_site:
                    return self.reply(400, {'error': 'site_id is required'})
                with lock:
                    # No site is baked into the image or compose file. An unconfigured worker
                    # binds to the site of the first authenticated start request and then
                    # refuses every other site until it is restarted.
                    if not supervisor.config.site_id and self.path == '/cameras/start':
                        supervisor.config.site_id = requested_site
                if requested_site != supervisor.config.site_id:
                    return self.reply(403, {'error': 'worker belongs to a different site'})
                cid = data['camera_id']
                if self.path == '/cameras/stop':
                    with lock:
                        old = supervisor.pipelines.pop(cid, None)
                        if old:
                            old.stop()
                    return self.reply(200, {'status': 'stopped'})
                if not supervisor.detector.is_loaded():
                    return self.reply(503, {'error': 'inference model is not loaded'})
                stream = data['rtsp_url']
                parsed = validate_camera_target(stream)
                if not cid or parsed.scheme not in ('rtsp', 'rtsps') or not parsed.hostname:
                    raise ValueError('invalid camera')
                # UI does not invent a polygon. Use the exact default selected at worker startup.
                polygon = supervisor.control_default_polygon
                zone = supervisor.control_default_zone
                if len(polygon) < 3:
                    return self.reply(503, {'error': 'worker has no valid startup polygon'})
                with lock:
                    old = supervisor.pipelines.get(cid)
                    if old and old.rtsp_url == stream and old._running:
                        return self.reply(200, {'status': 'already_running', 'zone_id': old.zone_id,
                                                'polygon': old.restricted_polygon})
                    if old:
                        old.stop()
                    if old is None and len(supervisor.pipelines) >= capacity:
                        return self.reply(409, {'error': 'Configured pipeline limit reached; stop another camera or benchmark before increasing WORKER_MAX_PIPELINES'})
                    pipe = supervisor.add_camera_pipeline(cid, stream, zone, polygon)
                    pipe.start()
                return self.reply(202, {'status': 'pipeline_started', 'zone_id': zone,
                                        'polygon': polygon,
                                        'note': 'Decoder started; first frame and event delivery are not yet verified'})
            except (KeyError, ValueError, TypeError):
                return self.reply(400, {'error': 'invalid camera payload'})
            except Exception:
                return self.reply(500, {'error': 'worker could not start camera pipeline'})

    server = ThreadingHTTPServer((bind, port), Handler)
    thread = threading.Thread(target=server.serve_forever, daemon=True, name='worker-control')
    thread.start()
    return server
