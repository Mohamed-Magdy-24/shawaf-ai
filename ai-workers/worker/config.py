import os
import socket
import re
from pathlib import Path


def _get_env_or_file(env_keys, file_keys, default):
    for fk in file_keys:
        fpath = os.getenv(fk)
        if fpath and os.path.isfile(fpath):
            try:
                with open(fpath, "r", encoding="utf-8") as f:
                    val = f.read().strip()
                    if val:
                        return val
            except Exception:
                pass
    for ek in env_keys:
        val = os.getenv(ek)
        if val:
            return val
    return default


try:
    from pydantic import BaseModel, Field
    class WorkerConfig(BaseModel):
        site_id: str = Field(default_factory=lambda: os.getenv("SITE_ID", ""))
        worker_id: str = Field(default_factory=lambda: os.getenv("WORKER_ID") or "worker-" + socket.gethostname())
        edged_grpc_target: str = Field(default_factory=lambda: os.getenv("EDGED_GRPC_TARGET", os.getenv("EDGED_GRPC_ADDR", "127.0.0.1:50051")))
        shared_secret_token: str = Field(
            default_factory=lambda: _get_env_or_file(
                ["EDGE_SERVICE_TOKEN", "EDGED_WORKER_SHARED_TOKEN", "WORKER_TOKEN", "SHARED_SECRET_TOKEN"],
                ["EDGE_SERVICE_TOKEN_FILE", "EDGED_WORKER_SHARED_TOKEN_FILE", "WORKER_TOKEN_FILE", "SHARED_SECRET_TOKEN_FILE"],
                ""
            )
        )
        snapshot_base_dir: str = Field(
            default_factory=lambda: os.getenv(
                "SNAPSHOT_BASE_DIR",
                str(Path(__file__).resolve().parents[2] / "data" / "snapshots")
            )
        )
        sample_rate_fps: float = Field(default_factory=lambda: float(os.getenv("SAMPLE_RATE_FPS", "5.0")))
        ppe_sample_rate_fps: float = Field(default_factory=lambda: float(os.getenv("PPE_SAMPLE_RATE_FPS", "0.5")))
        heartbeat_interval_sec: float = Field(default_factory=lambda: float(os.getenv("HEARTBEAT_INTERVAL_SEC", "5.0")))
        coverage_lost_timeout_sec: float = Field(default_factory=lambda: float(os.getenv("COVERAGE_LOST_TIMEOUT_SEC", "15.0")))
        ffmpeg_bin: str = Field(default_factory=lambda: os.getenv("FFMPEG_BIN", "ffmpeg"))
        cooldown_sec: float = Field(default_factory=lambda: float(os.getenv("EVENT_COOLDOWN_SEC", "60.0")))
        clip_pre_roll_sec: float = Field(default_factory=lambda: float(os.getenv("CLIP_PRE_ROLL_SEC", "5.0")))
        clip_max_sec: float = Field(default_factory=lambda: float(os.getenv("CLIP_MAX_SEC", "90.0")))
        clip_fps: float = Field(default_factory=lambda: float(os.getenv("CLIP_FPS", "5.0")))
        clip_retention_days: float = Field(default_factory=lambda: float(os.getenv("CLIP_RETENTION_DAYS", "14")))
        confidence_threshold: float = Field(default_factory=lambda: float(os.getenv("CONFIDENCE_THRESHOLD", "0.50")))
        model_path: str = Field(default_factory=lambda: os.getenv("MODEL_PATH") or os.getenv("ONNX_MODEL_PATH", ""))
        ppe_model_path: str = Field(default_factory=lambda: os.getenv("PPE_MODEL_PATH", ""))
        shadow_mode: bool = Field(default_factory=lambda: os.getenv("SHADOW_MODE", "true").lower() in ("true", "1", "yes"))
        # Production counting (design doc s.4): which cameras watch which count
        # points, as JSON mapping camera id -> [{"role": ..., "line": [x1, y1, x2, y2]}]
        # in normalised image coordinates. Empty (the default) disables production
        # counting entirely; parsed by worker.counting.production.parse_production_lines.
        production_lines_json: str = Field(default_factory=lambda: os.getenv("PRODUCTION_LINES_JSON", ""))
        production_window_sec: float = Field(default_factory=lambda: float(os.getenv("PRODUCTION_WINDOW_SEC", "3600.0")))
        # Governed self-learning (design doc s.6): queue uncertain and
        # spot-checked detections for operator review, parsed by
        # worker.learning. Off unless LEARNING_REVIEW_ENABLED is set.
        learning_review_enabled: bool = Field(default_factory=lambda: os.getenv("LEARNING_REVIEW_ENABLED", "false").lower() in ("true", "1", "yes"))
        learning_band_low: float = Field(default_factory=lambda: float(os.getenv("LEARNING_BAND_LOW", "0.35")))
        learning_band_high: float = Field(default_factory=lambda: float(os.getenv("LEARNING_BAND_HIGH", "0.65")))
        learning_class_bands_json: str = Field(default_factory=lambda: os.getenv("LEARNING_CLASS_BANDS_JSON", ""))
        learning_spot_check_rate: float = Field(default_factory=lambda: float(os.getenv("LEARNING_SPOT_CHECK_RATE", "0.01")))
        learning_dedupe_window_sec: float = Field(default_factory=lambda: float(os.getenv("LEARNING_DEDUPE_WINDOW_SEC", "300.0")))
        learning_spool_dir: str = Field(default_factory=lambda: os.getenv("LEARNING_SPOOL_DIR", ""))
        learning_spool_max_items: int = Field(default_factory=lambda: int(os.getenv("LEARNING_SPOOL_MAX_ITEMS", "2000")))
        # Governed person identity (PERSON_IDENTITY_AND_REPORTS): manual
        # enrollment only, face matching against the site's enrolled
        # registry (held in memory only), snapshot-level violation
        # attribution and dwell episodes, all in worker.persons. Off
        # unless PERSONS_ENABLED is set; dwell has its own switch.
        persons_enabled: bool = Field(default_factory=lambda: os.getenv("PERSONS_ENABLED", "false").lower() in ("true", "1", "yes"))
        persons_face_model_dir: str = Field(default_factory=lambda: os.getenv("PERSONS_FACE_MODEL_DIR", ""))
        persons_match_threshold: float = Field(default_factory=lambda: float(os.getenv("PERSONS_MATCH_THRESHOLD", "0.35")))
        persons_match_margin: float = Field(default_factory=lambda: float(os.getenv("PERSONS_MATCH_MARGIN", "0.05")))
        persons_min_face_px: int = Field(default_factory=lambda: int(os.getenv("PERSONS_MIN_FACE_PX", "48")))
        persons_min_det_score: float = Field(default_factory=lambda: float(os.getenv("PERSONS_MIN_DET_SCORE", "0.8")))
        persons_min_sharpness: float = Field(default_factory=lambda: float(os.getenv("PERSONS_MIN_SHARPNESS", "40.0")))
        persons_registry_poll_sec: float = Field(default_factory=lambda: float(os.getenv("PERSONS_REGISTRY_POLL_SEC", "60.0")))
        persons_track_poll_sec: float = Field(default_factory=lambda: float(os.getenv("PERSONS_TRACK_POLL_SEC", "15.0")))
        persons_spool_dir: str = Field(default_factory=lambda: os.getenv("PERSONS_SPOOL_DIR", ""))
        persons_spool_max_items: int = Field(default_factory=lambda: int(os.getenv("PERSONS_SPOOL_MAX_ITEMS", "2000")))
        persons_dwell_enabled: bool = Field(default_factory=lambda: os.getenv("PERSONS_DWELL_ENABLED", "false").lower() in ("true", "1", "yes"))
        persons_dwell_doors_json: str = Field(default_factory=lambda: os.getenv("PERSONS_DWELL_DOORS_JSON", ""))
        persons_dwell_max_open_sec: float = Field(default_factory=lambda: float(os.getenv("PERSONS_DWELL_MAX_OPEN_SEC", "14400.0")))
        # Role-based rules (ROLE_BASED_RULES): worker/management/custom
        # roles, matrix evaluation and unknown-person alerts, all in
        # worker.persons.roles / role_engine. Off by default; also
        # requires PERSONS_ENABLED (the registry it reads) and the
        # relayed site mode (off/shadow/enforce) before anything is
        # even counted; enforce emits only while the relay says so.
        role_rules_enabled: bool = Field(default_factory=lambda: os.getenv("ROLE_RULES_ENABLED", "false").lower() in ("true", "1", "yes"))
        role_shadow_post_sec: float = Field(default_factory=lambda: float(os.getenv("ROLE_SHADOW_POST_SEC", "60.0")))
        role_identify_max_attempts: int = Field(default_factory=lambda: int(os.getenv("ROLE_IDENTIFY_MAX_ATTEMPTS", "3")))
        role_episode_gap_sec: float = Field(default_factory=lambda: float(os.getenv("ROLE_EPISODE_GAP_SEC", "30.0")))
        role_unknown_merge_window_sec: float = Field(default_factory=lambda: float(os.getenv("ROLE_UNKNOWN_MERGE_WINDOW_SEC", "1800.0")))
        role_ppe_confirm_samples: int = Field(default_factory=lambda: int(os.getenv("ROLE_PPE_CONFIRM_SAMPLES", "3")))
        # Zone Engine v2 live adoption: the pipeline consumes the site's
        # floor plan (zones/doors/calibrations) from edged and evaluates
        # tracked people on the floor plane instead of the legacy
        # image-space polygon, per calibrated camera (worker.zones_sync
        # + worker.floor_zones). Off unless ZONES_V2_ENABLED is set;
        # with it off, no sync runs and no evaluator exists.
        zones_v2_enabled: bool = Field(default_factory=lambda: os.getenv("ZONES_V2_ENABLED", "false").lower() in ("true", "1", "yes"))
        zones_sync_poll_sec: float = Field(default_factory=lambda: float(os.getenv("ZONES_SYNC_POLL_SEC", "60.0")))
        # Edge-agent swarm + cross-camera dedup (design doc s.5): agents
        # append events to a shared store and the coordinator merges
        # identities, so the same carton or person seen by two cameras
        # counts once. Off unless SWARM_ENABLED is set; an empty topology
        # (SWARM_TOPOLOGY_JSON) also leaves it inert — see
        # worker.swarm.config.coordinator_from_config. SWARM_STORE_DIR
        # empty means the in-memory store (single-process deployments).
        swarm_enabled: bool = Field(default_factory=lambda: os.getenv("SWARM_ENABLED", "false").lower() in ("true", "1", "yes"))
        swarm_topology_json: str = Field(default_factory=lambda: os.getenv("SWARM_TOPOLOGY_JSON", ""))
        swarm_config_json: str = Field(default_factory=lambda: os.getenv("SWARM_CONFIG_JSON", ""))
        swarm_store_dir: str = Field(default_factory=lambda: os.getenv("SWARM_STORE_DIR", ""))
        # Drift watch (design doc s.6): per-camera confidence-distribution
        # monitoring in worker.learning.drift; a shifted camera is flagged
        # WITH its site (migration 00038) for recalibration. Off unless
        # LEARNING_DRIFT_ENABLED is set.
        learning_drift_enabled: bool = Field(default_factory=lambda: os.getenv("LEARNING_DRIFT_ENABLED", "false").lower() in ("true", "1", "yes"))
        learning_drift_mean_shift: float = Field(default_factory=lambda: float(os.getenv("LEARNING_DRIFT_MEAN_SHIFT", "0.15")))
        learning_drift_low_conf_shift: float = Field(default_factory=lambda: float(os.getenv("LEARNING_DRIFT_LOW_CONF_SHIFT", "0.20")))
        learning_drift_low_conf_threshold: float = Field(default_factory=lambda: float(os.getenv("LEARNING_DRIFT_LOW_CONF_THRESHOLD", "0.5")))
        learning_drift_baseline_samples: int = Field(default_factory=lambda: int(os.getenv("LEARNING_DRIFT_BASELINE_SAMPLES", "200")))
        learning_drift_window_samples: int = Field(default_factory=lambda: int(os.getenv("LEARNING_DRIFT_WINDOW_SAMPLES", "100")))
        learning_drift_cooldown_sec: float = Field(default_factory=lambda: float(os.getenv("LEARNING_DRIFT_COOLDOWN_SEC", "3600.0")))
