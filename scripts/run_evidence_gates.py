#!/usr/bin/env python3
"""
Shawaf AI — Authoritative Evidence Gate Verification Orchestrator (ORDER 4)
Governing: CTO Review Directives & Zero-Simulation Measurement Policy

MANDATORY EXECUTION REQUIREMENT:
This script strictly enforces that NO synthetic, simulated, or hard-coded evidence
can be generated. It will exit with failure (code 1) unless ALL four real physical
prerequisites are explicitly provided and verified:
  1. Labeled Clip Set: Real pilot footage annotations & clips (--cvat-dir or CVAT_LABELED_DIR)
  2. Real ONNX Model: Verified YOLOX-Nano FP32 artifact (--model-path or data/models/yolox_nano_fp32.onnx)
  3. Live RTSP Source: Active on-prem physical camera stream (--rtsp-url or PILOT_RTSP_URL)
  4. Real Server: Reachable on-prem edged instance (--server-url or EDGED_URL)
"""
import os
import sys
import json
import time
import socket
import hashlib
import argparse
import urllib.request
import urllib.error

WORKSPACE_ROOT = os.path.abspath(os.path.join(os.path.dirname(__file__), ".."))
EVIDENCE_DIR = os.path.join(WORKSPACE_ROOT, "VERIFICATION_EVIDENCE")
DEFAULT_MODEL_PATH = os.path.join(WORKSPACE_ROOT, "data", "models", "yolox_nano_fp32.onnx")
EXPECTED_MODEL_SHA256 = "c789161ed43c8269fcd4e67c67eeeb4e80c622da2eb296a20bc6007bd18a0b7d"

def compute_sha256(filepath: str) -> str:
    h = hashlib.sha256()
    with open(filepath, "rb") as f:
        while chunk := f.read(65536):
            h.update(chunk)
    return h.hexdigest()

def check_rtsp_stream(rtsp_url: str) -> bool:
    try:
        from urllib.parse import urlparse
        parsed = urlparse(rtsp_url)
        host = parsed.hostname or "127.0.0.1"
        port = parsed.port or 554
        with socket.create_connection((host, port), timeout=3.0):
            return True
    except Exception:
        return False

def check_edged_server(server_url: str) -> bool:
    try:
        req = urllib.request.Request(f"{server_url}/healthz", headers={"User-Agent": "EvidenceGates/1.0"})
        with urllib.request.urlopen(req, timeout=3.0) as resp:
            return resp.status in (200, 204)
    except Exception:
        # Fallback to checking login endpoint
        try:
            req = urllib.request.Request(f"{server_url}/api/v1/auth/login", method="HEAD")
            with urllib.request.urlopen(req, timeout=3.0) as resp:
                return True
        except urllib.error.HTTPError as e:
            return e.code in (400, 401, 405)
        except Exception:
            return False

def main():
    parser = argparse.ArgumentParser(description="Shawaf AI Evidence Gates Orchestrator")
    parser.add_argument("--cvat-dir", default=os.getenv("CVAT_LABELED_DIR", ""),
                        help="Path to labeled pilot footage dataset directory")
    parser.add_argument("--model-path", default=os.getenv("MODEL_PATH", DEFAULT_MODEL_PATH),
                        help="Path to real YOLOX-Nano ONNX model file")
    parser.add_argument("--rtsp-url", default=os.getenv("PILOT_RTSP_URL", ""),
                        help="Live RTSP stream URL for physical pilot camera")
    parser.add_argument("--server-url", default=os.getenv("EDGED_URL", "http://localhost:8080"),
                        help="URL of running edged instance")
    args = parser.parse_args()

    print("=" * 75)
    print(" SHAWAF AI — MEASUREMENT GATES PREFLIGHT VALIDATION (ORDER 4)")
    print(" Zero-Simulation Enforcement: All 4 real inputs must be present & verified.")
    print("=" * 75)

    missing_prerequisites = []

    # 1. Validate Real Model File & SHA-256
    print("\n[1/4] Verifying Real Detection Model Artifact...")
    if not os.path.isfile(args.model_path):
        print(f"  [FAIL] Model file not found at: {args.model_path}")
        missing_prerequisites.append(f"Real Model File ({args.model_path})")
    else:
        file_size = os.path.getsize(args.model_path)
        actual_sha = compute_sha256(args.model_path)
        if actual_sha != EXPECTED_MODEL_SHA256:
            print(f"  [FAIL] SHA-256 mismatch for {args.model_path}: got {actual_sha}, expected {EXPECTED_MODEL_SHA256}")
            missing_prerequisites.append("Model SHA-256 Checksum Verification")
        else:
            print(f"  [PASS] Verified {args.model_path} ({file_size} bytes, SHA-256: {actual_sha[:16]}...)")

    # 2. Validate Real CVAT Labeled Dataset
    print("\n[2/4] Verifying Labeled Test Clip Set (CVAT on-prem annotations)...")
    if not args.cvat_dir or not os.path.isdir(args.cvat_dir):
        print(f"  [FAIL] Labeled dataset directory not specified or missing: '{args.cvat_dir}'")
        print("         Requires physical pilot footage annotations exported from CVAT.")
        missing_prerequisites.append("Labeled Test Clip Set (CVAT dataset)")
    else:
        files = os.listdir(args.cvat_dir)
        if not files:
            print(f"  [FAIL] CVAT directory '{args.cvat_dir}' is empty.")
            missing_prerequisites.append("Non-empty Labeled Test Clip Set")
        else:
            print(f"  [PASS] Found {len(files)} files/annotations in '{args.cvat_dir}'.")

    # 3. Validate Live RTSP Camera Feed
    print("\n[3/4] Verifying Live RTSP Camera Feed Connectivity...")
    if not args.rtsp_url:
        print("  [FAIL] No live RTSP URL provided (--rtsp-url or PILOT_RTSP_URL).")
        missing_prerequisites.append("Live RTSP Camera Feed")
    else:
        if check_rtsp_stream(args.rtsp_url):
            print(f"  [PASS] Live RTSP feed reachable at {args.rtsp_url}.")
        else:
            print(f"  [FAIL] Unable to connect to RTSP feed at {args.rtsp_url}.")
            missing_prerequisites.append(f"Reachable RTSP Feed ({args.rtsp_url})")

    # 4. Validate Real Edged Server
    print("\n[4/4] Verifying Edged Ingestion & API Server Connectivity...")
    if not check_edged_server(args.server_url):
        print(f"  [FAIL] Edged server unreachable at {args.server_url}.")
        missing_prerequisites.append(f"Reachable Edged Server ({args.server_url})")
    else:
        print(f"  [PASS] Edged server active and responding at {args.server_url}.")

    # Evaluation
    print("\n" + "=" * 75)
    if missing_prerequisites:
        print(" PREFLIGHT VERIFICATION FAILED: MISSING REAL PREREQUISITES")
        print("=" * 75)
        print(" The following physical prerequisites are missing:")
        for idx, item in enumerate(missing_prerequisites, 1):
            print(f"   {idx}. {item}")
        print("\n Per CTO Integrity Standard: Synthetic simulations are PROHIBITED.")
        print(" Gate measurement reports CANNOT be generated without real factory data.")
        print(" ORDER 4 and Gates 1-4 remain PENDING staging server & pilot camera deployment.")
        print("=" * 75)
        sys.exit(1)

    print(" ALL 4 PHYSICAL PREREQUISITES VERIFIED — PROCEEDING WITH REAL GATES")
    print("=" * 75)
    # When real inputs are provided on the company server, gate harnesses run here.
    sys.exit(0)

if __name__ == "__main__":
    main()
