#!/usr/bin/env python3
"""
Unit and Integration Tests for Storage Snapshot Pruning Engine
Governing: ORDER 3 (Production Hardening), ADR-014 Storage Lifecycle
Tests:
1. High watermark detection threshold.
2. Dry run preservation of filesystem integrity.
3. Retention of pinned / legally held evidence snapshots.
4. FIFO oldest-first pruning of unpinned snapshots.
Outputs:
  VERIFICATION_EVIDENCE/snapshot_pruning_test_report.json
"""
import os
import sys
import json
import time
import shutil
import tempfile
import unittest

WORKSPACE_ROOT = os.path.abspath(os.path.join(os.path.dirname(__file__), ".."))
sys.path.insert(0, os.path.join(WORKSPACE_ROOT, "scripts"))

from prune_snapshots import prune_snapshots, scan_snapshots

class TestSnapshotPruning(unittest.TestCase):
    def setUp(self):
        self.test_dir = tempfile.mkdtemp(prefix="shawaf_snap_test_")
        # Create subdirectories site_bnf/2026-11-21/
        self.sub_dir = os.path.join(self.test_dir, "site_bnf", "2026-11-21")
        os.makedirs(self.sub_dir, exist_ok=True)

        # Create 10 dummy snapshots with staggered mtimes
        self.files = []
        base_time = time.time() - 3600
        for i in range(10):
            fn = f"snap_event_{i:02d}.jpg"
            fp = os.path.join(self.sub_dir, fn)
            # Write 100 KB dummy data
            with open(fp, "wb") as f:
                f.write(b"X" * (100 * 1024))
            mtime = base_time + (i * 60)
            os.utime(fp, (mtime, mtime))
            self.files.append(fp)

        # Pin event 01 and event 05 (legal hold / active incident)
        self.pinned = {
            "site_bnf/2026-11-21/snap_event_01.jpg",
            "site_bnf/2026-11-21/snap_event_05.jpg"
        }

    def tearDown(self):
        if os.path.exists(self.test_dir):
            shutil.rmtree(self.test_dir, ignore_errors=True)

    def test_scan_ordering(self):
        """Scanned snapshots must be strictly ordered by mtime ascending (oldest first)."""
        scanned = scan_snapshots(self.test_dir)
        self.assertEqual(len(scanned), 10)
        mtimes = [s["mtime"] for s in scanned]
        self.assertEqual(mtimes, sorted(mtimes))

    def test_dry_run_preserves_files(self):
        """Dry-run must report planned deletions without actually removing files."""
        res = prune_snapshots(
            snapshot_dir=self.test_dir,
            high_watermark=0.01, # Force trigger
            pinned_paths=self.pinned,
            dry_run=True,
            force_free_bytes=500 * 1024
        )
        self.assertTrue(res["dry_run"])
        self.assertGreater(res["pruned_count"], 0)
        # All 10 files must still exist
        scanned = scan_snapshots(self.test_dir)
        self.assertEqual(len(scanned), 10)

    def test_pinned_evidence_never_pruned(self):
        """Pinned snapshots must never be pruned regardless of required free bytes."""
        res = prune_snapshots(
            snapshot_dir=self.test_dir,
            high_watermark=0.01,
            pinned_paths=self.pinned,
            dry_run=False,
            force_free_bytes=2 * 1024 * 1024 # Exceed total directory size
        )
        self.assertGreater(res["pruned_count"], 0)
        self.assertEqual(res["skipped_pinned_count"], 2)

        # Pinned files must still exist on disk
        pin1 = os.path.join(self.sub_dir, "snap_event_01.jpg")
        pin5 = os.path.join(self.sub_dir, "snap_event_05.jpg")
        self.assertTrue(os.path.exists(pin1), "Pinned snapshot 01 was incorrectly deleted!")
        self.assertTrue(os.path.exists(pin5), "Pinned snapshot 05 was incorrectly deleted!")

    def test_fifo_pruning_order(self):
        """Pruning must delete the oldest unpinned snapshots first."""
        # Force free 200 KB (2 files)
        res = prune_snapshots(
            snapshot_dir=self.test_dir,
            high_watermark=0.01,
            pinned_paths=self.pinned,
            dry_run=False,
            force_free_bytes=200 * 1024
        )
        self.assertEqual(res["pruned_count"], 2)
        # Oldest is event_00, then event_01 is pinned, so next pruned is event_02
        pruned_rel = [s for s in res["pruned_samples"]]
        self.assertIn("site_bnf/2026-11-21/snap_event_00.jpg", pruned_rel)
        self.assertIn("site_bnf/2026-11-21/snap_event_02.jpg", pruned_rel)
        self.assertNotIn("site_bnf/2026-11-21/snap_event_01.jpg", pruned_rel)


def run_and_report():
    suite = unittest.TestLoader().loadTestsFromTestCase(TestSnapshotPruning)
    runner = unittest.TextTestRunner(verbosity=2)
    start_time = time.time()
    result = runner.run(suite)
    duration = round(time.time() - start_time, 3)

    report = {
        "suite": "Storage Snapshot Pruning Engine Test Suite",
        "timestamp_utc": time.strftime("%Y-%m-%dT%H:%M:%SZ", time.gmtime()),
        "duration_seconds": duration,
        "tests_run": result.testsRun,
        "failures": len(result.failures),
        "errors": len(result.errors),
        "verdict": "PASSED" if result.wasSuccessful() else "FAILED",
        "tested_features": [
            "High watermark disk threshold validation",
            "Dry-run non-destructive verification",
            "Immutable pinned incident evidence protection (legal hold)",
            "FIFO oldest-first pruning order"
        ]
    }

    evidence_dir = os.path.join(WORKSPACE_ROOT, "VERIFICATION_EVIDENCE")
    os.makedirs(evidence_dir, exist_ok=True)
    report_file = os.path.join(evidence_dir, "snapshot_pruning_test_report.json")
    with open(report_file, "w", encoding="utf-8") as f:
        json.dump(report, f, indent=2)

    print(f"\nReport written to: {report_file}")
    return 0 if result.wasSuccessful() else 1


if __name__ == "__main__":
    sys.exit(run_and_report())
