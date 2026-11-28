"""Private Docker-network control API. Never returns stream credentials."""
import hmac
import json
import os
import socket
import threading
import cv2
import numpy as np
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
from urllib.parse import urlparse, parse_qs
from worker.capacity import configured_capacity
from worker.target_policy import validate_camera_target


def parse_zone(raw):
    """Normalised polygon from the API: list of [x, y] in 0..1, 3..64 points, or empty (no zone)."""
    if raw is None or raw == []:
        return []
    if not isinstance(raw, list) or not 3 <= len(raw) <= 64:
        raise ValueError('zone needs 3 to 64 points')
    pts = []
    for p in raw:
        if not isinstance(p, (list, tuple)) or len(p) != 2:
            raise ValueError('zone point must be [x, y]')
        x, y = float(p[0]), float(p[1])
        if not (0.0 <= x <= 1.0 and 0.0 <= y <= 1.0):
            raise ValueError('zone point outside the frame')
        pts.append((x, y))
    area = 0.0
    for i in range(len(pts)):
        x1, y1 = pts[i]
        x2, y2 = pts[(i + 1) % len(pts)]
        area += x1 * y2 - x2 * y1
    if abs(area) / 2 < 0.0005:
        raise ValueError('zone has no area')
    return pts


def start_control_server(supervisor, bind=None, port=8091):
    if bind is None:
        bind = os.getenv('WORKER_CONTROL_BIND') or socket.gethostbyname(socket.gethostname())
    capacity = configured_capacity()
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
            if parsed.path == '/faces/status':
                eng = getattr(supervisor, 'face_engine', None)
                fl = supervisor.identity
                return self.reply(200, {'models_loaded': bool(eng and eng.available),
                                        'detail': '' if (eng and eng.available) else getattr(eng, 'error', '') or 'face models are not installed',
                                        'face_matching': fl.face_matching, 'cross_camera_linking': fl.cross_camera_linking,
                                        'gallery_employees': len(supervisor.gallery)})
            if parsed.path == '/incidents/pending':
                with lock:
                    return self.reply(200, {'site_id': supervisor.config.site_id, 'incidents': [i.to_dict() for i in supervisor.coordinator.take_finalised()]})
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

        def faces(self):
            """Identity switches, gallery and photo embedding. Private network only.
            Both switches default off; while face matching is off nothing is embedded or matched."""
            engine = getattr(supervisor, 'face_engine', None)
            fl = supervisor.identity
            try:
                size = int(self.headers.get('Content-Length', '0'))
                if size <= 0 or size > 8 * 1024 * 1024:
                    return self.reply(400, {'error': 'invalid payload size'})
                raw = self.rfile.read(size)
                if self.path == '/faces/settings':
                    data = json.loads(raw)
                    if data.get('site_id') != supervisor.config.site_id and supervisor.config.site_id:
                        return self.reply(403, {'error': 'worker belongs to a different site'})
                    want_faces = data.get('face_matching') is True
                    if want_faces and (engine is None or not engine.available):
                        want_faces = False
                        note = 'face models are not loaded'
                    else:
                        note = ''
                    with lock:
                        before = (fl.face_matching, fl.cross_camera_linking)
                        fl.face_matching = want_faces
                        fl.cross_camera_linking = data.get('cross_camera_linking') is True
                        window = data.get('reid_window_sec')
                        hold = data.get('track_hold_ms')
                        if isinstance(window, (int, float)) and not isinstance(window, bool) and window > 0:
                            supervisor.coordinator.set_match_window(window)
                        for key, attr in (('id_tail_sec', 'stop_after_identify_sec'), ('incident_cap_sec', 'incident_hard_cap_sec')):
                            val = data.get(key)
                            if isinstance(val, (int, float)) and not isinstance(val, bool) and val > 0:
                                setattr(supervisor.coordinator.cfg, attr, float(val))
                        if isinstance(hold, (int, float)) and not isinstance(hold, bool) and hold > 0:
                            supervisor.track_hold_sec = hold / 1000.0
                            for pipe in list(supervisor.pipelines.values()):
                                pipe.set_track_hold(supervisor.track_hold_sec)
                        supervisor.gallery.clear()
                        if before != (fl.face_matching, fl.cross_camera_linking):
                            supervisor.coordinator.reset()  # a switch changed: forget journeys. Re-pushing the same settings keeps them.
                        if want_faces:
                            for eid, embs in (data.get('employees') or {}).items():
                                supervisor.gallery.set(str(eid), [np.asarray(e, np.float32) for e in embs])
                    return self.reply(200, {'face_matching': fl.face_matching, 'cross_camera_linking': fl.cross_camera_linking,
                                            'gallery_employees': len(supervisor.gallery), 'note': note})
                if not fl.face_matching:
                    return self.reply(409, {'error': 'face matching is switched off'})
                if engine is None or not engine.available:
                    return self.reply(503, {'error': 'face models are not loaded', 'detail': getattr(engine, 'error', '')})
                img = cv2.imdecode(np.frombuffer(raw, np.uint8), cv2.IMREAD_COLOR)
                if img is None:
                    return self.reply(400, {'error': 'not a decodable image'})
                faces = engine.analyse(img)
                if len(faces) == 0:
                    return self.reply(200, {'ok': False, 'reason': 'no face found'})
                if len(faces) > 1:
                    return self.reply(200, {'ok': False, 'reason': 'more than one face'})
                f = faces[0]
                if not f.ok:
                    return self.reply(200, {'ok': False, 'reason': f.reason})
                return self.reply(200, {'ok': True, 'embedding': [float(x) for x in f.embedding],
                                        'det_score': f.score, 'sharpness': f.sharpness})
            except (ValueError, TypeError):
                return self.reply(400, {'error': 'invalid payload'})
            except Exception:
                return self.reply(500, {'error': 'face processing failed'})

        def do_POST(self):
            if not self.authorized():
                return self.reply(401, {'error': 'worker authentication required'})
            if self.path == '/incidents/ack':
                try:
                    data = json.loads(self.rfile.read(min(int(self.headers.get('Content-Length', '0')), 65536)))
                    with lock:
                        supervisor.coordinator.ack([str(x) for x in data.get('ids', [])])
                    return self.reply(200, {'status': 'ok'})
                except (ValueError, TypeError, AttributeError):
                    return self.reply(400, {'error': 'invalid payload'})
            if self.path in ('/faces/embed', '/faces/settings'):
                return self.faces()
            if self.path not in ('/cameras/start', '/cameras/stop', '/cameras/zone'):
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
                if self.path == '/cameras/zone':
                    zone_poly = parse_zone(data.get('polygon'))
                    with lock:
                        pipe = supervisor.pipelines.get(cid)
                        if pipe is not None:
                            pipe.set_zone(zone_poly, data.get('zone_id') or None)
                    return self.reply(200, {'status': 'zone_applied' if pipe is not None else 'camera_not_running',
                                            'polygon': [list(p) for p in zone_poly]})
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
                # The zone comes from the database through edged (drawn by the operator).
                # No zone means no intrusion alerts; the worker never invents one.
                polygon = parse_zone(data.get('polygon'))
                zone = data.get('zone_id') or ''
                with lock:
                    old = supervisor.pipelines.get(cid)
                    if old and old.rtsp_url == stream and old._running:
                        old.set_zone(polygon, zone)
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
