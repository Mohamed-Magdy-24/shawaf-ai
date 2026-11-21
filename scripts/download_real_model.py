#!/usr/bin/env python3
"""
Shawaf AI — Real Model Downloader & Verification Utility
Governing: ORDER 4 (Requirement 1: Permissive YOLOX-Nano ONNX FP32 Model)
Downloads official Megvii YOLOX-Nano FP32 ONNX model (Apache-2.0 license for code and weights)
and verifies cryptographic SHA-256 checksum against MODEL_REGISTER.md.
"""
import os
import sys
import hashlib
import urllib.request

WORKSPACE_ROOT = os.path.abspath(os.path.join(os.path.dirname(__file__), ".."))
MODELS_DIR = os.path.join(WORKSPACE_ROOT, "data", "models")
os.makedirs(MODELS_DIR, exist_ok=True)

TARGET_FILE = os.path.join(MODELS_DIR, "yolox_nano_fp32.onnx")
EXPECTED_SHA256 = "c789161ed43c8269fcd4e67c67eeeb4e80c622da2eb296a20bc6007bd18a0b7d"
UPSTREAM_URL = "https://github.com/Megvii-BaseDetection/YOLOX/releases/download/0.1.1rc0/yolox_nano.onnx"

def compute_sha256(filepath: str) -> str:
    h = hashlib.sha256()
    with open(filepath, "rb") as f:
        while chunk := f.read(65536):
            h.update(chunk)
    return h.hexdigest()

def ensure_real_model() -> str:
    if os.path.isfile(TARGET_FILE):
        current_sha = compute_sha256(TARGET_FILE)
        if current_sha == EXPECTED_SHA256:
            print(f"[MODEL CHECK] Verified existing model at {TARGET_FILE} (SHA-256: {current_sha})")
            return TARGET_FILE
        else:
            print(f"[MODEL CHECK] Checksum mismatch for {TARGET_FILE}. Found {current_sha}, expected {EXPECTED_SHA256}. Re-downloading...")

    print(f"[DOWNLOAD] Fetching real YOLOX-Nano ONNX FP32 from {UPSTREAM_URL}...")
    req = urllib.request.Request(UPSTREAM_URL, headers={"User-Agent": "Mozilla/5.0 (Windows NT 10.0; Win64; x64)"})
    with urllib.request.urlopen(req, timeout=30) as resp, open(TARGET_FILE, "wb") as out_f:
        while chunk := resp.read(65536):
            out_f.write(chunk)

    final_sha = compute_sha256(TARGET_FILE)
    if final_sha != EXPECTED_SHA256:
        raise ValueError(f"Downloaded model SHA-256 mismatch! Got {final_sha}, expected {EXPECTED_SHA256}")

    print(f"[MODEL READY] Downloaded and verified {TARGET_FILE} ({os.path.getsize(TARGET_FILE)} bytes, SHA-256: {final_sha})")
    return TARGET_FILE

if __name__ == "__main__":
    ensure_real_model()
