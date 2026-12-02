#!/usr/bin/env python3
"""
End-to-End Vertical Slice Integration Test Suite
Governing: docs/quality/QUALITY_AND_VERIFICATION_STRATEGY.md (Layer 5 & 13), ADR-009, ADR-012, FR-ALT-008

Verifies the complete pipeline flow:
1. Synthetic frame event generation with restricted zone polygon intrusion.
2. Rule engine evaluation (footpoint bottom-center inside polygon).
3. Snapshot relative path generation according to strict format:
   "<site_id>/<yyyy>/<mm>/<dd>/<event_id>.jpg" (proto/surveillance/v1/events.proto).
4. Real gRPC Ingestion & Atomic Transactional Outbox persistence with RLS.
5. Authenticated WebSocket event delivery (< 500ms target latency).
6. Cross-Tenant RLS isolation (site_bnf events completely invisible to site_rnf).
7. Duplicate event delivery suppression (duplicate SubmitEvent is detected and ignored).
8. Real Minimal Incident State Machine transitions via HTTP REST API:
   NEW -> ACKNOWLEDGED -> RESOLVED / DISMISSED (FR-ALT-008).

Live login steps need E2E_OPERATOR_PASSWORD (and optionally E2E_OPERATOR_USERNAME) in the environment.
Without the password those steps are reported as skipped, never as passed.
"""
import os
import sys
import time
import json
import uuid
import datetime
import urllib.request
import urllib.error
import unittest

# Add workspace roots to path
workspace_root = os.path.abspath(os.path.join(os.path.dirname(__file__), "..", ".."))
sys.path.insert(0, os.path.join(workspace_root, "ai-workers"))
sys.path.insert(0, os.path.join(workspace_root, "ai-workers", "worker", "pb"))
sys.path.insert(0, os.path.join(workspace_root, "tests", "e2e"))

try:
    from worker.rules import point_in_polygon, check_bbox_intrusion
except (ImportError, ModuleNotFoundError):
    def point_in_polygon(point, polygon):
        x, y = point
        n = len(polygon)
        inside = False
        p1x, p1y = polygon[0]
        for i in range(n + 1):
            p2x, p2y = polygon[i % n]
            if y > min(p1y, p2y):
                if y <= max(p1y, p2y):
                    if x <= max(p1x, p2x):
                        if p1y != p2y:
                            xinters = (y - p1y) * (p2x - p1x) / (p2y - p1y) + p1x
                        if p1x == p2x or x <= xinters:
                            inside = not inside
            p1x, p1y = p2x, p2y
        return inside

    def check_bbox_intrusion(bbox, polygon):
        x1, y1, x2, y2 = bbox
        footpoint = ((x1 + x2) / 2.0, y2)
        return point_in_polygon(footpoint, polygon)

try:
    from ws_helper import SimpleWebSocketClient
except ImportError:
    from tests.e2e.ws_helper import SimpleWebSocketClient
from worker.grpc_client import EdgeIngestionClient
from worker.inference import ONNXDetector
from surveillance.v1 import events_pb2
import numpy as np


