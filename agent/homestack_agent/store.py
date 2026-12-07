"""Small JSON state file: SSH port assignments, activity times, schedules."""

from __future__ import annotations

import json
import os
import tempfile
import threading
from pathlib import Path
from typing import Any


class Store:
    def __init__(self, state_dir: Path):
        self.path = state_dir / "state.json"
        state_dir.mkdir(parents=True, exist_ok=True)
        os.chmod(state_dir, 0o700)
        self._lock = threading.RLock()
        self._data: dict[str, Any] = {"vms": {}, "schedules": {}}
        if self.path.exists():
            self._data.update(json.loads(self.path.read_text()))

    def _save(self) -> None:
        fd, tmp = tempfile.mkstemp(dir=self.path.parent, prefix=".state-")
        with os.fdopen(fd, "w") as f:
            json.dump(self._data, f, indent=2, sort_keys=True)
        os.chmod(tmp, 0o600)
        os.replace(tmp, self.path)

    # -- VM metadata -------------------------------------------------------
    def vm_meta(self, name: str) -> dict:
        with self._lock:
            return dict(self._data["vms"].get(name, {}))

    def set_vm_meta(self, name: str, **fields: Any) -> None:
        with self._lock:
            self._data["vms"].setdefault(name, {}).update(fields)
            self._save()

    def drop_vm(self, name: str) -> None:
        with self._lock:
            self._data["vms"].pop(name, None)
            self._save()

    def used_ports(self) -> set[int]:
        with self._lock:
            return {int(m["ssh_port"]) for m in self._data["vms"].values() if "ssh_port" in m}

    # -- schedules ---------------------------------------------------------
    def schedules(self) -> dict[str, dict]:
        with self._lock:
            return json.loads(json.dumps(self._data["schedules"]))

    def put_schedule(self, sid: str, sched: dict) -> None:
        with self._lock:
            self._data["schedules"][sid] = sched
            self._save()

    def delete_schedule(self, sid: str) -> bool:
        with self._lock:
            found = self._data["schedules"].pop(sid, None) is not None
            if found:
                self._save()
            return found
