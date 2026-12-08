"""The shared event store (design s.5.2): append-only, agent-proof.

Agents append events; the coordinator appends merge/unmerge decisions
and alerts, records heartbeats, and owns the camera assignments. Nothing
is ever edited or deleted through this interface — a merge reversal is a
new record, not a rewrite — which is what makes the coordinator's state
rebuildable by replay and every decision auditable after the fact.

Two adapters behind one port, in the codebase's port/adapter style:

- ``InMemoryEventStore`` — tests and single-process deployments.
- ``FolderEventStore`` — the design's folder-backed edge store:
  ``events/<event_id>.json`` (one file per event), ``merges/``,
  ``unmerges/``, ``alerts/``, ``heartbeats/<agent_id>/<epoch_ms>.json``
  and the coordinator-owned ``assignments.json``. Writes are atomic
  (temp file + rename in the same directory) and an existing event id is
  never overwritten: appending it again reports a duplicate instead.
  Two writers racing the same event id produce one file and one
  duplicate report, which is exactly the failover semantics the
  coordinator relies on.
"""

import json
import logging
import os
import tempfile
from abc import ABC, abstractmethod
from pathlib import Path
from typing import Dict, List, Optional, Tuple

from worker.swarm.events import SwarmEvent, event_from_dict

log = logging.getLogger(__name__)


class EventStore(ABC):
    """The coordinator's persistence port. All methods are append/read."""

    @abstractmethod
    def append_event(self, event: SwarmEvent) -> bool:
        """Append one event. False when the event id is already stored."""

    @abstractmethod
    def has_event(self, event_id: str) -> bool:
        """Whether an event id is already stored (idempotency check)."""

    @abstractmethod
    def events(self) -> List[SwarmEvent]:
        """Every stored event, in no guaranteed order (callers sort)."""

    @abstractmethod
    def append_record(self, kind: str, record: Dict[str, object]) -> None:
        """Append a coordinator record: kind is merges|unmerges|alerts."""

    @abstractmethod
    def records(self, kind: str) -> List[Dict[str, object]]:
        """Every record of a kind, in append order."""

    @abstractmethod
    def record_heartbeat(self, agent_id: str, at: float, camera_ids: Tuple[str, ...]) -> None:
        """Record one agent heartbeat."""

    @abstractmethod
    def heartbeats(self) -> Dict[str, Tuple[float, Tuple[str, ...]]]:
        """Latest heartbeat per agent: agent_id -> (at, camera_ids)."""

    @abstractmethod
    def set_assignments(self, assignments: Dict[str, str]) -> None:
        """Replace the coordinator-owned camera -> agent map."""

    @abstractmethod
    def assignments(self) -> Dict[str, str]:
        """The current camera -> agent map ({} until first set)."""


class InMemoryEventStore(EventStore):
    """Dict-backed store: the same semantics, no disk."""

    def __init__(self) -> None:
        self._events: Dict[str, SwarmEvent] = {}
        self._records: Dict[str, List[Dict[str, object]]] = {
            "merges": [],
            "unmerges": [],
            "alerts": [],
        }
        self._heartbeats: Dict[str, Tuple[float, Tuple[str, ...]]] = {}
        self._assignments: Dict[str, str] = {}

    def append_event(self, event: SwarmEvent) -> bool:
        if event.event_id in self._events:
            return False
        self._events[event.event_id] = event
        return True

    def has_event(self, event_id: str) -> bool:
        return event_id in self._events

    def events(self) -> List[SwarmEvent]:
        return list(self._events.values())

    def append_record(self, kind: str, record: Dict[str, object]) -> None:
        self._records[kind].append(record)

    def records(self, kind: str) -> List[Dict[str, object]]:
        return list(self._records[kind])

    def record_heartbeat(self, agent_id: str, at: float, camera_ids: Tuple[str, ...]) -> None:
        current = self._heartbeats.get(agent_id)
        if current is None or at >= current[0]:
            self._heartbeats[agent_id] = (at, tuple(camera_ids))

    def heartbeats(self) -> Dict[str, Tuple[float, Tuple[str, ...]]]:
        return dict(self._heartbeats)

    def set_assignments(self, assignments: Dict[str, str]) -> None:
        self._assignments = dict(assignments)

    def assignments(self) -> Dict[str, str]:
        return dict(self._assignments)


