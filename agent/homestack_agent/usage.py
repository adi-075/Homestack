"""Cheap, bounded usage tracking.

Each running VM gets:
- a fixed-size ring buffer of recent CPU samples (O(1) insert, bounded memory),
- an exponentially weighted moving average (EWMA) of CPU and memory, which
  smooths spikes so one busy second doesn't count as "in use" and one quiet
  minute doesn't count as "idle".

Idle = nobody logged in AND smoothed CPU below a threshold. That way a VM
running a long build with nobody watching is NOT stopped.
"""

from __future__ import annotations

import subprocess
import threading
from collections import deque
from dataclasses import dataclass, field


class Ring:
    """Fixed-size history. Old samples fall off the front."""

    def __init__(self, size: int):
        self._d: deque[float] = deque(maxlen=size)

    def push(self, v: float) -> None:
        self._d.append(v)

    def values(self) -> list[float]:
        return list(self._d)


class EWMA:
    def __init__(self, alpha: float):
        self.alpha = alpha
        self.value: float | None = None

    def update(self, x: float) -> float:
        self.value = x if self.value is None else self.alpha * x + (1 - self.alpha) * self.value
        return self.value


@dataclass
class Sample:
    cpu_busy: int  # jiffies spent busy since boot
    cpu_total: int  # all jiffies since boot
    mem_total_kib: int
    mem_avail_kib: int
    sessions: int


def parse_sample(text: str) -> Sample | None:
    """Parses: first line of /proc/stat, MemTotal/MemAvailable, session count."""
    busy = total = mem_total = mem_avail = 0
    sessions = 0
    try:
        for line in text.splitlines():
            parts = line.split()
            if not parts:
                continue
            if parts[0] == "cpu":
                nums = [int(x) for x in parts[1:]]
                idle = nums[3] + (nums[4] if len(nums) > 4 else 0)  # idle + iowait
                total = sum(nums[:8])  # user..steal (guest time is already in user)
                busy = total - idle
            elif parts[0] == "MemTotal:":
                mem_total = int(parts[1])
            elif parts[0] == "MemAvailable:":
                mem_avail = int(parts[1])
            elif parts[0].isdigit() and len(parts) == 1:
                sessions = int(parts[0])
    except (ValueError, IndexError):
        return None
    if total == 0:
        return None
    return Sample(busy, total, mem_total, mem_avail, sessions)


@dataclass
class VMUsage:
    history: Ring = field(default_factory=lambda: Ring(60))
    cpu_ewma: EWMA = field(default_factory=lambda: EWMA(0.3))
    mem_ewma: EWMA = field(default_factory=lambda: EWMA(0.3))
    last: Sample | None = None
    cpu_pct: float | None = None
    mem_used_gib: float | None = None
    sessions: int = 0

    def add(self, s: Sample) -> None:
        if self.last is not None and s.cpu_total > self.last.cpu_total:
            pct = 100.0 * (s.cpu_busy - self.last.cpu_busy) / (s.cpu_total - self.last.cpu_total)
            pct = max(0.0, min(100.0, pct))
            self.cpu_pct = round(pct, 1)
            self.history.push(self.cpu_pct)
            self.cpu_ewma.update(pct)
        if s.mem_total_kib:
            used = (s.mem_total_kib - s.mem_avail_kib) / (1024 * 1024)
            self.mem_used_gib = round(used, 2)
            self.mem_ewma.update(used)
        self.sessions = s.sessions
        self.last = s

    def to_dict(self) -> dict:
        return {
            "cpu_pct": self.cpu_pct,
            "cpu_avg": round(self.cpu_ewma.value, 1) if self.cpu_ewma.value is not None else None,
            "mem_used_gib": self.mem_used_gib,
            "sessions": self.sessions,
            "history": self.history.values(),
        }


class UsageTracker:
    def __init__(self):
        self._vms: dict[str, VMUsage] = {}
        self._lock = threading.Lock()

    def add(self, name: str, s: Sample) -> VMUsage:
        with self._lock:
            u = self._vms.setdefault(name, VMUsage())
            u.add(s)
            return u

    def get(self, name: str) -> VMUsage | None:
        with self._lock:
            return self._vms.get(name)

    def forget(self, name: str) -> None:
        with self._lock:
            self._vms.pop(name, None)

    def reset(self, name: str) -> None:
        """After a stop/start, old counters no longer apply."""
        with self._lock:
            if name in self._vms:
                self._vms[name].last = None


def host_memory_pressure() -> int | None:
    """macOS memory pressure: 1 = normal, 2 = warning, 4 = critical. None if unknown."""
    try:
        out = subprocess.run(
            ["/usr/sbin/sysctl", "-n", "kern.memorystatus_vm_pressure_level"],
            capture_output=True, text=True, timeout=5, check=False,
        ).stdout.strip()
        return int(out)
    except (OSError, ValueError, subprocess.TimeoutExpired):
        return None
