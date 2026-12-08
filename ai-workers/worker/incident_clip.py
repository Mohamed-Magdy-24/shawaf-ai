"""One combined clip per incident: the per-camera segments, in the order they happened.

Each camera records its own segment while the followed person is on it (ClipRecorder). When the
incident ends the segments are joined into a single MP4 with ffmpeg, scaled to the first segment's
size so cameras with different resolutions still join.
"""
import logging
import os
import subprocess
import threading
import time
from typing import Dict, List, Tuple

from worker.path_ids import contained_path, require_path_id

logger = logging.getLogger(__name__)


class IncidentClips:
    def __init__(self, base_dir: str, ffmpeg_bin: str = "ffmpeg") -> None:
        self.base_dir, self.ffmpeg_bin = base_dir, ffmpeg_bin
        self._seg: Dict[str, List[Tuple[float, str, str]]] = {}  # uid -> [(t, camera, rel)]
        self._lock = threading.Lock()

    @staticmethod
    def segment_rel(site_id: str, uid: str, camera: str, n: int) -> str:
        # All three ids become path segments verbatim (see worker.path_ids):
        # a separator or '..' in any of them would place the segment
        # outside the clip base directory.
        require_path_id(site_id, "site_id")
        require_path_id(uid, "incident id")
        require_path_id(camera, "camera_id")
        return "%s/incidents/%s/%s-%d.mp4" % (site_id, uid, camera, n)

    def add(self, uid: str, camera: str, rel: str) -> None:
        with self._lock:
            lst = self._seg.setdefault(uid, [])
            if all(r != rel for _, _, r in lst):
                lst.append((time.time(), camera, rel))

    def count(self, uid: str, camera: str) -> int:
        with self._lock:
            return sum(1 for _, c, _ in self._seg.get(uid, []) if c == camera)

    def assemble(self, site_id: str, uid: str) -> str:
        """Returns the combined clip's relative path, or '' when there is nothing to join."""
        require_path_id(site_id, "site_id")
        require_path_id(uid, "incident id")
        with self._lock:
            segs = sorted(self._seg.pop(uid, []))
        files = [r for _, _, r in segs if os.path.isfile(os.path.join(self.base_dir, r))]
        if not files:
            return ""
        out_rel = "%s/incidents/%s/incident.mp4" % (site_id, uid)
        out = contained_path(self.base_dir, out_rel)
        os.makedirs(os.path.dirname(out), exist_ok=True)
        if len(files) == 1:
            import shutil
            shutil.copyfile(os.path.join(self.base_dir, files[0]), out)
            return out_rel
        try:
            w, h = self._size(os.path.join(self.base_dir, files[0]))
            cmd = [self.ffmpeg_bin, "-y", "-loglevel", "error"]
            for f in files:
                cmd += ["-i", os.path.join(self.base_dir, f)]
            chains = "".join("[%d:v]scale=%d:%d:force_original_aspect_ratio=decrease,pad=%d:%d:(ow-iw)/2:(oh-ih)/2,setsar=1,fps=5[v%d];"
                             % (i, w, h, w, h, i) for i in range(len(files)))
            chains += "".join("[v%d]" % i for i in range(len(files))) + "concat=n=%d:v=1:a=0[v]" % len(files)
            cmd += ["-filter_complex", chains, "-map", "[v]", "-c:v", "libx264", "-preset", "veryfast",
                    "-pix_fmt", "yuv420p", "-movflags", "+faststart", out + ".part.mp4"]
            r = subprocess.run(cmd, capture_output=True, timeout=300)
            if r.returncode != 0:
                logger.error("Incident clip join failed: %s", r.stderr.decode("utf-8", "replace")[-300:])
                return ""
            os.replace(out + ".part.mp4", out)
            return out_rel
        except Exception as e:
            logger.error("Incident clip join error: %s", e)
            return ""

    def _size(self, path: str) -> Tuple[int, int]:
        import cv2
        c = cv2.VideoCapture(path)
        w, h = int(c.get(cv2.CAP_PROP_FRAME_WIDTH)), int(c.get(cv2.CAP_PROP_FRAME_HEIGHT))
        c.release()
        w, h = (w or 640), (h or 360)
        return w - w % 2, h - h % 2
