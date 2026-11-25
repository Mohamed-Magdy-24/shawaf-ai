import json, secrets, urllib.request, urllib.error
from types import SimpleNamespace
from worker.control import start_control_server
from worker.identity import Gallery, IdentityFlags


class Engine:
    available = True
    error = ""
    def __init__(self, faces): self.faces = faces
    def analyse(self, img): return self.faces


def serve(monkeypatch, engine):
    token = secrets.token_hex(16)
    monkeypatch.setenv("WORKER_CONTROL_TOKEN", token)
    sup = SimpleNamespace(face_engine=engine, gallery=Gallery(), identity=IdentityFlags(), coordinator=SimpleNamespace(reset=lambda: None), pipelines={}, config=SimpleNamespace(site_id="s"), detector=None)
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


def settings(call, **kw):
    body = {"site_id": "s", "face_matching": False, "cross_camera_linking": False}
    body.update(kw)
    return call("/faces/settings", json.dumps(body).encode())


def test_default_off_refuses_embedding_and_holds_no_gallery(monkeypatch):
    sup, srv, call = serve(monkeypatch, Engine([]))
    try:
        assert sup.identity.face_matching is False and sup.identity.cross_camera_linking is False
        assert call("/faces/embed", png())[0] == 409
        assert len(sup.gallery) == 0
    finally:
        srv.shutdown()


def test_embed_requires_auth_and_reports_reasons(monkeypatch):
    sup, srv, call = serve(monkeypatch, Engine([]))
    try:
        settings(call, face_matching=True)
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


def test_settings_load_replace_and_clear_gallery(monkeypatch):
    sup, srv, call = serve(monkeypatch, Engine([]))
    try:
        r = settings(call, face_matching=True, cross_camera_linking=True, employees={"E1": [[1, 0]], "E2": [[0, 1]]})[1]
        assert r["gallery_employees"] == 2 and sup.identity.cross_camera_linking
        assert settings(call, face_matching=True, employees={"E1": [[1, 0]]})[1]["gallery_employees"] == 1
        r = settings(call, face_matching=False, employees={"E1": [[1, 0]]})[1]
        assert r["gallery_employees"] == 0 and not sup.identity.face_matching   # off drops every embedding
        assert settings(call, face_matching=True, site_id="other")[0] == 403
    finally:
        srv.shutdown()


def test_cannot_enable_without_models(monkeypatch):
    sup, srv, call = serve(monkeypatch, SimpleNamespace(available=False, error="no models"))
    try:
        r = settings(call, face_matching=True, employees={"E1": [[1, 0]]})[1]
        assert r["face_matching"] is False and r["gallery_employees"] == 0 and "models" in r["note"]
    finally:
        srv.shutdown()
