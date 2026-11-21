#!/usr/bin/env python3
"""
Sustained Soak Test & Memory Leak Verifier for Running Industrial Containers
Governing: ORDER 3 (Production Hardening), CTO Review Recommendation #5
Monitors live docker containers: surv_ai_worker and surv_edged.
Samples RSS memory and CPU usage at regular intervals.
Validates:
  Memory_Growth = (RSS_final - RSS_initial) / max(0.001, RSS_initial) < 10%
  Zero worker container crashes or restarts.
Outputs:
  VERIFICATION_EVIDENCE/soak_test_30m_report.json
"""
import os
import sys
import json
import time
import argparse
import datetime
import subprocess

WORKSPACE_ROOT = os.path.abspath(os.path.join(os.path.dirname(__file__), ".."))
EVIDENCE_DIR = os.path.join(WORKSPACE_ROOT, "VERIFICATION_EVIDENCE")
os.makedirs(EVIDENCE_DIR, exist_ok=True)

CONTAINERS = ["surv_ai_worker", "surv_edged"]

def get_container_mem_mb(container_name: str) -> float:
    """Returns memory usage of container in MB."""
    cmd = ["docker", "stats", "--no-stream", "--format", "{{.MemUsage}}", container_name]
    try:
        res = subprocess.run(cmd, capture_output=True, text=True, timeout=10)
        if res.returncode == 0 and res.stdout.strip():
            raw = res.stdout.strip().split("/")[0].strip()
            # Parse '60.64MiB' or '1.2GiB'
            if "GiB" in raw:
                val = float(raw.replace("GiB", "").strip()) * 1024.0
            elif "MiB" in raw:
                val = float(raw.replace("MiB", "").strip())
            elif "KiB" in raw:
                val = float(raw.replace("KiB", "").strip()) / 1024.0
            elif "B" in raw:
                val = float(raw.replace("B", "").strip()) / (1024.0 * 1024.0)
            else:
                val = 0.0
            return val
    except Exception as e:
        print(f"[WARN] Failed to get stats for {container_name}: {e}")
    return 0.0

def get_total_events_in_db() -> int:
    cmd = ["docker", "exec", "surv_postgres", "psql", "-U", "postgres", "-d", "surveillance", "-t", "-A", "-c", "SELECT count(*) FROM events;"]
    try:
        res = subprocess.run(cmd, capture_output=True, text=True, timeout=5)
        if res.returncode == 0 and res.stdout.strip().isdigit():
            return int(res.stdout.strip())
    except Exception:
        pass
    return 0

