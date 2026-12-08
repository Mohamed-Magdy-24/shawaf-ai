"""Per-violation video clips.

The recorder keeps a short rolling buffer of JPEG frames. When an intrusion episode
starts it begins a clip with that pre-roll, keeps adding frames while someone is inside
the zone, and encodes an H.264 MP4 when the zone is empty or the length cap is hit.
The file is written next to the snapshot (same path, .mp4) on the shared evidence volume,
and edged serves it through the authenticated violation API.
"""
import logging
import os
import shutil
import subprocess
import threading
import time
from collections import deque
from typing import Deque, List, Optional, Tuple

import cv2
import numpy as np

from worker.path_ids import contained_path

logger = logging.getLogger(__name__)


class ClipRecorder:
    def __init__(self, base_dir: str, ffmpeg_bin: str = "ffmpeg", pre_roll_sec: float = 5.0,
                 max_sec: float = 90.0, fps: float = 5.0, retention_days: float = 14.0,
                 jpeg_quality: int = 70):
        self.base_dir = base_dir
        self.ffmpeg_bin = ffmpeg_bin
        self.pre_roll_sec = pre_roll_sec
        self.max_sec = max_sec
        self.fps = fps
        self.retention_days = retention_days
        self.jpeg_quality = jpeg_quality
        self._interval = 1.0 / fps if fps > 0 else 0.2
        self._last_sample = -1e9
        self._pre: Deque[Tuple[float, bytes]] = deque()
        self._frames: List[Tuple[float, bytes]] = []
        self._rels: List[str] = []
        self._start_t: Optional[float] = None
        self._lock = threading.Lock()
        self._workers: List[threading.Thread] = []

    @property
    def recording(self) -> bool:
        return self._start_t is not None

    def feed(self, frame: np.ndarray, now_mono: float) -> None:
        """Offer every decoded frame; the recorder keeps about `fps` of them."""
        if now_mono - self._last_sample < self._interval * 0.9:
            return
        self._last_sample = now_mono
        ok, buf = cv2.imencode(".jpg", frame, [cv2.IMWRITE_JPEG_QUALITY, self.jpeg_quality])
        if not ok:
            return
        item = (now_mono, buf.tobytes())
        if self._start_t is not None:
            self._frames.append(item)
        else:
            self._pre.append(item)
            while self._pre and now_mono - self._pre[0][0] > self.pre_roll_sec:
                self._pre.popleft()

    def start(self, rel_path: str, now_mono: float) -> None:
        """Start a clip for this violation, or attach it to the clip already recording."""
        if self._start_t is not None:
            if rel_path not in self._rels:
                self._rels.append(rel_path)
            return
        self._frames = list(self._pre)
        self._pre.clear()
        self._rels = [rel_path]
        self._start_t = now_mono

    def tick(self, now_mono: float, occupied: bool) -> None:
        """Finish the clip when the zone is empty or the length cap is reached."""
        if self._start_t is None:
            return
        if (not occupied) or (now_mono - self._start_t) >= self.max_sec:
            self.finish()

    def finish(self) -> None:
        if self._start_t is None:
            return
        frames, rels = self._frames, self._rels
        self._frames, self._rels, self._start_t = [], [], None
        t = threading.Thread(target=self._encode, args=(frames, rels), daemon=True)
        t.start()
        self._workers = [w for w in self._workers if w.is_alive()] + [t]

    def wait(self, timeout: float = 30.0) -> None:
        for w in list(self._workers):
            w.join(timeout)

    def _encode(self, frames: List[Tuple[float, bytes]], rels: List[str]) -> None:
        if not frames or not rels:
            return
        try:
            # Every destination is resolved against the base directory
            # first: a relative path carrying '..' must never become an
            # ffmpeg or copy target outside it.
            first = contained_path(self.base_dir, rels[0])
            extras = [contained_path(self.base_dir, extra) for extra in rels[1:]]
        except ValueError as e:
            logger.error("Clip encode refused: %s", e)
            return
        os.makedirs(os.path.dirname(first), exist_ok=True)
        tmp = first + ".part.mp4"
        cmd = [self.ffmpeg_bin, "-y", "-loglevel", "error", "-f", "image2pipe", "-framerate", str(self.fps),
               "-vcodec", "mjpeg", "-i", "-", "-vf", "scale=trunc(iw/2)*2:trunc(ih/2)*2",
               "-c:v", "libx264", "-preset", "veryfast", "-pix_fmt", "yuv420p", "-movflags", "+faststart", tmp]
        try:
            p = subprocess.Popen(cmd, stdin=subprocess.PIPE, stderr=subprocess.PIPE)
            for _, jpg in frames:
                p.stdin.write(jpg)
            p.stdin.close()
            err = p.stderr.read().decode("utf-8", "replace")[-300:]
            if p.wait(timeout=120) != 0:
                logger.error("Clip encode failed for %s: %s", rels[0], err)
                return
            os.replace(tmp, first)
            for dst in extras:
                os.makedirs(os.path.dirname(dst), exist_ok=True)
                shutil.copyfile(first, dst)
            logger.info("Clip saved %s (%d frames, %.1fs)", rels[0], len(frames), len(frames) / self.fps)
        except Exception as e:  # never let evidence video break detection
            logger.error("Clip encode error for %s: %s", rels[0], e)
        finally:
            try:
                os.remove(tmp)
            except OSError:
                pass
        self.sweep()

    def sweep(self) -> int:
        """Delete clips older than the retention period. Snapshots are not touched."""
        removed = 0
        cutoff = time.time() - self.retention_days * 86400
        for root, _, files in os.walk(self.base_dir):
            for f in files:
                if f.endswith(".mp4"):
                    path = os.path.join(root, f)
                    try:
                        if os.path.getmtime(path) < cutoff:
                            os.remove(path)
                            removed += 1
                    except OSError:
                        pass
        return removed
