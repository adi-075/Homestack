"""Background loop: runs scheduled actions and stops idle VMs."""

from __future__ import annotations

import logging
import threading
import time
from datetime import datetime, timedelta, timezone
from zoneinfo import ZoneInfo

from .service import Service, ServiceError

log = logging.getLogger("homestack.scheduler")

# If the host Mac was asleep, run a missed daily schedule only if we are
# still within this window. Avoids surprise VM creation hours later.
GRACE = timedelta(minutes=15)


def next_due(sched: dict, now: datetime) -> datetime | None:
    """Return the occurrence that should fire now, or None."""
    when = sched["when"]
    last_run = sched.get("last_run")
    last = datetime.fromtimestamp(last_run, tz=timezone.utc) if last_run else None

    if when["type"] == "once":
        at = datetime.fromisoformat(when["at"])
        if at.tzinfo is None:
            at = at.replace(tzinfo=timezone.utc)
        if last is None and now >= at:
            return at
        return None

    if when["type"] == "daily":
        tz = ZoneInfo(when.get("tz") or "UTC")
        local_now = now.astimezone(tz)
        hh, mm = (int(x) for x in when["time"].split(":"))
        occ = local_now.replace(hour=hh, minute=mm, second=0, microsecond=0)
        days = when.get("days") or list(range(7))  # 0 = Monday
        if occ.weekday() not in days:
            return None
        if local_now < occ or local_now - occ > GRACE:
            return None
        if last is not None and last >= occ:
            return None
        return occ
    return None


def run_schedule(service: Service, sched: dict) -> None:
    action, vm = sched["action"], sched["vm"]
    try:
        if action == "create":
            spec = sched["spec"]
            service.create_vm(vm, spec["cpus"], spec["memory_gib"], spec["disk_gib"], source=f"schedule:{sched['id']}",
                              kind=spec.get("kind", "server"), engine=spec.get("engine"),
                              distro=spec.get("distro", "ubuntu"), desktop=spec.get("desktop", "xfce"),
                              hostname=spec.get("hostname", ""))
        elif action == "start":
            service.start_vm(vm, source=f"schedule:{sched['id']}")
        elif action == "stop":
            service.stop_vm(vm, source=f"schedule:{sched['id']}")
        elif action == "delete":
            service.delete_vm(vm, source=f"schedule:{sched['id']}")
        elif action == "snapshot":
            # Backups: keeps the newest snapshots (limits.max_snapshots), dropping old automatic ones.
            service.snapshot_vm(vm, label="Scheduled backup", source=f"schedule:{sched['id']}", auto=True)
        elif action == "update":
            # Patch window: install updates and restart if the update needs it.
            if vm == "all":
                service.update_all(source=f"schedule:{sched['id']}", reboot=True)
            else:
                service.update_vm(vm, source=f"schedule:{sched['id']}", reboot=True)
    except ServiceError as e:
        log.warning("schedule %s (%s %s) skipped: %s", sched["id"], action, vm, e)


def tick(service: Service, now: datetime | None = None) -> list[str]:
    now = now or datetime.now(timezone.utc)
    fired = []
    for sid, sched in service.store.schedules().items():
        if not sched.get("enabled", True):
            continue
        occ = next_due(sched, now)
        if occ is None:
            continue
        sched["last_run"] = occ.timestamp()
        if sched["when"]["type"] == "once":
            sched["enabled"] = False
        service.store.put_schedule(sid, sched)
        run_schedule(service, sched)
        fired.append(sid)
    return fired


class Scheduler(threading.Thread):
    def __init__(self, service: Service, interval: int = 30):
        super().__init__(daemon=True, name="hs-scheduler")
        self.service = service
        self.interval = interval
        self._stop = threading.Event()
        self._last_idle_check = 0.0

    def run(self) -> None:
        while not self._stop.is_set():
            try:
                tick(self.service)
                if time.time() - self._last_idle_check >= 60:
                    self._last_idle_check = time.time()
                    self.service.sample_usage()
                    stopped = self.service.check_idle()
                    if stopped:
                        log.info("idle auto-stop: %s", ", ".join(stopped))
                    victim = self.service.relieve_pressure()
                    if victim:
                        log.warning("memory pressure: stopped least recently used VM %s", victim)
            except Exception:  # noqa: BLE001 - never let the loop die
                log.exception("scheduler tick failed")
            self._stop.wait(self.interval)

    def stop(self) -> None:
        self._stop.set()