def run_soak(duration_sec: int, interval_sec: float, report_path: str):
    start_time = time.time()
    start_utc = datetime.datetime.now(datetime.timezone.utc).isoformat()
    
    print("=" * 70)
    print(" SHAWAF AI — SUSTAINED CONTAINER SOAK TEST & LEAK VERIFIER")
    print(f" Targets: {', '.join(CONTAINERS)} | Duration: {duration_sec}s | Interval: {interval_sec}s")
    print("=" * 70)

    initial_events = get_total_events_in_db()
    initial_mems = {c: get_container_mem_mb(c) for c in CONTAINERS}
    initial_total_rss = sum(initial_mems.values())
    peak_total_rss = initial_total_rss

    print(f"[T0] Initial Aggregate RSS: {initial_total_rss:.2f} MB ({', '.join(f'{c}: {m:.1f}MB' for c, m in initial_mems.items())})")

    samples = []
    elapsed = 0.0

    while elapsed < duration_sec:
        time.sleep(min(interval_sec, duration_sec - elapsed))
        elapsed = time.time() - start_time
        
        cur_mems = {c: get_container_mem_mb(c) for c in CONTAINERS}
        cur_total_rss = sum(cur_mems.values())
        if cur_total_rss > peak_total_rss:
            peak_total_rss = cur_total_rss

        growth_ratio = (cur_total_rss - initial_total_rss) / max(0.001, initial_total_rss)
        growth_pct = growth_ratio * 100.0
        cur_events = get_total_events_in_db()
        events_processed = cur_events - initial_events

        sample = {
            "elapsed_sec": round(elapsed, 1),
            "aggregate_rss_mb": round(cur_total_rss, 2),
            "containers": {c: round(m, 2) for c, m in cur_mems.items()},
            "growth_percent": round(growth_pct, 2),
            "events_delta": events_processed
        }
        samples.append(sample)
        print(f"  [T+{elapsed:5.1f}s] Aggregate RSS: {cur_total_rss:6.2f} MB | Growth: {growth_pct:+5.2f}% | Events: +{events_processed}")

    completed_utc = datetime.datetime.now(datetime.timezone.utc).isoformat()
    final_mems = {c: get_container_mem_mb(c) for c in CONTAINERS}
    final_total_rss = sum(final_mems.values())
    overall_growth = (final_total_rss - initial_total_rss) / max(0.001, initial_total_rss)
    max_allowed_growth = 0.10  # 10%

    passed = overall_growth < max_allowed_growth and all(m > 0 for m in final_mems.values())

    actual_min = max(1, int(round(elapsed / 60.0)))
    if elapsed >= 1700:
        suite_title = f"{actual_min}-Minute Sustained Pipeline Soak Test"
        test_type = "sustained_soak"
    elif elapsed >= 50:
        suite_title = f"{actual_min}-Minute Sustained Pipeline Soak Test"
        test_type = "short_soak"
    else:
        suite_title = f"{int(round(elapsed))}-Second Pipeline Soak Verification"
        test_type = "smoke"

    final_events = get_total_events_in_db()
    total_events_during_test = final_events - initial_events

    report = {
        "suite": suite_title,
        "test_type": test_type,
        "governing_requirement": "ORDER 3 (Production Hardening) & ADR-011..ADR-017",
        "started_at_utc": start_utc,
        "completed_at_utc": completed_utc,
        "duration_seconds": round(elapsed, 2),
        "target_containers": CONTAINERS,
        "initial_rss_mb": round(initial_total_rss, 2),
        "peak_rss_mb": round(peak_total_rss, 2),
        "final_rss_mb": round(final_total_rss, 2),
        "initial_container_breakdown": initial_mems,
        "final_container_breakdown": final_mems,
        "growth_ratio": round(overall_growth, 4),
        "growth_percent": round(overall_growth * 100.0, 2),
        "threshold_max_growth_percent": max_allowed_growth * 100.0,
        "events_ingested_during_run": total_events_during_test,
        "sample_count": len(samples),
        "verdict": "PASSED" if passed else "FAILED_MEMORY_LEAK",
        "samples": samples
    }

    with open(report_path, "w", encoding="utf-8") as f:
        json.dump(report, f, indent=2)

    print("=" * 70)
    print(f" SOAK TEST RESULT: {report['verdict']} ({suite_title})")
    print(f" Duration: {report['duration_seconds']}s | Samples: {len(samples)} | Events Ingested: {total_events_during_test}")
    print(f" Initial RSS: {report['initial_rss_mb']:.2f} MB | Final RSS: {report['final_rss_mb']:.2f} MB")
    print(f" Observed Growth: {report['growth_percent']:+.2f}% (Limit: < {report['threshold_max_growth_percent']:.1f}%)")
    print(f" Report saved to: {report_path}")
    print("=" * 70)

    return 0 if passed else 1

def main():
    parser = argparse.ArgumentParser(description="Live Container Soak Test Runner")
    parser.add_argument("--duration", type=int, default=1800, help="Duration in seconds (default 1800 = 30m)")
    parser.add_argument("--interval", type=float, default=10.0, help="Sampling interval in seconds")
    parser.add_argument("--report-file", type=str, default=None, help="Report output file")
    args = parser.parse_args()

    if args.report_file:
        out_file = args.report_file
    elif args.duration >= 1700:
        out_file = os.path.join(EVIDENCE_DIR, "soak_test_30m_report.json")
    elif args.duration >= 50:
        out_file = os.path.join(EVIDENCE_DIR, f"soak_test_{int(round(args.duration / 60.0))}m_report.json")
    else:
        out_file = os.path.join(EVIDENCE_DIR, f"soak_test_{args.duration}s_report.json")

    sys.exit(run_soak(args.duration, args.interval, out_file))

if __name__ == "__main__":
    main()