except ImportError:
    class WorkerConfig:
        def __init__(
            self,
            site_id: str = None,
            worker_id: str = None,
            edged_grpc_target: str = None,
            shared_secret_token: str = None,
            snapshot_base_dir: str = None,
            sample_rate_fps: float = None,
            ppe_sample_rate_fps: float = None,
            heartbeat_interval_sec: float = None,
            coverage_lost_timeout_sec: float = None,
            ffmpeg_bin: str = None,
            cooldown_sec: float = None,
            confidence_threshold: float = None,
            model_path: str = None,
            ppe_model_path: str = None,
            shadow_mode: bool = None,
            production_lines_json: str = None,
            production_window_sec: float = None,
            learning_review_enabled: bool = None,
            learning_band_low: float = None,
            learning_band_high: float = None,
            learning_class_bands_json: str = None,
            learning_spot_check_rate: float = None,
            learning_dedupe_window_sec: float = None,
            learning_spool_dir: str = None,
            learning_spool_max_items: int = None,
            persons_enabled: bool = None,
            persons_face_model_dir: str = None,
            persons_match_threshold: float = None,
            persons_match_margin: float = None,
            persons_min_face_px: int = None,
            persons_min_det_score: float = None,
            persons_min_sharpness: float = None,
            persons_registry_poll_sec: float = None,
            persons_track_poll_sec: float = None,
            persons_spool_dir: str = None,
            persons_spool_max_items: int = None,
            persons_dwell_enabled: bool = None,
            persons_dwell_doors_json: str = None,
            persons_dwell_max_open_sec: float = None,
            role_rules_enabled: bool = None,
            role_shadow_post_sec: float = None,
            role_identify_max_attempts: int = None,
            role_episode_gap_sec: float = None,
            role_unknown_merge_window_sec: float = None,
            role_ppe_confirm_samples: int = None,
            zones_v2_enabled: bool = None,
            zones_sync_poll_sec: float = None,
            swarm_enabled: bool = None,
            swarm_topology_json: str = None,
            swarm_config_json: str = None,
            swarm_store_dir: str = None,
            learning_drift_enabled: bool = None,
            learning_drift_mean_shift: float = None,
            learning_drift_low_conf_shift: float = None,
            learning_drift_low_conf_threshold: float = None,
            learning_drift_baseline_samples: int = None,
            learning_drift_window_samples: int = None,
            learning_drift_cooldown_sec: float = None,
            **kwargs
        ):
            self.site_id = site_id if site_id is not None else os.getenv("SITE_ID", "")
            self.worker_id = worker_id if worker_id is not None else os.getenv("WORKER_ID") or "worker-" + socket.gethostname()
            self.edged_grpc_target = edged_grpc_target if edged_grpc_target is not None else os.getenv("EDGED_GRPC_TARGET", "127.0.0.1:50051")
            self.shared_secret_token = shared_secret_token if shared_secret_token is not None else _get_env_or_file(
                ["EDGE_SERVICE_TOKEN", "EDGED_WORKER_SHARED_TOKEN", "WORKER_TOKEN", "SHARED_SECRET_TOKEN"],
                ["EDGE_SERVICE_TOKEN_FILE", "EDGED_WORKER_SHARED_TOKEN_FILE", "WORKER_TOKEN_FILE", "SHARED_SECRET_TOKEN_FILE"],
                ""
            )
            self.snapshot_base_dir = snapshot_base_dir if snapshot_base_dir is not None else os.getenv("SNAPSHOT_BASE_DIR", str(Path(__file__).resolve().parents[2] / "data" / "snapshots"))
            self.sample_rate_fps = float(sample_rate_fps) if sample_rate_fps is not None else float(os.getenv("SAMPLE_RATE_FPS", "5.0"))
            self.ppe_sample_rate_fps = float(ppe_sample_rate_fps) if ppe_sample_rate_fps is not None else float(os.getenv("PPE_SAMPLE_RATE_FPS", "0.5"))
            self.heartbeat_interval_sec = float(heartbeat_interval_sec) if heartbeat_interval_sec is not None else float(os.getenv("HEARTBEAT_INTERVAL_SEC", "5.0"))
            self.coverage_lost_timeout_sec = float(coverage_lost_timeout_sec) if coverage_lost_timeout_sec is not None else float(os.getenv("COVERAGE_LOST_TIMEOUT_SEC", "15.0"))
            self.ffmpeg_bin = ffmpeg_bin if ffmpeg_bin is not None else os.getenv("FFMPEG_BIN", "ffmpeg")
            self.cooldown_sec = float(cooldown_sec) if cooldown_sec is not None else float(os.getenv("EVENT_COOLDOWN_SEC", "60.0"))
            self.clip_pre_roll_sec = float(os.getenv("CLIP_PRE_ROLL_SEC", "5.0"))
            self.clip_max_sec = float(os.getenv("CLIP_MAX_SEC", "90.0"))
            self.clip_fps = float(os.getenv("CLIP_FPS", "5.0"))
            self.clip_retention_days = float(os.getenv("CLIP_RETENTION_DAYS", "14"))
            self.confidence_threshold = float(confidence_threshold) if confidence_threshold is not None else float(os.getenv("CONFIDENCE_THRESHOLD", "0.50"))
            self.model_path = model_path if model_path is not None else os.getenv("MODEL_PATH") or os.getenv("ONNX_MODEL_PATH", "")
            self.ppe_model_path = ppe_model_path if ppe_model_path is not None else os.getenv("PPE_MODEL_PATH", "")
            if shadow_mode is not None:
                self.shadow_mode = shadow_mode
            else:
                self.shadow_mode = os.getenv("SHADOW_MODE", "true").lower() in ("true", "1", "yes")
            self.production_lines_json = production_lines_json if production_lines_json is not None else os.getenv("PRODUCTION_LINES_JSON", "")
            self.production_window_sec = float(production_window_sec) if production_window_sec is not None else float(os.getenv("PRODUCTION_WINDOW_SEC", "3600.0"))
            if learning_review_enabled is not None:
                self.learning_review_enabled = learning_review_enabled
            else:
                self.learning_review_enabled = os.getenv("LEARNING_REVIEW_ENABLED", "false").lower() in ("true", "1", "yes")
            self.learning_band_low = float(learning_band_low) if learning_band_low is not None else float(os.getenv("LEARNING_BAND_LOW", "0.35"))
            self.learning_band_high = float(learning_band_high) if learning_band_high is not None else float(os.getenv("LEARNING_BAND_HIGH", "0.65"))
            self.learning_class_bands_json = learning_class_bands_json if learning_class_bands_json is not None else os.getenv("LEARNING_CLASS_BANDS_JSON", "")
            self.learning_spot_check_rate = float(learning_spot_check_rate) if learning_spot_check_rate is not None else float(os.getenv("LEARNING_SPOT_CHECK_RATE", "0.01"))
            self.learning_dedupe_window_sec = float(learning_dedupe_window_sec) if learning_dedupe_window_sec is not None else float(os.getenv("LEARNING_DEDUPE_WINDOW_SEC", "300.0"))
            self.learning_spool_dir = learning_spool_dir if learning_spool_dir is not None else os.getenv("LEARNING_SPOOL_DIR", "")
            self.learning_spool_max_items = int(learning_spool_max_items) if learning_spool_max_items is not None else int(os.getenv("LEARNING_SPOOL_MAX_ITEMS", "2000"))
            if persons_enabled is not None:
                self.persons_enabled = persons_enabled
            else:
                self.persons_enabled = os.getenv("PERSONS_ENABLED", "false").lower() in ("true", "1", "yes")
            self.persons_face_model_dir = persons_face_model_dir if persons_face_model_dir is not None else os.getenv("PERSONS_FACE_MODEL_DIR", "")
            self.persons_match_threshold = float(persons_match_threshold) if persons_match_threshold is not None else float(os.getenv("PERSONS_MATCH_THRESHOLD", "0.35"))
            self.persons_match_margin = float(persons_match_margin) if persons_match_margin is not None else float(os.getenv("PERSONS_MATCH_MARGIN", "0.05"))
            self.persons_min_face_px = int(persons_min_face_px) if persons_min_face_px is not None else int(os.getenv("PERSONS_MIN_FACE_PX", "48"))
            self.persons_min_det_score = float(persons_min_det_score) if persons_min_det_score is not None else float(os.getenv("PERSONS_MIN_DET_SCORE", "0.8"))
            self.persons_min_sharpness = float(persons_min_sharpness) if persons_min_sharpness is not None else float(os.getenv("PERSONS_MIN_SHARPNESS", "40.0"))
            self.persons_registry_poll_sec = float(persons_registry_poll_sec) if persons_registry_poll_sec is not None else float(os.getenv("PERSONS_REGISTRY_POLL_SEC", "60.0"))
            self.persons_track_poll_sec = float(persons_track_poll_sec) if persons_track_poll_sec is not None else float(os.getenv("PERSONS_TRACK_POLL_SEC", "15.0"))
            self.persons_spool_dir = persons_spool_dir if persons_spool_dir is not None else os.getenv("PERSONS_SPOOL_DIR", "")
            self.persons_spool_max_items = int(persons_spool_max_items) if persons_spool_max_items is not None else int(os.getenv("PERSONS_SPOOL_MAX_ITEMS", "2000"))
            if persons_dwell_enabled is not None:
                self.persons_dwell_enabled = persons_dwell_enabled
            else:
                self.persons_dwell_enabled = os.getenv("PERSONS_DWELL_ENABLED", "false").lower() in ("true", "1", "yes")
            self.persons_dwell_doors_json = persons_dwell_doors_json if persons_dwell_doors_json is not None else os.getenv("PERSONS_DWELL_DOORS_JSON", "")
            self.persons_dwell_max_open_sec = float(persons_dwell_max_open_sec) if persons_dwell_max_open_sec is not None else float(os.getenv("PERSONS_DWELL_MAX_OPEN_SEC", "14400.0"))
            if role_rules_enabled is not None:
                self.role_rules_enabled = role_rules_enabled
            else:
                self.role_rules_enabled = os.getenv("ROLE_RULES_ENABLED", "false").lower() in ("true", "1", "yes")
            self.role_shadow_post_sec = float(role_shadow_post_sec) if role_shadow_post_sec is not None else float(os.getenv("ROLE_SHADOW_POST_SEC", "60.0"))
            self.role_identify_max_attempts = int(role_identify_max_attempts) if role_identify_max_attempts is not None else int(os.getenv("ROLE_IDENTIFY_MAX_ATTEMPTS", "3"))
            self.role_episode_gap_sec = float(role_episode_gap_sec) if role_episode_gap_sec is not None else float(os.getenv("ROLE_EPISODE_GAP_SEC", "30.0"))
            self.role_unknown_merge_window_sec = float(role_unknown_merge_window_sec) if role_unknown_merge_window_sec is not None else float(os.getenv("ROLE_UNKNOWN_MERGE_WINDOW_SEC", "1800.0"))
            self.role_ppe_confirm_samples = int(role_ppe_confirm_samples) if role_ppe_confirm_samples is not None else int(os.getenv("ROLE_PPE_CONFIRM_SAMPLES", "3"))
            if zones_v2_enabled is not None:
                self.zones_v2_enabled = zones_v2_enabled
            else:
                self.zones_v2_enabled = os.getenv("ZONES_V2_ENABLED", "false").lower() in ("true", "1", "yes")
            self.zones_sync_poll_sec = float(zones_sync_poll_sec) if zones_sync_poll_sec is not None else float(os.getenv("ZONES_SYNC_POLL_SEC", "60.0"))
            if swarm_enabled is not None:
                self.swarm_enabled = swarm_enabled
            else:
                self.swarm_enabled = os.getenv("SWARM_ENABLED", "false").lower() in ("true", "1", "yes")
            self.swarm_topology_json = swarm_topology_json if swarm_topology_json is not None else os.getenv("SWARM_TOPOLOGY_JSON", "")
            self.swarm_config_json = swarm_config_json if swarm_config_json is not None else os.getenv("SWARM_CONFIG_JSON", "")
            self.swarm_store_dir = swarm_store_dir if swarm_store_dir is not None else os.getenv("SWARM_STORE_DIR", "")
            if learning_drift_enabled is not None:
                self.learning_drift_enabled = learning_drift_enabled
            else:
                self.learning_drift_enabled = os.getenv("LEARNING_DRIFT_ENABLED", "false").lower() in ("true", "1", "yes")
            self.learning_drift_mean_shift = float(learning_drift_mean_shift) if learning_drift_mean_shift is not None else float(os.getenv("LEARNING_DRIFT_MEAN_SHIFT", "0.15"))
            self.learning_drift_low_conf_shift = float(learning_drift_low_conf_shift) if learning_drift_low_conf_shift is not None else float(os.getenv("LEARNING_DRIFT_LOW_CONF_SHIFT", "0.20"))
            self.learning_drift_low_conf_threshold = float(learning_drift_low_conf_threshold) if learning_drift_low_conf_threshold is not None else float(os.getenv("LEARNING_DRIFT_LOW_CONF_THRESHOLD", "0.5"))
            self.learning_drift_baseline_samples = int(learning_drift_baseline_samples) if learning_drift_baseline_samples is not None else int(os.getenv("LEARNING_DRIFT_BASELINE_SAMPLES", "200"))
            self.learning_drift_window_samples = int(learning_drift_window_samples) if learning_drift_window_samples is not None else int(os.getenv("LEARNING_DRIFT_WINDOW_SAMPLES", "100"))
            self.learning_drift_cooldown_sec = float(learning_drift_cooldown_sec) if learning_drift_cooldown_sec is not None else float(os.getenv("LEARNING_DRIFT_COOLDOWN_SEC", "3600.0"))

