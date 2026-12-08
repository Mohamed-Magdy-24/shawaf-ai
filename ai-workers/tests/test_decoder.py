import sys
import unittest
from pathlib import Path

_worker_root = str(Path(__file__).resolve().parent.parent)
if _worker_root not in sys.path:
    sys.path.insert(0, _worker_root)

from worker.config import scrub_credentials, validate_rtsp_url
from worker.decoder import RTSPStreamDecoder, CameraStreamHealthData

class TestRTSPDecoderAndSanitization(unittest.TestCase):
    def test_credential_scrubbing(self):
        url_with_pass = "rtsp://admin:secretPass123@192.168.1.100:554/live/ch0"
        scrubbed = scrub_credentials(url_with_pass)
        self.assertNotIn("secretPass123", scrubbed)
        self.assertIn("rtsp://***:***@192.168.1.100:554/live/ch0", scrubbed)

        error_msg = "Connection failed to rtsp://operator:p@ssword!@factory.internal:8554/stream"
        scrubbed_err = scrub_credentials(error_msg)
        self.assertNotIn("p@ssword!", scrubbed_err)
        # The userinfo match must run to the LAST '@' before the host: a
        # first-'@' match leaves the password tail ("ssword!") in the log.
        self.assertNotIn("ssword!", scrubbed_err)
        self.assertNotIn("p@", scrubbed_err)
        self.assertIn("rtsp://***:***@factory.internal:8554/stream", scrubbed_err)

    def test_rtsp_url_validation(self):
        # Valid URLs
        self.assertTrue(validate_rtsp_url("rtsp://192.168.1.50/stream1"))
        self.assertTrue(validate_rtsp_url("rtsp://admin:pass@192.168.1.50:554/live/sub"))
        self.assertTrue(validate_rtsp_url("rtsps://camera.lan:322/ch0?token=xyz"))

        # Invalid URLs (command injection vectors, wrong protocols)
        self.assertFalse(validate_rtsp_url("http://192.168.1.50/stream"))
        self.assertFalse(validate_rtsp_url("rtsp://192.168.1.50/stream; rm -rf /"))
        self.assertFalse(validate_rtsp_url("rtsp://`whoami`@192.168.1.50/"))
        self.assertFalse(validate_rtsp_url(""))

    def test_ffmpeg_cmd_construction_shell_false(self):
        decoder = RTSPStreamDecoder(
            camera_id="cam-test",
            rtsp_url="rtsp://127.0.0.1:58556/token/ch0",
            width=640,
            height=360
        )
        cmd = decoder.build_ffmpeg_cmd()
        # Verify argument list structure for shell=False
        self.assertIsInstance(cmd, list)
        self.assertIn("-rtsp_transport", cmd)
        self.assertIn("tcp", cmd)
        self.assertIn("-vf", cmd)
        self.assertIn("scale=640:360", cmd)
        self.assertIn("image2pipe", cmd)
        self.assertIn("bgr24", cmd)
        self.assertIn("rawvideo", cmd)
        self.assertEqual(cmd[-1], "-")

    def test_health_telemetry_defaults(self):
        health = CameraStreamHealthData("cam-01")
        self.assertFalse(health.online)
        self.assertEqual(health.fps_decoded, 0.0)
        self.assertEqual(health.dropped_frames, 0)
        self.assertEqual(health.last_frame_utc_ms, 0)

    def test_subprocess_lifecycle_and_terminate(self):
        decoder = RTSPStreamDecoder(
            camera_id="cam-lifecycle",
            rtsp_url="rtsp://127.0.0.1:58556/token/live",
            width=320,
            height=240
        )
        # Mock process
        import io
        from unittest.mock import MagicMock
        mock_proc = MagicMock()
        mock_proc.stdout = io.BytesIO(b"")
        mock_proc.stderr = io.BytesIO(b"")
        mock_proc.poll.return_value = None

        decoder.process = mock_proc
        decoder._terminate_process()

        self.assertIsNone(decoder.process)
        mock_proc.terminate.assert_called_once()
        self.assertTrue(mock_proc.stdout.closed)
        self.assertTrue(mock_proc.stderr.closed)

    def test_reconnection_loop_backoff(self):
        decoder = RTSPStreamDecoder(
            camera_id="cam-recon",
            rtsp_url="rtsp://127.0.0.1:58556/token/stream",
            width=320,
            height=240
        )
        # Test stop sets online=False
        decoder.start()
        decoder.stop()
        self.assertFalse(decoder.health.online)
        self.assertFalse(decoder._running)

if __name__ == '__main__':
    unittest.main()


class TestDecoderReconnectAndStall(unittest.TestCase):
    """Reconnect backoff and the stall watchdog, driven by a fake ffmpeg program."""

    def _fake(self, tmp, body):
        import os, stat
        script = os.path.join(tmp, "fake_ffmpeg.sh")
        log = os.path.join(tmp, "spawns.log")
        with open(script, "w") as f:
            f.write("#!/bin/sh\necho x >> '%s'\n%s\n" % (log, body))
        os.chmod(script, os.stat(script).st_mode | stat.S_IEXEC)
        return script, log

    def _spawns(self, log):
        import os
        return len(open(log).read().split()) if os.path.exists(log) else 0

    def _run(self, body, seconds, **kw):
        import tempfile, time
        with tempfile.TemporaryDirectory() as tmp:
            script, log = self._fake(tmp, body)
            d = RTSPStreamDecoder("cam-t", "rtsp://127.0.0.1:58556/k", width=4, height=2, ffmpeg_bin=script, **kw)
            d.start()
            time.sleep(seconds)
            d.stop()
            return self._spawns(log), d

    def test_backoff_grows_while_no_frame_arrives(self):
        spawns, _ = self._run("exit 1", 1.5, reconnect_min_sec=0.05, reconnect_max_sec=2.0, stall_sec=30, first_frame_timeout_sec=30)
        # Doubling 0.05, 0.1, 0.2, 0.4, 0.8: about 5-6 starts. A flat 0.05s delay would give 20 or more.
        self.assertLessEqual(spawns, 8)
        self.assertGreaterEqual(spawns, 3)

    def test_backoff_resets_after_a_real_frame(self):
        spawns, d = self._run("head -c 24 /dev/zero", 1.5, reconnect_min_sec=0.05, reconnect_max_sec=2.0, stall_sec=30, first_frame_timeout_sec=30)
        self.assertGreaterEqual(spawns, 8)

    def test_stall_watchdog_restarts_a_silent_connection(self):
        spawns, d = self._run("exec sleep 30", 4.5, reconnect_min_sec=0.05, reconnect_max_sec=0.2, stall_sec=0.5, first_frame_timeout_sec=1.0)
        self.assertGreaterEqual(d.stall_kills, 2)
        self.assertGreaterEqual(spawns, 3)

    def test_timings_come_from_settings(self):
        import os
        os.environ["DECODER_STALL_SEC"] = "7"
        os.environ["DECODER_RECONNECT_MAX_SEC"] = "11"
        try:
            d = RTSPStreamDecoder("cam-t", "rtsp://127.0.0.1:58556/k")
            self.assertEqual(d.stall_sec, 7.0)
            self.assertEqual(d.reconnect_max_sec, 11.0)
            self.assertEqual(d.first_frame_timeout_sec, 20.0)
        finally:
            del os.environ["DECODER_STALL_SEC"]
            del os.environ["DECODER_RECONNECT_MAX_SEC"]
