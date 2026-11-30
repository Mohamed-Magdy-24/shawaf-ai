import subprocess
import threading
import time
import logging
import queue
import shutil
import os
from typing import List, Optional, Tuple
import numpy as np

from worker.target_policy import validate_camera_target
from worker.config import scrub_credentials, validate_rtsp_url

logger = logging.getLogger(__name__)

def _env_float(name: str, default: float) -> float:
    try:
        value = float(os.getenv(name, ""))
        return value if value > 0 else default
    except ValueError:
        return default


class CameraStreamHealthData:
    def __init__(
        self,
        camera_id: str,
        online: bool = False,
        fps_decoded: float = 0.0,
        dropped_frames: int = 0,
        last_frame_utc_ms: int = 0,
    ):
        self.camera_id = camera_id
        self.online = online
        self.fps_decoded = fps_decoded
        self.dropped_frames = dropped_frames
        self.last_frame_utc_ms = last_frame_utc_ms

class RTSPStreamDecoder:
    """
    RTSP stream decoder using FFmpeg subprocess per ADR-012 and Anti-Failure Law 9.
    Maintains a bounded latest-frame queue (maxsize 1-2) and telemetry for drops/FPS.
    """

    def __init__(
        self,
        camera_id: str,
        rtsp_url: str,
        width: int = 640,
        height: int = 360,
        ffmpeg_bin: str = "ffmpeg",
        max_queue_size: int = 2,
        stall_sec: Optional[float] = None,
        first_frame_timeout_sec: Optional[float] = None,
        reconnect_min_sec: Optional[float] = None,
        reconnect_max_sec: Optional[float] = None,
    ):
        validate_camera_target(rtsp_url)
        if not validate_rtsp_url(rtsp_url):
            raise ValueError(f"Invalid RTSP URL format: {scrub_credentials(rtsp_url)}")
        self.camera_id = camera_id
        self.rtsp_url = rtsp_url
        self.width = width
        self.height = height
        self.frame_size = width * height * 3
        self.ffmpeg_bin = ffmpeg_bin
        self.max_queue_size = max_queue_size
        # All timings are settings (env), never fixed in code paths.
        self.stall_sec = _env_float("DECODER_STALL_SEC", 10.0) if stall_sec is None else float(stall_sec)
        self.first_frame_timeout_sec = _env_float("DECODER_FIRST_FRAME_TIMEOUT_SEC", 20.0) if first_frame_timeout_sec is None else float(first_frame_timeout_sec)
        self.reconnect_min_sec = _env_float("DECODER_RECONNECT_MIN_SEC", 1.0) if reconnect_min_sec is None else float(reconnect_min_sec)
        self.reconnect_max_sec = _env_float("DECODER_RECONNECT_MAX_SEC", 30.0) if reconnect_max_sec is None else float(reconnect_max_sec)
        self._progress_mono = time.monotonic()
        self._watchdog: Optional[threading.Thread] = None
        self.stall_kills = 0

        self.process: Optional[subprocess.Popen] = None
        self._frame_queue: queue.Queue = queue.Queue(maxsize=max_queue_size)
        self._running = False
        self._thread: Optional[threading.Thread] = None

        # Health & Telemetry
        self.health = CameraStreamHealthData(camera_id)
        self._lock = threading.Lock()
        self._frames_decoded_counter = 0
        self._last_fps_calc_time = time.monotonic()

    def build_ffmpeg_cmd(self) -> List[str]:
        """Constructs argument list for FFmpeg (shell=False mandatory)."""
        bin_path = shutil.which(self.ffmpeg_bin) or self.ffmpeg_bin
        return [
            bin_path,
            "-loglevel", "error",
            "-protocol_whitelist", "rtsp,rtsps,tcp,tls,rtp,udp",
            "-rtsp_transport", "tcp",
            "-i", self.rtsp_url,
            "-vf", f"scale={self.width}:{self.height}",
            "-f", "image2pipe",
            "-pix_fmt", "bgr24",
            "-vcodec", "rawvideo",
            "-"
        ]

    def start(self):
        """Starts background frame reader loop."""
        if self._running:
            return
        self._running = True
        self._thread = threading.Thread(target=self._reader_loop, daemon=True, name=f"decoder-{self.camera_id}")
        self._thread.start()
        self._watchdog = threading.Thread(target=self._watchdog_loop, daemon=True, name=f"decoder-watchdog-{self.camera_id}")
        self._watchdog.start()
        logger.info("Decoder started for camera %s (RTSP: %s)", self.camera_id, scrub_credentials(self.rtsp_url))

    def _spawn_process(self) -> subprocess.Popen:
        cmd = self.build_ffmpeg_cmd()
        safe_log = scrub_credentials(" ".join(cmd))
        logger.debug("Spawning FFmpeg subprocess: %s", safe_log)
        proc = subprocess.Popen(
            cmd,
            stdout=subprocess.PIPE,
            stderr=subprocess.PIPE,
            shell=False,
            bufsize=10**7
        )

        # Prevent OS pipe deadlock by draining stderr in a background daemon thread
        def _drain_stderr(pipe, cam_id):
            try:
                for line in iter(pipe.readline, b''):
                    if line:
                        logger.debug("[FFmpeg-%s] %s", cam_id, scrub_credentials(line.decode(errors='replace').strip()))
            except Exception:
                pass
            finally:
                try:
                    pipe.close()
                except Exception:
                    pass

        if proc.stderr:
            drain_t = threading.Thread(target=_drain_stderr, args=(proc.stderr, self.camera_id), daemon=True)
            drain_t.start()

        return proc

    def _sleep_with_cancel(self, duration: float):
        deadline = time.monotonic() + duration
        while self._running and time.monotonic() < deadline:
            time.sleep(min(0.05, max(0.005, deadline - time.monotonic())))

    def _watchdog_loop(self):
        """Kills an ffmpeg that is connected but delivers no frames, so the blocked read returns and the reader reconnects."""
        while self._running:
            self._sleep_with_cancel(1.0)
            proc = self.process
            if not self._running or proc is None or proc.poll() is not None:
                continue
            with self._lock:
                had_frame = self.health.online
            limit = self.stall_sec if had_frame else self.first_frame_timeout_sec
            if time.monotonic() - self._progress_mono > limit:
                self.stall_kills += 1
                logger.warning("No frames for %.0fs on camera %s, restarting the stream reader", limit, self.camera_id)
                self._progress_mono = time.monotonic()
                try:
                    proc.kill()
                except Exception:
                    pass

    def _reader_loop(self):
        reconnect_delay = self.reconnect_min_sec
        while self._running:
            try:
                self.process = self._spawn_process()
                self._progress_mono = time.monotonic()
                with self._lock:
                    self.health.online = False

                while self._running and self.process and self.process.poll() is None:
                    raw_frame = self.process.stdout.read(self.frame_size)
                    if not raw_frame or len(raw_frame) < self.frame_size:
                        logger.warning("Incomplete frame received for camera %s, reconnecting...", self.camera_id)
                        break

                    frame = np.frombuffer(raw_frame, dtype=np.uint8).reshape((self.height, self.width, 3))
                    now_ms = int(time.time() * 1000)
                    self._progress_mono = time.monotonic()
                    # A real frame arrived: the next failure starts again from the short delay.
                    reconnect_delay = self.reconnect_min_sec

                    # Bounded latest-frame queue: drop older frame if full
                    try:
                        self._frame_queue.put_nowait((frame, now_ms))
                    except queue.Full:
                        try:
                            _ = self._frame_queue.get_nowait()
                            with self._lock:
                                self.health.dropped_frames += 1
                        except queue.Empty:
                            pass
                        self._frame_queue.put_nowait((frame, now_ms))

                    # Update telemetry
                    with self._lock:
                        self.health.online = True
                        self.health.last_frame_utc_ms = now_ms
                        self._frames_decoded_counter += 1
                        now_mono = time.monotonic()
                        elapsed = now_mono - self._last_fps_calc_time
                        if elapsed >= 1.0:
                            self.health.fps_decoded = round(self._frames_decoded_counter / elapsed, 2)
                            self._frames_decoded_counter = 0
                            self._last_fps_calc_time = now_mono

            except FileNotFoundError:
                logger.error("FFmpeg binary '%s' not found on system path.", self.ffmpeg_bin)
                with self._lock:
                    self.health.online = False
                self._sleep_with_cancel(2.0)
            except Exception as e:
                logger.error("Error in decoder loop for %s: %s", self.camera_id, scrub_credentials(str(e)))
                with self._lock:
                    self.health.online = False
            finally:
                with self._lock:
                    self.health.online = False
                    self.health.fps_decoded = 0.0
                self._terminate_process()

            if self._running:
                logger.info("Attempting reconnection for camera %s in %.1fs...", self.camera_id, reconnect_delay)
                self._sleep_with_cancel(reconnect_delay)
                reconnect_delay = min(reconnect_delay * 2, self.reconnect_max_sec)

    def get_latest_frame(self, timeout: float = 0.5) -> Optional[Tuple[np.ndarray, int]]:
        """Retrieves the latest available frame and timestamp (ms) from the queue."""
        try:
            return self._frame_queue.get(timeout=timeout)
        except queue.Empty:
            return None

    def get_health(self) -> CameraStreamHealthData:
        """Returns snapshot of current stream health metrics."""
        with self._lock:
            # Check for coverage lost / stream freeze
            now_ms = int(time.time() * 1000)
            if self.health.online and self.health.last_frame_utc_ms > 0:
                if (now_ms - self.health.last_frame_utc_ms) > 15000:  # 15s freeze
                    self.health.online = False

            data = CameraStreamHealthData(self.camera_id)
            data.online = self.health.online
            data.fps_decoded = self.health.fps_decoded
            data.dropped_frames = self.health.dropped_frames
            data.last_frame_utc_ms = self.health.last_frame_utc_ms
            return data

    def _terminate_process(self):
        proc = self.process
        self.process = None
        if proc:
            try:
                proc.terminate()
                proc.wait(timeout=2)
            except Exception:
                try:
                    proc.kill()
                    proc.wait(timeout=1)
                except Exception:
                    pass
            finally:
                if proc.stdout:
                    try:
                        proc.stdout.close()
                    except Exception:
                        pass
                if proc.stderr:
                    try:
                        proc.stderr.close()
                    except Exception:
                        pass

    def stop(self):
        """Stops the decoder and worker thread."""
        self._running = False
        self._terminate_process()
        if self._thread and self._thread.is_alive():
            self._thread.join(timeout=3)
        if self._watchdog and self._watchdog.is_alive():
            self._watchdog.join(timeout=2)
        with self._lock:
            self.health.online = False
        logger.info("Decoder stopped for camera %s", self.camera_id)
