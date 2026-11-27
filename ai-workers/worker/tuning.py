"""Detector thresholds that a site may need to tune, read from the environment.

Each value has a documented default that was chosen for a typical fixed camera. Nothing is
learned from data, so these are starting points to confirm in the real trial. Set
SHAWAF_<NAME> (for example SHAWAF_FALL_DOWN_SEC=4) to change one without editing code.
"""
import os


def tunable(name: str, default: float) -> float:
    raw = os.getenv("SHAWAF_" + name.upper(), "").strip()
    if not raw:
        return default
    try:
        v = float(raw)
    except ValueError:
        return default
    return v if v > 0 else default
