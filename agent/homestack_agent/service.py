"""Business rules: limits, port pool, per-VM locks, background jobs, audit log."""

from __future__ import annotations

import logging
import threading
import time
import uuid
from concurrent.futures import ThreadPoolExecutor
from dataclasses import dataclass, field

import secrets
import shutil
import string

from .config import Config
from .distros import DEFAULT_DISTRO, DISTROS, catalog
from .lima import Lima, LimaError, VMInfo, engine_available
from .store import Store
from .usage import UsageTracker, host_memory_pressure, parse_sample
from .validation import valid_name

log = logging.getLogger("homestack.service")
audit = logging.getLogger("homestack.audit")


class ServiceError(Exception):
    def __init__(self, message: str, status: int = 400):
        super().__init__(message)
        self.status = status


@dataclass
class Job:
    id: str
    action: str
    vm: str
    state: str = "queued"  # queued, running, done, failed
    error: str | None = None
    created: float = field(default_factory=time.time)
    finished: float | None = None

    def to_dict(self) -> dict:
        return self.__dict__.copy()


class Service:
    def __init__(self, cfg: Config, lima: Lima | None = None, store: Store | None = None):
        self.cfg = cfg
        self.lima = lima or Lima(cfg)
        self.store = store or Store(cfg.state_dir)
        self._pool = ThreadPoolExecutor(max_workers=2, thread_name_prefix="hs-job")
        self._jobs: dict[str, Job] = {}
        self._jobs_lock = threading.Lock()
        self._vm_locks: dict[str, threading.Lock] = {}
        self._vm_locks_lock = threading.Lock()
        self._create_lock = threading.Lock()
        self.usage = UsageTracker()
        self._pressure_hits = 0

    # -- helpers -----------------------------------------------------------
    def _vm_lock(self, name: str) -> threading.Lock:
        with self._vm_locks_lock:
            return self._vm_locks.setdefault(name, threading.Lock())

    def _submit(self, action: str, vm: str, fn, source: str) -> Job:
        job = Job(id=uuid.uuid4().hex[:12], action=action, vm=vm)
        with self._jobs_lock:
            self._jobs[job.id] = job
            # Keep memory bounded.
            if len(self._jobs) > 200:
                for old in sorted(self._jobs.values(), key=lambda j: j.created)[:50]:
                    self._jobs.pop(old.id, None)

        def run():
            lock = self._vm_lock(vm)
            with lock:
                job.state = "running"
                try:
                    fn()
                    job.state = "done"
                    audit.info("%s %s ok (source=%s job=%s)", action, vm, source, job.id)
                except Exception as e:  # noqa: BLE001 - report every failure to the client
                    job.state = "failed"
                    job.error = str(e)
                    audit.warning("%s %s FAILED (source=%s job=%s): %s", action, vm, source, job.id, e)
                finally:
                    job.finished = time.time()

        self._pool.submit(run)
        return job

    def job(self, job_id: str) -> Job | None:
        with self._jobs_lock:
            return self._jobs.get(job_id)

    def jobs(self) -> list[Job]:
        with self._jobs_lock:
            return sorted(self._jobs.values(), key=lambda j: j.created, reverse=True)[:50]

    def _require(self, name: str) -> VMInfo:
        if not valid_name(name):
            raise ServiceError("Invalid VM name.", 400)
        vm = self.lima.get(name)
        if vm is None:
            raise ServiceError(f"No VM named '{name}'.", 404)
        return vm

    def _running_memory(self, exclude: str | None = None) -> float:
        return sum(v.memory_gib for v in self.lima.list() if v.status == "Running" and v.name != exclude)

    # -- public API --------------------------------------------------------
    def list_vms(self) -> list[dict]:
        out = []
        for v in self.lima.list():
            d = v.to_dict()
            meta = self.store.vm_meta(v.name)
            d["managed"] = bool(meta)
            d["last_active"] = meta.get("last_active")
            d["keep_awake"] = bool(meta.get("keep_awake", False))
            d["kind"] = meta.get("kind", "server")
            d["distro"] = meta.get("distro", DEFAULT_DISTRO if meta else "")
            d["needs_reboot"] = bool(meta.get("needs_reboot", False))
            d["last_update"] = meta.get("last_update")
            d["engine"] = v.vm_type or meta.get("engine", "")
            d["ssh_user"] = self.cfg.vm_user
            u = self.usage.get(v.name)
            d["usage"] = u.to_dict() if (u and v.status == "Running") else None
            out.append(d)
        return out

    def engines(self) -> list[str]:
        return [e for e in self.cfg.engines if engine_available(e)]

    def check_create(self, name: str, cpus: int, memory_gib: float, disk_gib: int,
                     kind: str = "server", engine: str | None = None, distro: str = DEFAULT_DISTRO) -> None:
        lim = self.cfg.limits
        if distro not in DISTROS or distro not in self.cfg.distros:
            raise ServiceError(f"Distro '{distro}' isn't available. Choose from: {', '.join(self.cfg.distros)}.")
        if kind == "desktop" and not DISTROS[distro].desktop:
            raise ServiceError(f"{DISTROS[distro].name} is server-only in Homestack. "
                               "Desktops work with Ubuntu, Debian, Fedora and Arch.")
        if not valid_name(name):
            raise ServiceError("Name must be lowercase letters, numbers and dashes (max 32).")
        if kind not in ("server", "desktop"):
            raise ServiceError("Kind must be 'server' or 'desktop'.")
        engine = engine or self.cfg.vm_type
        if engine not in self.cfg.engines:
            raise ServiceError(f"Engine '{engine}' is turned off in the agent config.")
        if not engine_available(engine):
            raise ServiceError("QEMU isn't installed on the host Mac (brew install qemu)." if engine == "qemu"
                               else "Apple Virtualization isn't available on this Mac.")
        if not (1 <= cpus <= lim.max_cpus):
            raise ServiceError(f"CPUs must be 1-{lim.max_cpus}.")
        if not (lim.min_memory_gib <= memory_gib <= lim.max_memory_gib):
            raise ServiceError(f"Memory must be {lim.min_memory_gib}-{lim.max_memory_gib} GiB.")
        if (memory_gib * 2) != int(memory_gib * 2):
            raise ServiceError("Memory must be in 0.5 GiB steps.")
        if not (lim.min_disk_gib <= disk_gib <= lim.max_disk_gib):
            raise ServiceError(f"Disk must be {lim.min_disk_gib}-{lim.max_disk_gib} GiB.")
        if kind == "desktop":
            if memory_gib < lim.desktop_min_memory_gib:
                raise ServiceError(f"Desktop VMs need at least {lim.desktop_min_memory_gib} GiB of memory.")
            if disk_gib < lim.desktop_min_disk_gib:
                raise ServiceError(f"Desktop VMs need at least {lim.desktop_min_disk_gib} GiB of disk.")

    def _check_disk_room(self, disk_gib: int) -> None:
        lim = self.cfg.limits
        claimed = sum(v.disk_gib for v in self.lima.list())
        if claimed + disk_gib > lim.total_disk_gib:
            raise ServiceError(
                f"Disk budget: VMs already claim {claimed:.0f} GiB of {lim.total_disk_gib}. Delete a VM or pick less.", 409)
        free = shutil.disk_usage(self.cfg.state_dir).free / 1024**3
        if free < lim.min_free_disk_gib + 2:
            raise ServiceError(f"The host Mac only has {free:.0f} GiB free. Keeping {lim.min_free_disk_gib} GiB "
                               "free protects macOS.", 409)

    def _check_pressure(self) -> None:
        level = host_memory_pressure()
        if level is not None and level >= 4:
            raise ServiceError("macOS on the host Mac is critically low on memory. Stop a VM first.", 409)

    def create_vm(self, name: str, cpus: int, memory_gib: float, disk_gib: int, source: str = "api",
                  kind: str = "server", engine: str | None = None, distro: str = DEFAULT_DISTRO) -> Job:
        engine = engine or self.cfg.vm_type
        self.check_create(name, cpus, memory_gib, disk_gib, kind, engine, distro)
        self._check_pressure()
        with self._create_lock:
            existing = self.lima.list()
            if any(v.name == name for v in existing):
                raise ServiceError(f"A VM named '{name}' already exists.", 409)
            if len(existing) >= self.cfg.limits.max_vms:
                raise ServiceError(f"VM limit reached ({self.cfg.limits.max_vms}).", 409)
            if self._running_memory() + memory_gib > self.cfg.limits.total_memory_gib:
                raise ServiceError(
                    f"Not enough memory budget: running VMs plus this one would exceed "
                    f"{self.cfg.limits.total_memory_gib} GiB. Stop a VM first.",
                    409,
                )
            free = [p for p in self.cfg.ssh_ports() if p not in self.store.used_ports()]
            if not free:
                raise ServiceError("No free SSH ports left in the pool.", 409)
            self._check_disk_room(disk_gib)
            port = free[0]
            vnc_password = ""
            if kind == "desktop":
                alphabet = string.ascii_letters + string.digits
                vnc_password = "".join(secrets.choice(alphabet) for _ in range(8))  # VNC allows 8 chars max
            # Reserve the port before the slow work starts.
            self.store.set_vm_meta(name, ssh_port=port, created=time.time(), last_active=time.time(),
                                   kind=kind, engine=engine, vnc_password=vnc_password, distro=distro)

        def work():
            try:
                self.lima.create(name, cpus, memory_gib, disk_gib, port, engine, DISTROS[distro].template)
                self.lima.start(name)
                self.lima.bootstrap(name, desktop=(kind == "desktop"), vnc_password=vnc_password)
            except LimaError:
                # Clean up half-made VMs so the name and port are free again.
                try:
                    self.lima.delete(name)
                except LimaError:
                    pass
                self.store.drop_vm(name)
                raise
            self.store.set_vm_meta(name, last_active=time.time())

        return self._submit("create", name, work, source)

    def start_vm(self, name: str, source: str = "api") -> Job:
        vm = self._require(name)
        if self._running_memory(exclude=name) + vm.memory_gib > self.cfg.limits.total_memory_gib:
            raise ServiceError("Starting this VM would go over the total memory budget. Stop another VM first.", 409)
        self._check_pressure()

        def work():
            self.lima.start(name)
            self.usage.reset(name)
            self.store.set_vm_meta(name, last_active=time.time())

        return self._submit("start", name, work, source)

    def stop_vm(self, name: str, source: str = "api") -> Job:
        self._require(name)

        def work():
            self.lima.stop(name)
            self.usage.reset(name)

        return self._submit("stop", name, work, source)

    def update_vm(self, name: str, source: str = "api", reboot: bool = False) -> Job:
        """Install all updates inside the VM (patching). Optionally restart if needed."""
        vm = self._require(name)
        if vm.status != "Running":
            raise ServiceError(f"Start '{name}' first; updates run inside the VM.", 409)

        def work():
            needs = self.lima.update(name)
            if needs and reboot:
                self.lima.restart(name)
                self.usage.reset(name)
                needs = False
            self.store.set_vm_meta(name, last_update=time.time(), needs_reboot=needs)

        return self._submit("update", name, work, source)

    def update_all(self, source: str = "api", reboot: bool = False) -> list[Job]:
        return [self.update_vm(v.name, source, reboot) for v in self.lima.list()
                if v.status == "Running" and self.store.vm_meta(v.name)]

    def delete_vm(self, name: str, source: str = "api") -> Job:
        self._require(name)

        def work():
            self.lima.delete(name)
            self.store.drop_vm(name)
            self.usage.forget(name)

        return self._submit("delete", name, work, source)

    def ssh_info(self, name: str) -> dict:
        vm = self._require(name)
        return {
            "name": vm.name,
            "host": "127.0.0.1",
            "port": vm.ssh_port,
            "user": self.cfg.vm_user,
            "host_alias": f"hs-{vm.name}",
        }

    def limits(self) -> dict:
        lim = self.cfg.limits
        return {
            **lim.__dict__,
            "idle_stop_minutes": self.cfg.idle_stop_minutes,
            "vm_user": self.cfg.vm_user,
            "block_lan": self.cfg.block_lan,
            "engines": self.engines(),
            "default_engine": self.cfg.vm_type,
            "distros": [d for d in catalog() if d["id"] in self.cfg.distros],
        }

    def desktop_info(self, name: str) -> dict:
        vm = self._require(name)
        meta = self.store.vm_meta(name)
        if meta.get("kind") != "desktop":
            raise ServiceError(f"'{name}' is a server VM (no desktop).", 409)
        return {"name": vm.name, "vnc_port": 5901, "vnc_password": meta.get("vnc_password", "")}

    def host_info(self) -> dict:
        vms = self.lima.list()
        free = shutil.disk_usage(self.cfg.state_dir).free / 1024**3
        return {
            "memory_pressure": host_memory_pressure(),
            "running_memory_gib": round(sum(v.memory_gib for v in vms if v.status == "Running"), 2),
            "claimed_disk_gib": round(sum(v.disk_gib for v in vms), 1),
            "free_disk_gib": round(free, 1),
            "vms": len(vms),
            "running": sum(1 for v in vms if v.status == "Running"),
        }

    # -- usage, idle auto-stop, memory pressure ---------------------------------------
    def sample_usage(self) -> None:
        """One small reading per running VM. Updates ring buffers, averages and activity."""
        now = time.time()
        for vm in self.lima.list():
            if vm.status != "Running" or self._vm_lock(vm.name).locked():
                continue
            text = self.lima.sample(vm.name)
            sample = parse_sample(text) if text else None
            if sample is None:
                continue
            u = self.usage.add(vm.name, sample)
            avg = u.cpu_ewma.value
            busy = u.sessions > 0 or (avg is not None and avg >= self.cfg.idle_cpu_pct)
            if busy and self.store.vm_meta(vm.name):
                self.store.set_vm_meta(vm.name, last_active=now)

    def check_idle(self) -> list[str]:
        """Stop managed VMs that have been idle (nobody on it, low CPU) for idle_stop_minutes."""
        if self.cfg.idle_stop_minutes <= 0:
            return []
        stopped = []
        now = time.time()
        for vm in self.lima.list():
            meta = self.store.vm_meta(vm.name)
            if not meta or vm.status != "Running" or meta.get("keep_awake"):
                continue
            if self._vm_lock(vm.name).locked():
                continue  # a job is working on it
            u = self.usage.get(vm.name)
            if u is None or u.last is None:
                continue  # no reading yet: never stop blind
            idle_for = now - float(meta.get("last_active", now))
            if idle_for >= self.cfg.idle_stop_minutes * 60:
                self.stop_vm(vm.name, source="idle")
                stopped.append(vm.name)
        return stopped

    def relieve_pressure(self, level: int | None = None) -> str | None:
        """If macOS is short on memory twice in a row, stop the least recently used idle VM."""
        if not self.cfg.pressure_stop:
            return None
        level = host_memory_pressure() if level is None else level
        if level is None or level < 2:
            self._pressure_hits = 0
            return None
        self._pressure_hits += 1
        if self._pressure_hits < 2:
            return None
        candidates = []
        for vm in self.lima.list():
            meta = self.store.vm_meta(vm.name)
            u = self.usage.get(vm.name)
            if (vm.status != "Running" or not meta or meta.get("keep_awake")
                    or self._vm_lock(vm.name).locked() or (u and u.sessions > 0)):
                continue
            candidates.append((float(meta.get("last_active", 0)), vm.name))
        if not candidates:
            return None
        _, victim = min(candidates)  # least recently used
        self.stop_vm(victim, source="memory-pressure")
        self._pressure_hits = 0
        return victim

    def set_keep_awake(self, name: str, keep: bool) -> None:
        self._require(name)
        self.store.set_vm_meta(name, keep_awake=keep)