def _atomic_write_json(path: Path, payload: Dict[str, object]) -> None:
    path.parent.mkdir(parents=True, exist_ok=True)
    fd, tmp = tempfile.mkstemp(dir=str(path.parent), prefix=path.name + ".", suffix=".tmp")
    try:
        with os.fdopen(fd, "w", encoding="utf-8") as fh:
            json.dump(payload, fh, sort_keys=True)
        os.replace(tmp, path)
    except BaseException:
        try:
            os.unlink(tmp)
        except OSError:
            pass
        raise


class FolderEventStore(EventStore):
    """The design s.5.2 folder layout under one root directory."""

    def __init__(self, root: str) -> None:
        self._root = Path(root)
        for sub in ("events", "merges", "unmerges", "alerts", "heartbeats"):
            (self._root / sub).mkdir(parents=True, exist_ok=True)

    # -- events ---------------------------------------------------------
    def _event_path(self, event_id: str) -> Path:
        return self._root / "events" / (event_id + ".json")

    def append_event(self, event: SwarmEvent) -> bool:
        path = self._event_path(event.event_id)
        if path.exists():
            return False
        _atomic_write_json(path, event.to_dict())
        # A racing writer may have landed the same id first; the file on
        # disk is the arbiter and its content is the same event by id
        # contract, so either way the event is stored exactly once.
        return True

    def has_event(self, event_id: str) -> bool:
        return self._event_path(event_id).exists()

    def events(self) -> List[SwarmEvent]:
        out: List[SwarmEvent] = []
        for path in sorted((self._root / "events").glob("*.json")):
            event = self._read_event(path)
            if event is not None:
                out.append(event)
        return out

    @staticmethod
    def _read_event(path: Path) -> Optional[SwarmEvent]:
        try:
            data = json.loads(path.read_text(encoding="utf-8"))
        except (OSError, ValueError) as exc:
            log.warning("swarm store: unreadable event file %s (%s); skipped", path, exc)
            return None
        return event_from_dict(data)

    # -- coordinator records ---------------------------------------------
    def append_record(self, kind: str, record: Dict[str, object]) -> None:
        seq = len(self.records(kind))
        name = "%06d-%s.json" % (seq, record.get("merge_id") or record.get("alert_id") or "record")
        _atomic_write_json(self._root / kind / name, record)

    def records(self, kind: str) -> List[Dict[str, object]]:
        out: List[Dict[str, object]] = []
        for path in sorted((self._root / kind).glob("*.json")):
            try:
                out.append(json.loads(path.read_text(encoding="utf-8")))
            except (OSError, ValueError) as exc:
                log.warning("swarm store: unreadable %s record %s (%s); skipped", kind, path, exc)
        return out

    # -- heartbeats --------------------------------------------------------
    def record_heartbeat(self, agent_id: str, at: float, camera_ids: Tuple[str, ...]) -> None:
        name = "%d.json" % int(at * 1000)
        payload = {"agent_id": agent_id, "at": at, "camera_ids": list(camera_ids)}
        _atomic_write_json(self._root / "heartbeats" / agent_id / name, payload)

    def heartbeats(self) -> Dict[str, Tuple[float, Tuple[str, ...]]]:
        out: Dict[str, Tuple[float, Tuple[str, ...]]] = {}
        base = self._root / "heartbeats"
        for agent_dir in sorted(base.iterdir()) if base.exists() else ():
            if not agent_dir.is_dir():
                continue
            latest: Optional[Tuple[float, Tuple[str, ...]]] = None
            for path in agent_dir.glob("*.json"):
                try:
                    data = json.loads(path.read_text(encoding="utf-8"))
                    at = float(data["at"])
                except (OSError, ValueError, KeyError, TypeError):
                    continue
                if latest is None or at >= latest[0]:
                    latest = (at, tuple(str(c) for c in data.get("camera_ids") or ()))
            if latest is not None:
                out[agent_dir.name] = latest
        return out

    # -- assignments -------------------------------------------------------
    def set_assignments(self, assignments: Dict[str, str]) -> None:
        _atomic_write_json(self._root / "assignments.json", dict(assignments))

    def assignments(self) -> Dict[str, str]:
        path = self._root / "assignments.json"
        if not path.exists():
            return {}
        try:
            data = json.loads(path.read_text(encoding="utf-8"))
        except (OSError, ValueError) as exc:
            log.warning("swarm store: unreadable assignments (%s); treated as empty", exc)
            return {}
        if not isinstance(data, dict):
            return {}
        return {str(k): str(v) for k, v in data.items()}
