import json, secrets, urllib.request, urllib.error
from types import SimpleNamespace
from worker.control import start_control_server
from worker.identity import Gallery


class Engine:
    available = True
    error = ""
    def __init__(self, faces): self.faces = faces
    def analyse(self, img): return self.faces


def serve(monkeypatch, engine):
    token = secrets.token_hex(16)
    monkeypatch.setenv("WORKER_CONTROL_TOKEN", token)
    sup = SimpleNamespace(face_engine=engine, gallery=Gallery(), pipelines={}, config=SimpleNamespace(site_id="s"), detector=None)
    srv = start_control_server(sup, "127.0.0.1", 0)
    def call(path, body, auth=token):
        r = urllib.request.Request("http://127.0.0.1:%d%s" % (srv.server_port, path), data=body,
                                   headers={"Authorization": "Bearer " + auth})
        try:
            with urllib.request.urlopen(r) as x: return x.status, json.load(x)
        except urllib.error.HTTPError as e: return e.code, json.load(e)
    return sup, srv, call


def png():
    import cv2, numpy as np
    return cv2.imencode(".png", np.zeros((40, 40, 3), np.uint8))[1].tobytes()


def test_embed_requires_auth_and_reports_reasons(monkeypatch):
    sup, srv, call = serve(monkeypatch, Engine([]))
    try:
        assert call("/faces/embed", png(), auth="bad")[0] == 401
        assert call("/faces/embed", b"junk")[0] == 400
        assert call("/faces/embed", png())[1] == {"ok": False, "reason": "no face found"}
        sup.face_engine = Engine([SimpleNamespace(ok=True), SimpleNamespace(ok=True)])
        assert call("/faces/embed", png())[1]["reason"] == "more than one face"
        sup.face_engine = Engine([SimpleNamespace(ok=False, reason="too blurry")])
        assert call("/faces/embed", png())[1]["reason"] == "too blurry"
        sup.face_engine = Engine([SimpleNamespace(ok=True, embedding=[0.1, 0.2], score=0.9, sharpness=50.0)])
        assert call("/faces/embed", png())[1]["ok"] is True
    finally:
        srv.shutdown()


def test_gallery_set_and_remove_and_unavailable(monkeypatch):
    sup, srv, call = serve(monkeypatch, Engine([]))
    try:
        assert call("/faces/gallery", json.dumps({"employees": {"E1": [[1, 0]], "E2": [[0, 1]]}}).encode())[1] == {"employees": 2}
        assert call("/faces/gallery", json.dumps({"remove": ["E1"]}).encode())[1] == {"employees": 1}
        sup.face_engine = SimpleNamespace(available=False, error="no models")
        assert call("/faces/gallery", b"{}")[0] == 503
    finally:
        srv.shutdown()