def scrub_credentials(text: str) -> str:
    """Masks plaintext RTSP credentials in error strings and logs per Anti-Failure Law 9 and ADR-012."""
    if not text:
        return text
    def _repl(match):
        prefix = match.group(1)
        cred = match.group(2)
        if ":" in cred:
            return f"{prefix}***:***@"
        return f"{prefix}***@"

    # The userinfo group is greedy up to the LAST '@' before the path: a
    # password may itself contain '@' (rtsp://user:p@ss@host/...), and a
    # group stopping at the first '@' would leave the password's tail —
    # everything after that first '@' — sitting in the log in plaintext.
    sanitized = re.sub(r'(rtsps?://)([^\s/]+)@', _repl, str(text))
    return re.sub(r'(rtsps?://[^\s?]+)\?[^\s]+', r'\1?REDACTED', sanitized)

def validate_rtsp_url(url: str) -> bool:
    """Enforces strict allowlist validation on RTSP URLs per Anti-Failure Law 9 and ADR-012."""
    if not url:
        return False
    pattern = re.compile(r'^rtsps?://[a-zA-Z0-9_\-\.:@]+(/[a-zA-Z0-9_\-\./~]*)?(\?[a-zA-Z0-9_\-\.&=]*)?$')
    return bool(pattern.match(url))