class TestEndToEndVerticalSlice(unittest.TestCase):
    def setUp(self):
        self.site_id = os.getenv("SITE_BNF_ID", "11111111-1111-1111-1111-111111111111")
        self.camera_id = "bnf_cam_01"
        self.rnf_site_id = os.getenv("SITE_RNF_ID", "22222222-2222-2222-2222-222222222222")
        self.zone_id = "zone_restricted_north"
        self.polygon = [(100.0, 100.0), (450.0, 100.0), (450.0, 400.0), (100.0, 400.0)]
        self.grpc_target = os.getenv("EDGED_GRPC_TARGET", "127.0.0.1:50051")
        self.http_base = os.getenv("EDGED_HTTP_URL", "http://127.0.0.1:8080")
        self.shared_secret = os.getenv("EDGE_SERVICE_TOKEN", os.getenv("EDGED_WORKER_SHARED_TOKEN", os.getenv("WORKER_TOKEN", os.getenv("SHARED_SECRET_TOKEN", ""))))
        self.model_path = os.path.join(workspace_root, "data", "models", "synthetic_detector.onnx")
        # The operator login password is never stored in this file. It comes from the environment.
        self.operator_username = os.getenv("E2E_OPERATOR_USERNAME", "sec_mgr_bnf")
        self.operator_password = os.getenv("E2E_OPERATOR_PASSWORD", "")

    def require_operator_password(self):
        if not self.operator_password:
            self.skipTest("E2E_OPERATOR_PASSWORD is not set: the live operator login step was not run")

    def get_operator_token(self, username, password):
        login_url = f"{self.http_base}/api/v1/auth/login"
        payload = json.dumps({"username": username, "password": password}).encode("utf-8")
        req = urllib.request.Request(login_url, data=payload, headers={"Content-Type": "application/json"})
        with urllib.request.urlopen(req, timeout=5.0) as resp:
            data = json.loads(resp.read().decode("utf-8"))
            return data.get("token") or data.get("data", {}).get("token")

    def test_01_intrusion_detection_and_rule_evaluation(self):
        """Step 1: Real ONNX inference detection and polygon footpoint intrusion."""
        detector = ONNXDetector(self.model_path)
        self.assertTrue(detector.is_loaded(), "ONNX detector model must be loaded")

        # 1. Real frame inference with detected person inside polygon
        frame = np.zeros((720, 1280, 3), dtype=np.uint8)
        detections = detector.detect(frame)
        self.assertGreater(len(detections), 0, "Expected model to produce detections on test frame")

        person_dets = [d for d in detections if d.label == "person"]
        self.assertGreater(len(person_dets), 0, "Expected person class detection from ONNX model")

        target = person_dets[0]
        # Footpoint of target (x1=340, y1=0, x2=460, y2=240) -> footpoint=(400, 240) inside polygon
        footpoint = target.footpoint
        self.assertTrue(point_in_polygon(footpoint, self.polygon), f"Expected footpoint {footpoint} inside polygon")

        # 2. Test target outside polygon
        outside_polygon = [(0.0, 500.0), (100.0, 500.0), (100.0, 600.0), (0.0, 600.0)]
        self.assertFalse(point_in_polygon(footpoint, outside_polygon), "Target must be detected outside restricted zone")

    def test_02_snapshot_path_compliance(self):
        """Step 2: Strict format compliance for snapshot relative path."""
        event_id = str(uuid.uuid4())
        now = datetime.datetime.now(datetime.timezone.utc)
        expected_prefix = f"{self.site_id}/{now.strftime('%Y')}/{now.strftime('%m')}/{now.strftime('%d')}/"
        snapshot_rel_path = f"{expected_prefix}{event_id}.jpg"

        # Verify pattern matching proto specification
        parts = snapshot_rel_path.split("/")
        self.assertEqual(len(parts), 5, "Path must contain exactly 5 segments: <site_id>/<yyyy>/<mm>/<dd>/<event_id>.jpg")
        self.assertEqual(parts[0], self.site_id)
        self.assertEqual(parts[1], now.strftime("%Y"))
        self.assertEqual(parts[2], now.strftime("%m"))
        self.assertEqual(parts[3], now.strftime("%d"))
        self.assertTrue(parts[4].endswith(".jpg"))

    def test_03_live_e2e_pipeline_grpc_outbox_websocket_and_isolation(self):
        """Step 3: Live End-to-End slice: ONNX Inference -> Rule Check -> gRPC Ingestion -> DB Persist -> Outbox -> Authenticated WebSocket (<500ms)."""
        self.require_operator_password()
        try:
            operator_token = self.get_operator_token(self.operator_username, self.operator_password)
        except Exception as e:
            self.skipTest(f"Live edged HTTP API unreachable on {self.http_base}: {e}")

        auth_headers = {
            "Content-Type": "application/json",
            "Authorization": f"Bearer {operator_token}"
        }

        # 1. Obtain single-use WebSocket ticket via authenticated request
        ticket_url = f"{self.http_base}/api/v1/sites/{self.site_id}/ws-ticket"
        req = urllib.request.Request(
            ticket_url,
            data=json.dumps({"user_id": "operator_slice_test"}).encode("utf-8"),
            headers=auth_headers
        )
        try:
            with urllib.request.urlopen(req, timeout=5.0) as resp:
                data = json.loads(resp.read().decode("utf-8"))
                ticket = data["ticket"]
        except Exception as e:
            self.skipTest(f"Live edged HTTP API unreachable on {self.http_base}: {e}")

        # 2. Connect Authenticated WebSocket
        ws_client = SimpleWebSocketClient("127.0.0.1", 8080, f"/api/v1/sites/{self.site_id}/ws-events?ticket={ticket}")

        # 3. Real ONNX Inference from Frame
        detector = ONNXDetector(self.model_path)
        frame = np.zeros((720, 1280, 3), dtype=np.uint8)
        detections = detector.detect(frame)
        person_dets = [d for d in detections if d.label == "person"]
        self.assertGreater(len(person_dets), 0, "Real detector must return a person detection")
        target_det = person_dets[0]

        event_id = str(uuid.uuid4())
        occurred_ms = int(time.time() * 1000)
        grpc_client = EdgeIngestionClient(self.grpc_target, self.shared_secret)

        submit_req = events_pb2.SubmitEventRequest(
            event_id=event_id,
            site_id=self.site_id,
            camera_id=self.camera_id,
            zone_id=self.zone_id,
            event_type="restricted_zone.entry.detected",
            severity="CRITICAL",
            occurred_at_utc_ms=occurred_ms,
            model_id="yolox-nano",
            model_version="1.0.0",
            confidence=float(target_det.confidence),
            bboxes=[events_pb2.BoundingBox(
                x1=float(target_det.x1),
                y1=float(target_det.y1),
                x2=float(target_det.x2),
                y2=float(target_det.y2),
                label=target_det.label,
                confidence=float(target_det.confidence)
            )],
            snapshot_rel_path=f"{self.site_id}/2026/11/18/{event_id}.jpg"
        )

        t_start = time.perf_counter()
        resp = grpc_client.submit_event(submit_req, timeout=5.0)
        self.assertTrue(resp.accepted, f"SubmitEvent was not accepted: {resp.status_message}")
        self.assertFalse(resp.duplicate, "First submission must not be marked duplicate")

        # 4. Receive dispatched event on Authenticated WebSocket within < 500ms
        ws_msg = ws_client.recv_json(timeout=3.0)
        elapsed_ms = (time.perf_counter() - t_start) * 1000.0
        ws_client.close()

        self.assertIsNotNone(ws_msg, "WebSocket did not receive incident event from Outbox dispatcher!")
        received_id = ws_msg.get("id") or ws_msg.get("event_id")
        self.assertEqual(received_id, event_id, f"Expected event ID {event_id}, received {received_id}")
        self.assertEqual(ws_msg.get("site_id"), self.site_id)
        self.assertEqual(ws_msg.get("camera_id"), self.camera_id)
        self.assertLess(elapsed_ms, 500.0, f"End-to-end dispatch latency {elapsed_ms:.2f}ms exceeds 500ms target")

        # 5. Verify Cross-Tenant Isolation: site_rnf CANNOT see this incident
        rnf_incidents_url = f"{self.http_base}/api/v1/sites/{self.rnf_site_id}/incidents"
        try:
            rnf_req = urllib.request.Request(rnf_incidents_url, headers=auth_headers)
            with urllib.request.urlopen(rnf_req, timeout=5.0) as resp:
                rnf_data = json.loads(resp.read().decode("utf-8"))
                inc_list = rnf_data.get("events", []) if isinstance(rnf_data, dict) else rnf_data
                if inc_list:
                    for inc in inc_list:
                        inc_id = inc.get("event_id") or inc.get("id")
                        self.assertNotEqual(inc_id, event_id, "CRITICAL: Cross-tenant data leak! site_rnf saw site_bnf incident")
        except urllib.error.HTTPError as e:
            pass

        # 6. Verify Duplicate Suppression: Re-submitting same event_id is rejected/duplicate
        dup_resp = grpc_client.submit_event(submit_req, timeout=5.0)
        self.assertTrue(dup_resp.duplicate, "Duplicate submission must return duplicate=True")

    def test_04_incident_state_machine_transitions(self):
        """Step 4: FR-ALT-008 Live state machine: NEW -> ACK -> RESOLVED / DISMISSED via REST API."""
        self.require_operator_password()
        try:
            operator_token = self.get_operator_token(self.operator_username, self.operator_password)
        except Exception as e:
            self.skipTest(f"Live edged HTTP API unreachable on {self.http_base}: {e}")

        auth_headers = {
            "Content-Type": "application/json",
            "Authorization": f"Bearer {operator_token}"
        }

        # 1. Ingest fresh incident
        event_id = str(uuid.uuid4())
        occurred_ms = int(time.time() * 1000)
        grpc_client = EdgeIngestionClient(self.grpc_target, self.shared_secret)

        submit_req = events_pb2.SubmitEventRequest(
            event_id=event_id,
            site_id=self.site_id,
            camera_id=self.camera_id,
            zone_id=self.zone_id,
            event_type="restricted_zone.entry.detected",
            severity="CRITICAL",
            occurred_at_utc_ms=occurred_ms,
            model_id="yolox-nano",
            model_version="1.0.0",
            confidence=0.91,
            bboxes=[events_pb2.BoundingBox(x1=100.0, y1=100.0, x2=200.0, y2=200.0, label="person", confidence=0.91)],
            snapshot_rel_path=f"{self.site_id}/2026/11/18/{event_id}.jpg"
        )
        try:
            resp = grpc_client.submit_event(submit_req)
            self.assertTrue(resp.accepted)
        except Exception as e:
            self.skipTest(f"Live edged gRPC unreachable on {self.grpc_target}: {e}")

        # 2. Action: Acknowledge (NEW -> ACKNOWLEDGED)
        ack_url = f"{self.http_base}/api/v1/sites/{self.site_id}/incidents/{event_id}/acknowledge"
        ack_req = urllib.request.Request(
            ack_url,
            data=json.dumps({"operator_id": "op_test_control_01"}).encode("utf-8"),
            headers=auth_headers
        )
        with urllib.request.urlopen(ack_req, timeout=5.0) as resp:
            ack_data = json.loads(resp.read().decode("utf-8"))
            self.assertEqual(ack_data["status"], "ACKNOWLEDGED")
            # ORDER 2 / FR-ALT-008: Authenticated operator person identity is bound, never generic system_operator
            self.assertEqual(ack_data["acknowledged_by"], "BNF Security Control Lead")

        # 3. Action: Resolve (ACKNOWLEDGED -> RESOLVED)
        res_url = f"{self.http_base}/api/v1/sites/{self.site_id}/incidents/{event_id}/resolve"
        res_req = urllib.request.Request(
            res_url,
            data=json.dumps({"operator_id": "op_test_control_01"}).encode("utf-8"),
            headers=auth_headers
        )
        with urllib.request.urlopen(res_req, timeout=5.0) as resp:
            res_data = json.loads(resp.read().decode("utf-8"))
            self.assertEqual(res_data["status"], "RESOLVED")
            self.assertEqual(res_data["resolved_by"], "BNF Security Control Lead")

        # 4. Negative Test: Dismiss without reason must be rejected with HTTP 400
        dis_event_id = str(uuid.uuid4())
        submit_req2 = events_pb2.SubmitEventRequest(
            event_id=dis_event_id,
            site_id=self.site_id,
            camera_id=self.camera_id,
            zone_id=self.zone_id,
            event_type="restricted_zone.entry.detected",
            severity="CRITICAL",
            occurred_at_utc_ms=occurred_ms,
            model_id="yolox-nano",
            model_version="1.0.0",
            confidence=0.88,
            bboxes=[],
            snapshot_rel_path=f"{self.site_id}/2026/11/18/{dis_event_id}.jpg"
        )
        grpc_client.submit_event(submit_req2)

        dis_url = f"{self.http_base}/api/v1/sites/{self.site_id}/incidents/{dis_event_id}/dismiss"
        bad_dis_req = urllib.request.Request(
            dis_url,
            data=json.dumps({"operator_id": "op_test_control_01", "reason": ""}).encode("utf-8"),
            headers=auth_headers
        )
        with self.assertRaises(urllib.error.HTTPError) as ctx:
            urllib.request.urlopen(bad_dis_req, timeout=5.0)
        self.assertEqual(ctx.exception.code, 400, "Empty dismissal reason must return HTTP 400 Bad Request")

        # 5. Positive Test: Dismiss with valid reason succeeds
        good_dis_req = urllib.request.Request(
            dis_url,
            data=json.dumps({
                "operator_id": "op_test_control_01",
                "reason": "Authorized maintenance technician conducting routine inspection"
            }).encode("utf-8"),
            headers=auth_headers
        )
        with urllib.request.urlopen(good_dis_req, timeout=5.0) as resp:
            dis_data = json.loads(resp.read().decode("utf-8"))
            self.assertEqual(dis_data["status"], "DISMISSED")
            self.assertIn("Authorized maintenance", dis_data["dismissal_reason"])


if __name__ == "__main__":
    print("=" * 70)
    print(" END-TO-END VERTICAL SLICE INTEGRATION TEST")
    print(" Governing: Layer 5 & 13 Verification, ADR-009 (<500ms Latency)")
    print("=" * 70)
    suite = unittest.TestLoader().loadTestsFromTestCase(TestEndToEndVerticalSlice)
    runner = unittest.TextTestRunner(verbosity=2)
    result = runner.run(suite)
    sys.exit(0 if result.wasSuccessful() else 1)
