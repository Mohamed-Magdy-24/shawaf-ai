"""Ids that become filesystem path segments must stay a single segment.

Site ids reach the worker from the first authenticated control request and
camera ids from control payloads and camera records; neither is otherwise
constrained to a safe alphabet. Interpolated verbatim into an evidence
path, an id containing a separator or ``..`` would write snapshots and
clips outside the evidence base directory, so path builders reject such
ids and path consumers verify containment before writing.
"""
import os


def require_path_id(value: str, what: str = "id") -> str:
    """Return ``value`` when it is a single safe path segment, else raise."""
    if not value or "/" in value or "\\" in value or ".." in value:
        raise ValueError(f"{what} must be a single path segment, got {value!r}")
    return value


def contained_path(base_dir: str, rel_path: str) -> str:
    """``base_dir / rel_path`` as an absolute path, guaranteed to stay
    inside ``base_dir``; raises ValueError when it would escape."""
    base = os.path.abspath(base_dir)
    full = os.path.normpath(os.path.join(base, rel_path))
    if os.path.commonpath([base, full]) != base:
        raise ValueError(f"path {rel_path!r} escapes its base directory")
    return full
