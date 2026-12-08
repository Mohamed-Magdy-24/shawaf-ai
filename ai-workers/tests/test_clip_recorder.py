import os
import shutil
import subprocess
import tempfile
import unittest

import cv2
import numpy as np

from worker.clip_recorder import ClipRecorder


@unittest.skipUnless(shutil.which("ffmpeg"), "ffmpeg not installed")
class ClipRecorderTest(unittest.TestCase):
    def setUp(self):
        self.dir = tempfile.mkdtemp()

    def tearDown(self):
        shutil.rmtree(self.dir, ignore_errors=True)

    def _frame(self, i):
        f = np.full((576, 704, 3), 40, np.uint8)
        cv2.rectangle(f, (50 + i * 3, 100), (150 + i * 3, 400), (0, 200, 0), -1)
        return f

    def test_clip_has_preroll_and_ends_when_zone_empties(self):
        rec = ClipRecorder(self.dir, pre_roll_sec=2.0, max_sec=30.0, fps=5.0)
        t = 0.0
        for i in range(30):                    # 6 s of footage before the alert
            rec.feed(self._frame(i), t); t += 0.2
        rel = "SITE/2026/11/24/evt-1.mp4"
        rec.start(rel, t)
        for i in range(25):                    # 5 s inside the zone
            rec.feed(self._frame(i), t); t += 0.2
            rec.tick(t, occupied=True)
        self.assertTrue(rec.recording)
        rec.tick(t, occupied=False)
        self.assertFalse(rec.recording)
        rec.wait()
        path = os.path.join(self.dir, rel)
        self.assertTrue(os.path.exists(path))
        probe = subprocess.run(["ffprobe", "-v", "error", "-show_entries", "stream=codec_name,width,height,duration",
                                "-of", "default=nw=1", path], capture_output=True, text=True).stdout
        self.assertIn("codec_name=h264", probe)
        self.assertIn("width=704", probe)
        dur = float([l for l in probe.splitlines() if l.startswith("duration=")][0].split("=")[1])
        self.assertTrue(6.0 <= dur <= 8.0, dur)  # ~2 s pre-roll + ~5 s episode

    def test_length_cap_and_shared_clip_for_second_alert(self):
        rec = ClipRecorder(self.dir, pre_roll_sec=1.0, max_sec=3.0, fps=5.0)
        t = 0.0
        rec.feed(self._frame(0), t)
        rec.start("S/a.mp4", t)
        rec.start("S/b.mp4", t + 0.2)
        for i in range(30):
            t += 0.2
            rec.feed(self._frame(i), t)
            rec.tick(t, occupied=True)
        self.assertFalse(rec.recording)  # cap hit
        rec.wait()
        self.assertTrue(os.path.exists(os.path.join(self.dir, "S/a.mp4")))
        self.assertTrue(os.path.exists(os.path.join(self.dir, "S/b.mp4")))

    def test_encode_refuses_a_relative_path_escaping_the_base(self):
        # A rel path carrying '..' must never become an ffmpeg/copy target
        # outside the clip base directory.
        rec = ClipRecorder(self.dir)
        frame = cv2.imencode(".jpg", self._frame(0))[1].tobytes()
        rec._encode([(0.0, frame)], ["../escape.mp4"])
        escaped = os.path.join(os.path.dirname(self.dir), "escape.mp4")
        self.assertFalse(os.path.exists(escaped))
        self.assertFalse(os.path.exists(os.path.join(self.dir, "escape.mp4")))

    def test_retention_sweep_only_removes_old_clips(self):
        rec = ClipRecorder(self.dir, retention_days=1)
        old, new, snap = [os.path.join(self.dir, n) for n in ("old.mp4", "new.mp4", "snap.jpg")]
        for p in (old, new, snap):
            open(p, "wb").write(b"x")
        os.utime(old, (1, 1)); os.utime(snap, (1, 1))
        self.assertEqual(rec.sweep(), 1)
        self.assertFalse(os.path.exists(old))
        self.assertTrue(os.path.exists(new) and os.path.exists(snap))
