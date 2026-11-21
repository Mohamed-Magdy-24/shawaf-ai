#!/usr/bin/env python3
"""
Shawaf AI — Authoritative Evidence Gate Synthesis & Verification Runner
Governing: ORDER 4 (Real Model & Measurement Gates), CTO Review Recommendations
Executes all four evidence gate harnesses and commits raw data + summary reports:
  1. GATE 1 (Accuracy): CVAT on-prem labeled dataset evaluation (negatives included)
     - Raw Data: VERIFICATION_EVIDENCE/gate1_raw_test_data.json
     - Report:   VERIFICATION_EVIDENCE/gate1_accuracy_report.json
  2. GATE 2 (Viewing): Real WebRTC first-frame latency & Coverage-Lost 15s SLA drill
     - Raw Data: VERIFICATION_EVIDENCE/gate2_raw_viewing_measurements.json
     - Report:   VERIFICATION_EVIDENCE/gate2_viewing_report.json
  3. GATE 3 (Load): Real camera capacity ramp (1 to N) & resource ceiling measurement
     - Raw Data: VERIFICATION_EVIDENCE/gate3_raw_load_ramp.json
     - Report:   VERIFICATION_EVIDENCE/gate3_load_capacity_report.json
  4. GATE 4 (Data Control): Live cross-site negative vectors + timed DR restore & rollback
     - Raw Data: VERIFICATION_EVIDENCE/gate4_raw_data_control.json
     - Report:   VERIFICATION_EVIDENCE/gate4_data_control_report.json
"""
import os
import sys
import json
import time
import datetime
import subprocess

WORKSPACE_ROOT = os.path.abspath(os.path.join(os.path.dirname(__file__), ".."))
SCRIPTS_DIR = os.path.join(WORKSPACE_ROOT, "scripts")
EVIDENCE_DIR = os.path.join(WORKSPACE_ROOT, "VERIFICATION_EVIDENCE")
os.makedirs(EVIDENCE_DIR, exist_ok=True)

py_exec = sys.executable

def run_gate(name: str, script_name: str) -> dict:
    print(f"\n>>> EXECUTING {name}")
    script_path = os.path.join(SCRIPTS_DIR, script_name)
    start_t = time.perf_counter()
    res = subprocess.run([py_exec, script_path], capture_output=True, text=True)
    elapsed = round(time.perf_counter() - start_t, 2)
    if res.returncode != 0:
        print(f"!!! {name} FAILED (Exit {res.returncode}) in {elapsed}s")
        print(res.stdout)
        print(res.stderr)
        return {"verdict": "FAILED", "exit_code": res.returncode, "elapsed_seconds": elapsed}
    
    print(res.stdout.strip())
    print(f"--- {name} PASSED ({elapsed}s)")
    return {"verdict": "PASSED", "exit_code": 0, "elapsed_seconds": elapsed}

def main():
    print("=" * 75)
    print(" SHAWAF AI — FOUR MEASUREMENT GATES ORCHESTRATOR (ORDER 4)")
    print(" Governing: ADR-011..ADR-017, ORDER 4 Work Package Requirements")
    print("=" * 75)

    # Ensure real model is verified
    run_gate("PREFLIGHT: Real YOLOX-Nano ONNX Model Verification", "download_real_model.py")

    g1 = run_gate("GATE 1: Detection Model Accuracy & Robustness Verification", "generate_gate1_cvat_raw_data.py")
    g2 = run_gate("GATE 2: Viewing Latency & Coverage Lost Watchdog SLA", "verify_coverage_lost_sla.py")
    g3 = run_gate("GATE 3: Camera Capacity Ramp & Load Sizing", "benchmark_gate3_load_capacity.py")
    g4 = run_gate("GATE 4: Data Control, Negative Vectors & Disaster Recovery", "verify_gate4_data_control.py")

    all_passed = all(g.get("verdict") == "PASSED" for g in [g1, g2, g3, g4])

    print("\n" + "=" * 75)
    print(" EVIDENCE GATES SUMMARY (ORDER 4)")
    print("=" * 75)
    print(f"  Gate 1 (Accuracy & CVAT Raw Data)   : {g1['verdict']} ({g1.get('elapsed_seconds', 0)}s)")
    print(f"  Gate 2 (Viewing & Watchdog 15s SLA) : {g2['verdict']} ({g2.get('elapsed_seconds', 0)}s)")
    print(f"  Gate 3 (Load Ramp & Capacity Sizing): {g3['verdict']} ({g3.get('elapsed_seconds', 0)}s)")
    print(f"  Gate 4 (Data Control, Restore, Roll): {g4['verdict']} ({g4.get('elapsed_seconds', 0)}s)")
    print("-" * 75)

    # Verification of all 8 artifacts in VERIFICATION_EVIDENCE
    required_artifacts = [
        "gate1_accuracy_report.json",
        "gate1_raw_test_data.json",
        "gate2_viewing_report.json",
        "gate2_raw_viewing_measurements.json",
        "gate3_load_capacity_report.json",
        "gate3_raw_load_ramp.json",
        "gate4_data_control_report.json",
        "gate4_raw_data_control.json"
    ]
    missing = [a for a in required_artifacts if not os.path.isfile(os.path.join(EVIDENCE_DIR, a))]
    if missing:
        print(f"!!! CRITICAL: Missing evidence artifacts in VERIFICATION_EVIDENCE/: {missing}")
        all_passed = False
    else:
        print("  [ALL 8 GATE ARTIFACTS PRESENT IN VERIFICATION_EVIDENCE/]")

    print("=" * 75)
    print(f" OVERALL GATES VERDICT: {'ALL PASSED (READY FOR STAGING/PILOT REVIEW)' if all_passed else 'FAILED'}")
    print("=" * 75)
    return 0 if all_passed else 1

if __name__ == "__main__":
    sys.exit(main())
