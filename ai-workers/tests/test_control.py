import json
import secrets
import urllib.request
import urllib.error
from worker.config import WorkerConfig
from worker.control import start_control_server
from worker.inference import ONNXDetector
from worker.pipeline import AIWorkerSupervisor
from pathlib import Path


def test_control_auth_site_model_and_runtime(monkeypatch):
    token = secrets.token_hex(32)
    monkeypatch.setenv("WORKER_CONTROL_TOKEN",token)
    model = Path(__file__).resolve().parents[2] / 'data/models/yolox_nano_fp32.onnx'
    cfg = WorkerConfig(site_id='site-a', shared_secret_token=secrets.token_hex(32), model_path=str(model))
    sup = AIWorkerSupervisor(cfg, ONNXDetector(str(model)))
    server = start_control_server(sup, '127.0.0.1', 0)
    base = 'http://127.0.0.1:' + str(server.server_port)
    def call(path, data=None, auth=token):
        req = urllib.request.Request(base+path, data=None if data is None else json.dumps(data).encode(), headers={'Authorization': 'Bearer '+auth, 'Content-Type': 'application/json'})
        try:
            with urllib.request.urlopen(req) as r:
                return r.status, json.load(r)
        except urllib.error.HTTPError as e:
            return e.code, json.load(e)
    try:
        assert call('/runtime', auth='invalid')[0] == 401
        assert call('/runtime', auth=cfg.shared_secret_token)[0] == 401
        status, runtime = call('/runtime')
        assert status == 200 and runtime['cameras'] == [] and runtime['model_loaded']
        assert call('/cameras/start', {'site_id': 'site-b', 'camera_id': 'probe', 'rtsp_url': 'rtsp://127.0.0.1:58556/token/live'})[0] == 403
        status, data = call('/cameras/start', {'site_id': 'site-a', 'camera_id': 'probe', 'rtsp_url': 'rtsp://127.0.0.1:58556/token/live', 'polygon': [[0.1,0.1],[0.9,0.1],[0.9,0.9]], 'zone_id': 'z-probe'})
        assert status == 202 and data['polygon'] == [[0.1,0.1],[0.9,0.1],[0.9,0.9]] and data['zone_id'] == 'z-probe'
        # Zone can be replaced or cleared while running; invalid zones are refused.
        assert call('/cameras/zone', {'site_id': 'site-a', 'camera_id': 'probe', 'polygon': [[0,0],[1,0],[1,1],[0,1]]})[1]['status'] == 'zone_applied'
        assert sup.pipelines['probe'].restricted_polygon == [(0,0),(1,0),(1,1),(0,1)]
        assert call('/cameras/zone', {'site_id': 'site-a', 'camera_id': 'probe', 'polygon': [[0,0],[2,0],[1,1]]})[0] == 400
        assert call('/cameras/zone', {'site_id': 'site-a', 'camera_id': 'probe', 'polygon': [[0,0],[1,1],[0.5,0.5]]})[0] == 400
        assert call('/cameras/zone', {'site_id': 'site-a', 'camera_id': 'probe', 'polygon': []})[1]['status'] == 'zone_applied'
        assert sup.pipelines['probe'].restricted_polygon == []
        assert call('/cameras/zone', {'site_id': 'site-b', 'camera_id': 'probe', 'polygon': []})[0] == 403
        _, runtime = call('/runtime')
        camera = runtime['cameras'][0]
        assert camera['camera_id'] == 'probe' and camera['running']
        assert call('/cameras/start', {'site_id': 'site-a', 'camera_id': 'second', 'rtsp_url': 'rtsp://127.0.0.1:58556/token/live'})[0] == 409
        assert call('/cameras/start', {'site_id': 'site-a', 'camera_id': 'blocked', 'rtsp_url': 'rtsp://169.254.169.254/live'})[0] == 400
        assert not camera['online']  # Accepted startup must never fabricate frame success.
        assert 'rtsp_url' not in json.dumps(runtime)
        assert call('/cameras/start', {'site_id': 'site-a', 'camera_id': 'probe', 'rtsp_url': 'rtsp://127.0.0.1:58556/token/live'})[1]['status'] == 'already_running'
        assert call('/cameras/stop', {'site_id':'site-a','camera_id':'probe'})[1]['status']=='stopped'
        assert call('/runtime')[1]['cameras']==[]
        assert call('/cameras/stop', {'site_id':'site-a','camera_id':'probe'})[1]['status']=='stopped'
    finally:
        server.shutdown()
        server.server_close()
        sup.stop()


def test_unconfigured_worker_binds_to_first_site_then_refuses_others(monkeypatch):
    token = secrets.token_hex(32)
    monkeypatch.setenv("WORKER_CONTROL_TOKEN", token)
    monkeypatch.delenv("SITE_ID", raising=False)
    model = Path(__file__).resolve().parents[2] / 'data/models/yolox_nano_fp32.onnx'
    cfg = WorkerConfig(shared_secret_token=secrets.token_hex(32), model_path=str(model))
    assert cfg.site_id == ''  # nothing is baked in
    sup = AIWorkerSupervisor(cfg, ONNXDetector(str(model)))
    server = start_control_server(sup, '127.0.0.1', 0)
    base = 'http://127.0.0.1:' + str(server.server_port)

    def call(path, data):
        req = urllib.request.Request(base + path, data=json.dumps(data).encode(),
                                     headers={'Authorization': 'Bearer ' + token, 'Content-Type': 'application/json'})
        try:
            with urllib.request.urlopen(req) as r:
                return r.status
        except urllib.error.HTTPError as e:
            return e.code
    try:
        url = 'rtsp://127.0.0.1:58556/token/live'
        assert call('/cameras/start', {'camera_id': 'c1', 'rtsp_url': url}) == 400  # site is mandatory
        assert call('/cameras/stop', {'site_id': 'site-x', 'camera_id': 'c1'}) == 403  # stop never binds
        assert cfg.site_id == ''
        assert call('/cameras/start', {'site_id': 'site-x', 'camera_id': 'c1', 'rtsp_url': url}) == 202
        assert cfg.site_id == 'site-x'
        assert call('/cameras/start', {'site_id': 'site-y', 'camera_id': 'c2', 'rtsp_url': url}) == 403
    finally:
        server.shutdown()
        server.server_close()
        sup.stop()
