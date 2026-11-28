"""Loads a pipeline config: YAML, optional `include:` of a base file, ${VAR} filled from the environment."""
import os
import re
from typing import Any, Dict

import yaml

_VAR = re.compile(r"\$\{([A-Z_][A-Z0-9_]*)\}")


def _expand(value: Any) -> Any:
    if isinstance(value, str):
        def sub(m):
            name = m.group(1)
            if name not in os.environ:
                raise KeyError(f"environment variable {name} is not set (needed by the config)")
            return os.environ[name]
        return _VAR.sub(sub, value)
    if isinstance(value, dict):
        return {k: _expand(v) for k, v in value.items()}
    if isinstance(value, list):
        return [_expand(v) for v in value]
    return value


def _merge(base: Dict, over: Dict) -> Dict:
    out = dict(base)
    for k, v in over.items():
        out[k] = _merge(out[k], v) if isinstance(v, dict) and isinstance(out.get(k), dict) else v
    return out


def load_config(path: str) -> Dict:
    with open(path, encoding="utf-8") as f:
        raw = yaml.safe_load(f)
    inc = raw.pop("include", None)
    if inc:
        raw = _merge(load_raw(os.path.join(os.path.dirname(path), inc)), raw)
    cfg = _expand(raw)
    validate(cfg)
    return cfg


def load_raw(path: str) -> Dict:
    with open(path, encoding="utf-8") as f:
        raw = yaml.safe_load(f)
    inc = raw.pop("include", None)
    return _merge(load_raw(os.path.join(os.path.dirname(path), inc)), raw) if inc else raw


def validate(cfg: Dict) -> None:
    classes = cfg["classes"]
    if len(set(classes)) != len(classes):
        raise ValueError("duplicate class names in config")
    for name, src in cfg["sources"].items():
        unknown = set(src.get("class_map", {}).values()) - set(classes)
        if unknown:
            raise ValueError(f"source {name} maps to classes that do not exist: {sorted(unknown)}")
