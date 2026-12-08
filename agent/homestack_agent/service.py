"""Business rules: limits, port pool, per-VM locks, background jobs, audit log."""

from __future__ import annotations

import logging
import threading
import time
import uuid
from concurrent.futures import ThreadPoolExecutor
from dataclasses import dataclass, field

import json
import os
import platform
import secrets
import shutil
import string
from datetime import datetime
from pathlib import Path

from . import __version__, disks, images, sharing

from .config import Config
from .distros import DEFAULT_DESKTOP, DEFAULT_DISTRO, DESKTOP_STYLES, DISTROS, catalog, works_here
from .lima import Lima, LimaError, VMInfo, engine_available
from .store import Store
from .usage import UsageTracker, host_memory_pressure, parse_sample
from .validation import valid_hostname, valid_name

log = logging.getLogger("homestack.service")
audit = logging.getLogger("homestack.audit")
PRESSURE_GRACE_SECONDS = 15 * 60  # memory guard leaves VMs used this recently alone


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
    result: dict | None = None  # e.g. command output, snapshot id, export file
    step: str | None = None  # what it's doing now, e.g. "Installing the desktop"

    def to_dict(self) -> dict:
        return self.__dict__.copy()


_current = threading.local()  # the job a worker thread is running, for step()


def step(text: str) -> None:
    """Tell the menu what the running job is doing now."""
    job = getattr(_current, "job", None)
    if job is not None:
        job.step = text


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
    def share(self, name: str) -> None:
        """Let the Mac's owner read this VM's folder (Show in Finder). Never fails a job."""
        if not self.cfg.owner_user:
            return
        try:
            vm = self.lima.get(name)
            if vm:
                sharing.share_folder(self._instance_dir(vm), self.cfg.owner_user)
        except Exception:  # noqa: BLE001 - a missing Finder view must never break a VM
            log.exception("sharing %s failed", name)

    def share_all(self) -> None:
        for vm in self.lima.list():
            if self.store.vm_meta(vm.name):
                self.share(vm.name)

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
                _current.job = job
                try:
                    out = fn()
                    if isinstance(out, dict):
                        job.result = out
                    job.state = "done"
                    audit.info("%s %s ok (source=%s job=%s)", action, vm, source, job.id)
                except Exception as e:  # noqa: BLE001 - report every failure to the client
                    job.state = "failed"
                    job.error = str(e)
                    audit.warning("%s %s FAILED (source=%s job=%s): %s", action, vm, source, job.id, e)
                finally:
                    job.finished = time.time()
                    job.step = None
                    _current.job = None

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
            d["hostname"] = meta.get("hostname") or f"lima-{v.name}"
            if meta.get("desktop_style"):
                d["desktop_style"] = meta["desktop_style"]
            d["distro"] = meta.get("distro", DEFAULT_DISTRO if meta else "")
            d["needs_reboot"] = bool(meta.get("needs_reboot", False))
            d["last_update"] = meta.get("last_update")
            d["engine"] = v.vm_type or meta.get("engine", "")
            d["ssh_user"] = self.cfg.vm_user
            d["network"] = meta.get("network", "isolated")
            d["snapshots"] = len(meta.get("snapshots", []))
            if self.cfg.owner_user and d.get("dir"):
                d["folder"] = d["dir"]  # readable by the owner (see sharing.py), for Show in Finder
            d.pop("dir", None)
            u = self.usage.get(v.name)
            d["usage"] = u.to_dict() if (u and v.status == "Running") else None
            out.append(d)
        return out

    def engines(self) -> list[str]:
        return [e for e in self.cfg.engines if engine_available(e)]

    def check_create(self, name: str, cpus: int, memory_gib: float, disk_gib: int,
                     kind: str = "server", engine: str | None = None, distro: str = DEFAULT_DISTRO,
                     desktop: str = DEFAULT_DESKTOP, hostname: str = "") -> None:
        lim = self.cfg.limits
        if hostname and not valid_hostname(hostname):
            raise ServiceError("Hostname must be lowercase letters, numbers and dashes, "
                               "optionally with dots (like web1 or web1.home.arpa).")
        if kind == "desktop" and not self.cfg.desktops_ok:
            raise ServiceError("Desktop VMs need a stronger Mac (16 GB+ memory, 8+ cores, newer than a "
                               "plain M1). Server VMs work fine here.")
        if kind == "desktop" and desktop not in DESKTOP_STYLES:
            raise ServiceError(f"Desktop must be one of: {', '.join(DESKTOP_STYLES)}.")
        if distro not in DISTROS or distro not in self.cfg.distros:
            raise ServiceError(f"Distro '{distro}' isn't available. Choose from: {', '.join(self.cfg.distros)}.")
        if not works_here(DISTROS[distro]):
            raise ServiceError(f"{DISTROS[distro].name} doesn't boot on Apple Silicon Macs yet "
                               "(its Lima image is broken). Pick another distro.")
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
            style = DESKTOP_STYLES[desktop]
            if memory_gib < style.min_memory_gib:
                raise ServiceError(f"{style.name} needs at least {style.min_memory_gib:g} GiB of memory.")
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
                  kind: str = "server", engine: str | None = None, distro: str = DEFAULT_DISTRO,
                  shared_network: bool = False, desktop: str = DEFAULT_DESKTOP, hostname: str = "") -> Job:
        engine = engine or self.cfg.vm_type
        hostname = hostname.strip().lower()
        self.check_create(name, cpus, memory_gib, disk_gib, kind, engine, distro, desktop=desktop,
                          hostname=hostname)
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
                                   kind=kind, engine=engine, vnc_password=vnc_password, distro=distro,
                                   desktop_style=desktop if kind == "desktop" else None,
                                   network="shared" if shared_network else "isolated")

        def work():
            try:
                d = DISTROS[distro]
                if d.image:
                    self._create_from_official_image(name, d, cpus, memory_gib, disk_gib, port, engine,
                                                     shared_network)
                else:
                    step("Preparing")
                    self.lima.create(name, cpus, memory_gib, disk_gib, port, engine, d.template,
                                     shared_network=shared_network)
                    step("Booting (the first VM of a distro downloads it, about 1 GB)")
                    self.lima.start(name)
                step(f"Installing the {DESKTOP_STYLES[desktop].name} desktop (10–30 min)" if kind == "desktop"
                     else "Setting up your login and firewall")
                self.lima.bootstrap(name, desktop=(kind == "desktop"), vnc_password=vnc_password,
                                    desktop_style=desktop,
                                    shared_network=shared_network)
                if hostname:
                    step("Setting the hostname")
                    self.lima.set_hostname(name, hostname)
            except (LimaError, ServiceError, disks.DiskError, images.ImageError, OSError) as e:
                # Clean up half-made VMs so the name and port are free again.
                try:
                    self.lima.delete(name)
                except LimaError:
                    pass
                self.store.drop_vm(name)
                if isinstance(e, (disks.DiskError, images.ImageError, OSError)):
                    raise ServiceError(str(e)) from e
                raise
            self.store.set_vm_meta(name, last_active=time.time(), **({"hostname": hostname} if hostname else {}))
            self.share(name)

        return self._submit("create", name, work, source)

    def console(self, name: str) -> dict:
        """Where to see a QEMU VM's real screen: from power-on, any desktop, login screens."""
        vm = self._require(name)
        meta = self.store.vm_meta(name)
        if (meta.get("engine") or self.cfg.vm_type) != "qemu":
            raise ServiceError("The VM's own screen is for QEMU VMs. Apple Virtualization VMs use View screen.")
        busy = any(j.vm == name and j.state == "running" for j in self.jobs())
        if vm.status != "Running" and not busy:  # while booting is exactly when it's most useful
            raise ServiceError(f"Start '{name}' first.", 409)
        info = self.lima.console(self._instance_dir(vm))
        if not info:
            raise ServiceError("This VM was made before screens were added. Clone it, or make a new QEMU VM.", 409)
        port, password = info
        if port not in self.cfg.console_ports():
            raise ServiceError("The VM's screen is on an unexpected port, so Homestack won't open it.")
        return {"name": name, "host_port": port, "password": password}

    def set_hostname(self, name: str, hostname: str, source: str = "api") -> Job:
        """Change the hostname inside a running VM (kept across reboots)."""
        vm = self._require(name)
        hostname = hostname.strip().lower()
        if not valid_hostname(hostname):
            raise ServiceError("Hostname must be lowercase letters, numbers and dashes, "
                               "optionally with dots (like web1 or web1.home.arpa).")
        if vm.status != "Running":
            raise ServiceError(f"Start '{name}' first.", 409)

        def work():
            self.lima.set_hostname(name, hostname)
            self.store.set_vm_meta(name, hostname=hostname)
            return {"hostname": hostname}

        return self._submit("hostname", name, work, source)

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
            shutil.rmtree(self._snap_root(name), ignore_errors=True)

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
            "host_memory_gib": self.cfg.host_memory_gib,
            "host_cpus": self.cfg.host_cpus,
            "desktops": self.cfg.desktops_ok,
            "desktop_styles": ([{"id": d.id, "name": d.name, "min_memory_gib": d.min_memory_gib}
                                for d in DESKTOP_STYLES.values()] if self.cfg.desktops_ok else []),
        }

    def desktop_info(self, name: str) -> dict:
        vm = self._require(name)
        meta = self.store.vm_meta(name)
        if meta.get("kind") != "desktop":
            raise ServiceError(f"'{name}' is a server VM (no desktop).", 409)
        if vm.status != "Running":
            raise ServiceError(f"Start '{name}' first.", 409)
        busy = any(j.vm == name and j.state in ("queued", "running") for j in self.jobs())
        up = {"vnc": False, "rdp": False} if busy else self.lima.ensure_screen(name)
        return {"name": vm.name, "vnc_port": 5901, "vnc_password": meta.get("vnc_password", ""),
                "ready": up["vnc"] or up["rdp"], "setting_up": busy,
                # Remote Desktop: smoother, resizes with the window. Same password, VM user below.
                "rdp": up["rdp"], "rdp_port": 3389, "user": self.cfg.vm_user}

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
            "snapshots_gib": disks.allocated_gib(self.cfg.state_dir / "snapshots")
            if (self.cfg.state_dir / "snapshots").exists() else 0.0,
            "exports_gib": disks.allocated_gib(self._exports_dir()) if self._exports_dir().exists() else 0.0,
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
        """If macOS is critically short on memory 3 checks in a row, stop the least recently used idle VM.

        Only "critical" counts: macOS reports "warning" often on 8 GB Macs and copes fine (it
        compresses memory). VMs used in the last few minutes, like one you just made, are spared.
        """
        if not self.cfg.pressure_stop:
            return None
        level = host_memory_pressure() if level is None else level
        if level is None or level < 4:
            self._pressure_hits = 0
            return None
        self._pressure_hits += 1
        if self._pressure_hits < 3:
            return None
        recent = time.time() - PRESSURE_GRACE_SECONDS
        candidates = []
        for vm in self.lima.list():
            meta = self.store.vm_meta(vm.name)
            u = self.usage.get(vm.name)
            if (vm.status != "Running" or not meta or meta.get("keep_awake")
                    or float(meta.get("last_active") or 0) > recent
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

    # -- folders --------------------------------------------------------------------------
    def _instance_dir(self, vm: VMInfo) -> Path:
        if vm.dir:
            return Path(vm.dir)
        import os
        return Path(os.environ.get("LIMA_HOME", "~/.lima")).expanduser() / vm.name

    def _snap_root(self, name: str) -> Path:
        return self.cfg.state_dir / "snapshots" / name

    # -- storage -------------------------------------------------------------------------
    def _lima_cache(self) -> Path:
        """Lima's download cache (distro images), in the vmhost user's Library."""
        return Path.home() / "Library" / "Caches" / "lima"

    @staticmethod
    def _size(path: Path) -> float:
        return round(disks.allocated_gib(path), 2) if path.exists() else 0.0

    def storage(self) -> dict:
        """Where Homestack's disk space goes. "cleanable" can be freed without touching any VM."""
        vms = []
        for vm in self.lima.list():
            vms.append({"name": vm.name, "gib": self._size(self._instance_dir(vm)),
                        "snapshots_gib": self._size(self._snap_root(vm.name))})
        downloads = self._size(self._lima_cache()) + self._size(self.cfg.state_dir / "images")
        exports = self._size(self._exports_dir())
        leftovers = self._size(self._imports_dir())
        return {
            "vms": vms,
            "vms_gib": round(sum(v["gib"] for v in vms), 2),
            "snapshots_gib": round(sum(v["snapshots_gib"] for v in vms), 2),
            "downloads_gib": round(downloads, 2),  # distro images kept so new VMs start fast
            "exports_gib": exports,
            "leftovers_gib": leftovers,
            "cleanable_gib": round(downloads + exports + leftovers, 2),
            "free_gib": round(self._free_gib(), 1),
        }

    def clean_storage(self, source: str = "api") -> Job:
        """Free space without touching any VM or snapshot: cached distro downloads, exported
        .hsvm files and leftovers from interrupted imports. The next new VM of a distro
        downloads its image again (once)."""
        if any(j.state in ("queued", "running") and j.action in ("create", "import", "export")
               for j in self.jobs()):
            raise ServiceError("Wait for VMs being made, imported or exported to finish first.", 409)

        def work():
            before = self.storage()["cleanable_gib"]
            step("Removing cached downloads")
            try:
                self.lima.prune()
            except LimaError:
                shutil.rmtree(self._lima_cache() / "download", ignore_errors=True)
            shutil.rmtree(self.cfg.state_dir / "images", ignore_errors=True)
            step("Removing exports and leftovers")
            for d in (self._exports_dir(), self._imports_dir()):
                if d.exists():
                    for p in d.iterdir():
                        shutil.rmtree(p, ignore_errors=True) if p.is_dir() else p.unlink(missing_ok=True)
            after = self.storage()["cleanable_gib"]
            return {"freed_gib": round(max(0.0, before - after), 2)}

        return self._submit("clean", "", work, source)

    def tidy(self) -> None:
        """At startup: drop leftovers from imports that were interrupted (a crash, a restart)."""
        d = self._imports_dir()
        if not d.exists():
            return
        cutoff = time.time() - 3600
        for p in d.iterdir():
            try:
                if p.stat().st_mtime < cutoff:
                    shutil.rmtree(p, ignore_errors=True) if p.is_dir() else p.unlink(missing_ok=True)
            except OSError:
                pass

    def _exports_dir(self) -> Path:
        return self.cfg.state_dir / "exports"

    def _imports_dir(self) -> Path:
        return self.cfg.state_dir / "imports"

    def _free_gib(self) -> float:
        return shutil.disk_usage(self.cfg.state_dir).free / 1024**3

    def _need_free_space(self, why: str) -> None:
        if self._free_gib() < self.cfg.limits.min_free_disk_gib + 2:
            raise ServiceError(f"Not enough free space on the host Mac to {why}. "
                               f"Homestack keeps {self.cfg.limits.min_free_disk_gib} GiB free for macOS.", 409)

    def _while_stopped(self, name: str, fn):
        """Disk copies need a stopped VM. Stop it, run fn, start it again if it was running."""
        vm = self.lima.get(name)
        was_running = bool(vm and vm.status == "Running")
        if was_running:
            self.lima.stop(name)
        try:
            return fn()
        finally:
            if was_running:
                self.lima.start(name)
                self.usage.reset(name)

    # -- snapshots ------------------------------------------------------------------------
    def snapshots(self, name: str) -> list[dict]:
        self._require(name)
        return sorted(self.store.vm_meta(name).get("snapshots", []), key=lambda s: s["created"], reverse=True)

    def _snapshot_now(self, name: str, label: str, auto: bool, keep: str | None = None) -> dict:
        """Copy the VM's disk into a snapshot. The VM must be stopped and its lock held."""
        vm = self.lima.get(name)
        if vm is None:
            raise ServiceError(f"No VM named '{name}'.", 404)
        sid = uuid.uuid4().hex[:8]
        folder = self._snap_root(name) / sid
        disks.cow_copy(disks.main_disk(self._instance_dir(vm)), folder / "diffdisk")
        snap = {"id": sid, "label": label[:80], "created": time.time(), "auto": auto,
                "size_gib": disks.allocated_gib(folder)}
        snaps = self.store.vm_meta(name).get("snapshots", []) + [snap]
        # Keep the newest max_snapshots; drop automatic ones first.
        while len(snaps) > self.cfg.limits.max_snapshots:
            pool = [x for x in snaps if x["auto"] and x["id"] not in (sid, keep)] or \
                   [x for x in snaps if x["id"] not in (sid, keep)]
            if not pool:
                break
            old = min(pool, key=lambda x: x["created"])
            snaps.remove(old)
            shutil.rmtree(self._snap_root(name) / old["id"], ignore_errors=True)
        self.store.set_vm_meta(name, snapshots=snaps)
        return snap

    def snapshot_vm(self, name: str, label: str = "", source: str = "api", auto: bool = False) -> Job:
        self._require(name)
        self._need_free_space("take a snapshot")
        label = label.strip() or datetime.now().strftime("Snapshot %b %d %H:%M")

        def work():
            return self._while_stopped(name, lambda: self._snapshot_now(name, label, auto))

        return self._submit("snapshot", name, work, source)

    def _find_snapshot(self, name: str, sid: str) -> dict:
        if not (len(sid) == 8 and all(c in "0123456789abcdef" for c in sid)):
            raise ServiceError("Invalid snapshot id.", 400)
        snap = next((x for x in self.store.vm_meta(name).get("snapshots", []) if x["id"] == sid), None)
        if snap is None or not (self._snap_root(name) / sid / "diffdisk").exists():
            raise ServiceError("No such snapshot.", 404)
        return snap

    def restore_snapshot(self, name: str, sid: str, source: str = "api") -> Job:
        vm = self._require(name)
        snap = self._find_snapshot(name, sid)
        self._need_free_space("restore a snapshot")

        def restore():
            # Safety net: save the current state first, so a restore can be undone too.
            self._snapshot_now(name, f"Before restoring '{snap['label']}'", auto=True, keep=sid)
            target = disks.main_disk(self._instance_dir(vm))
            target.unlink(missing_ok=True)
            disks.cow_copy(self._snap_root(name) / sid / "diffdisk", target)
            return {"restored": sid}

        return self._submit("restore", name, lambda: self._while_stopped(name, restore), source)

    def delete_snapshot(self, name: str, sid: str) -> None:
        self._require(name)
        self._find_snapshot(name, sid)
        with self._vm_lock(name):
            snaps = [x for x in self.store.vm_meta(name).get("snapshots", []) if x["id"] != sid]
            shutil.rmtree(self._snap_root(name) / sid, ignore_errors=True)
            self.store.set_vm_meta(name, snapshots=snaps)

    # -- clone ----------------------------------------------------------------------------
    def _reserve(self, name: str, disk_gib: float) -> int:
        """Checks for a new VM name; returns a free SSH port. Call with _create_lock held."""
        if not valid_name(name):
            raise ServiceError("Name must be lowercase letters, numbers and dashes (max 32).")
        existing = self.lima.list()
        if any(v.name == name for v in existing) or self.store.vm_meta(name):
            raise ServiceError(f"A VM named '{name}' already exists.", 409)
        if len(existing) >= self.cfg.limits.max_vms:
            raise ServiceError(f"VM limit reached ({self.cfg.limits.max_vms}).", 409)
        free = [p for p in self.cfg.ssh_ports() if p not in self.store.used_ports()]
        if not free:
            raise ServiceError("No free SSH ports left in the pool.", 409)
        self._check_disk_room(int(round(disk_gib)))
        return free[0]

    def clone_vm(self, src: str, dst: str, source: str = "api") -> Job:
        vm = self._require(src)
        meta = self.store.vm_meta(src)
        if not meta:
            raise ServiceError(f"'{src}' wasn't made by Homestack, so it can't be cloned.", 409)
        with self._create_lock:
            port = self._reserve(dst, vm.disk_gib)
            keep = {k: meta[k] for k in ("kind", "engine", "distro", "vnc_password", "network") if k in meta}
            self.store.set_vm_meta(dst, ssh_port=port, created=time.time(), last_active=time.time(),
                                   cloned_from=src, **keep)

        def work():
            with self._vm_lock(src):
                try:
                    def copy():
                        self.lima.create(dst, vm.cpus, vm.memory_gib, int(round(vm.disk_gib)), port,
                                         meta.get("engine") or vm.vm_type or self.cfg.vm_type,
                                         DISTROS.get(meta.get("distro", ""), DISTROS[DEFAULT_DISTRO]).template,
                                         shared_network=meta.get("network") == "shared")
                        new = self.lima.get(dst)
                        disks.adopt_disks(self._instance_dir(vm), self._instance_dir(new))
                    self._while_stopped(src, copy)
                    self.share(dst)
                except Exception:
                    try:
                        self.lima.delete(dst)
                    except LimaError:
                        pass
                    self.store.drop_vm(dst)
                    raise
            return {"vm": dst}

        return self._submit("clone", dst, work, source)

    # -- export / import -------------------------------------------------------------------
    def export_vm(self, name: str, source: str = "api") -> Job:
        vm = self._require(name)
        meta = self.store.vm_meta(name)
        if not meta:
            raise ServiceError(f"'{name}' wasn't made by Homestack, so it can't be exported.", 409)
        self._need_free_space("export a VM")

        def work():
            stamp = datetime.now().strftime("%Y%m%d-%H%M%S")
            staging = self._exports_dir() / f".staging-{uuid.uuid4().hex[:8]}"
            out = self._exports_dir() / f"{name}-{stamp}.hsvm"
            try:
                def copy():
                    inst = self._instance_dir(vm)
                    disks.cow_copy(disks.main_disk(inst), staging / "diffdisk")
                    if (inst / "basedisk").exists() and not disks.single_disk_layout(inst):
                        disks.cow_copy(inst / "basedisk", staging / "basedisk")
                    else:  # Lima 2.1+: one standalone disk; the package keeps an empty base
                        staging.mkdir(parents=True, exist_ok=True)
                        (staging / "basedisk").write_bytes(b"")
                self._while_stopped(name, copy)
                info = {
                    "format": disks.HSVM_FORMAT, "homestack": __version__, "name": name,
                    "exported": time.time(), "distro": meta.get("distro", DEFAULT_DISTRO),
                    "kind": meta.get("kind", "server"), "engine": meta.get("engine") or vm.vm_type,
                    "network": meta.get("network", "isolated"), "cpus": vm.cpus,
                    "memory_gib": vm.memory_gib, "disk_gib": int(round(vm.disk_gib)),
                    "arch": vm.arch, "vnc_password": meta.get("vnc_password", ""),
                }
                (staging / "homestack.json").write_text(json.dumps(info, indent=2))
                disks.pack(staging, out)
            finally:
                shutil.rmtree(staging, ignore_errors=True)
            # Keep the newest five exports.
            files = sorted(self._exports_dir().glob("*.hsvm"), key=lambda p: p.stat().st_mtime)
            for old in files[:-5]:
                old.unlink(missing_ok=True)
            return {"file": out.name, "size_gib": round(out.stat().st_size / 1024**3, 2)}

        return self._submit("export", name, work, source)

    def exports(self) -> list[dict]:
        d = self._exports_dir()
        if not d.exists():
            return []
        return [{"file": p.name, "size_gib": round(p.stat().st_size / 1024**3, 2), "created": p.stat().st_mtime}
                for p in sorted(d.glob("*.hsvm"), key=lambda p: p.stat().st_mtime, reverse=True)]

    def export_path(self, file: str) -> Path:
        if not disks.NAME_RE.match(file):
            raise ServiceError("Invalid file name.", 400)
        p = self._exports_dir() / file
        if not p.is_file():
            raise ServiceError("No such export.", 404)
        return p

    def delete_export(self, file: str) -> None:
        self.export_path(file).unlink()

    def new_upload_path(self) -> Path:
        d = self._imports_dir()
        d.mkdir(parents=True, exist_ok=True)
        os_chmod(d)
        return d / f"upload-{uuid.uuid4().hex[:12]}.hsvm"

    def import_vm(self, upload: Path, name: str, source: str = "api") -> Job:
        """Make a new VM from a .hsvm file. Only the disks are used; settings are
        re-checked against this host's limits, and the VM gets this host's SSH key."""
        lim = self.cfg.limits
        try:
            with self._create_lock:
                port = self._reserve(name, lim.min_disk_gib)
                self.store.set_vm_meta(name, ssh_port=port, created=time.time(), last_active=time.time(),
                                       importing=True)
        except ServiceError:
            upload.unlink(missing_ok=True)
            raise
        staging = upload.with_suffix(".d")

        def work():
            created = False
            try:
                pkg = disks.inspect_package(upload)
                m = pkg["meta"]
                distro = m.get("distro") if m.get("distro") in DISTROS or m.get("distro") == "other" else None
                if distro is None or (distro != "other" and distro not in self.cfg.distros):
                    raise ServiceError("This VM's distro isn't available on this host.")
                kind = m.get("kind") if m.get("kind") in ("server", "desktop") else "server"
                engine = m.get("engine") if m.get("engine") in self.cfg.engines else self.cfg.vm_type
                cpus = min(max(int(m.get("cpus", 1)), 1), lim.max_cpus)
                mem = min(max(float(m.get("memory_gib", 1)), lim.min_memory_gib), lim.max_memory_gib)
                mem = round(mem * 2) / 2
                disk_gib = int(m.get("disk_gib", 0))
                if not (lim.min_disk_gib <= disk_gib <= lim.max_disk_gib):
                    raise ServiceError(f"This VM's disk ({disk_gib} GiB) is over this host's limit "
                                       f"({lim.max_disk_gib} GiB).")
                host_arch = {"arm64": "aarch64", "x86_64": "x86_64", "amd64": "x86_64"}.get(
                    platform.machine().lower(), platform.machine().lower())
                if m.get("arch") and m["arch"] != host_arch and engine == "vz":
                    raise ServiceError(f"This VM was made for {m['arch']} and can't run on this Mac.")
                self._check_disk_room(disk_gib)
                disks.unpack(upload, staging)
                upload.unlink(missing_ok=True)
                disks.check_disks(staging, lim.max_disk_gib)
                if engine == "vz" and disks.is_qcow2(staging / "diffdisk"):
                    raise ServiceError("This VM uses a QEMU disk. Turn on the QEMU engine to import it.")
                vnc = str(m.get("vnc_password", ""))
                vnc = vnc if (kind == "desktop" and vnc.isalnum() and len(vnc) == 8) else ""
                self.lima.create(name, cpus, mem, disk_gib, port, engine,
                                 DISTROS.get(distro, DISTROS[DEFAULT_DISTRO]).template,
                                 shared_network=m.get("network") == "shared")
                created = True
                disks.adopt_disks(staging, self._instance_dir(self.lima.get(name)))
                shutil.rmtree(staging, ignore_errors=True)
                self.lima.start(name)
                self.lima.rekey(name)
                self.store.set_vm_meta(name, kind=kind, engine=engine, distro=distro, vnc_password=vnc,
                                       network=m.get("network", "isolated"), imported=time.time(),
                                       importing=False, last_active=time.time())
                self.share(name)
                return {"vm": name}
            except Exception as e:
                if created:
                    try:
                        self.lima.delete(name)
                    except LimaError:
                        pass
                self.store.drop_vm(name)
                if isinstance(e, disks.DiskError):
                    raise ServiceError(str(e)) from e
                raise
            finally:
                upload.unlink(missing_ok=True)
                shutil.rmtree(staging, ignore_errors=True)

        return self._submit("import", name, work, source)

    # -- import a standard disk image ------------------------------------------------------
    def new_image_upload_path(self, ext: str) -> Path:
        d = self._imports_dir()
        d.mkdir(parents=True, exist_ok=True)
        os_chmod(d)
        return d / f"image-{uuid.uuid4().hex[:12]}{ext}"

    def _host_arch(self) -> str:
        return "aarch64" if platform.machine().lower() in ("arm64", "aarch64") else "x86_64"

    def _prepare_disk(self, src: Path, staging: Path, disk_gib: int) -> int:
        """Untrusted disk file -> staging/diffdisk (raw, checked, grown). Returns the disk size in GiB.

        Tarballs and .ova files are opened first. The disk is probed with an explicit format, refused if
        it points at other files, converted, and checked for a bootloader that runs on this Mac.
        """
        lim = self.cfg.limits
        staging.mkdir(parents=True, exist_ok=True)
        low = src.name.lower()
        if low.endswith(".ova"):
            inner = disks.extract_ova(src, staging, lim.max_import_gib * 1024**3)
        elif low.endswith(disks.TARBALL_EXTS):
            step("Unpacking the image")
            inner = disks.extract_tar_disk(src, staging / "unpacked", lim.max_import_gib * 1024**3)
        else:
            inner = src
        step("Checking the disk")
        info = disks.probe_image(inner)
        if info["virtual_gib"] > lim.max_disk_gib + 0.5:
            raise ServiceError(f"This disk is {info['virtual_gib']:.0f} GiB, over this Mac's limit of "
                               f"{lim.max_disk_gib} GiB.")
        size = max(disk_gib, int(info["virtual_gib"] + 0.999), lim.min_disk_gib)
        self._check_disk_room(size)
        raw = staging / "diffdisk"
        if info["format"] == "raw" and inner != src and inner.parent != raw.parent:
            os.replace(inner, raw)  # already raw, unpacked by us: no conversion needed
        else:
            step("Converting the disk")
            disks.convert_to_raw(inner, info["format"], raw)
            if inner != src:
                inner.unlink(missing_ok=True)
        arch = disks.boot_arch(raw)
        if arch is None:
            raise ServiceError("This disk has no UEFI bootloader, so it can't boot here. Use a cloud image "
                               "(Ubuntu, Debian and Fedora publish ARM64 ones), or a VM made with UEFI.")
        if arch != self._host_arch():
            raise ServiceError("This disk is for Intel/AMD PCs (x86_64) and can't run on this Mac. "
                               "Get the ARM64 (aarch64) version of the image instead.")
        disks.grow_raw(raw, size)
        (staging / "basedisk").write_bytes(b"")
        return size

    def _create_from_official_image(self, name: str, d, cpus: int, memory_gib: float, disk_gib: int,
                                    port: int, engine: str, shared_network: bool) -> None:
        """Make a VM from a distro's official cloud image (downloaded once, checksum-verified)."""
        cache = self.cfg.state_dir / "images" / d.image

        def progress(done: int, total: int) -> None:
            step(f"Downloading {d.name}: {done * 100 // total}% of {total // 1024**2} MB")

        step(f"Downloading {d.name}")
        tarball = images.fetch(d.image, self._host_arch(), cache, progress)
        staging = self._imports_dir() / f"official-{uuid.uuid4().hex[:8]}.d"
        try:
            # Work from a clone of the cached file, so the cache stays for the next VM.
            work = staging / tarball.name
            staging.mkdir(parents=True, exist_ok=True)
            disks.cow_copy(tarball, work)
            size = self._prepare_disk(work, staging, disk_gib)
            work.unlink(missing_ok=True)
            self.lima.create(name, cpus, memory_gib, size, port, engine, d.template, shared_network=shared_network)
            disks.adopt_disks(staging, self._instance_dir(self.lima.get(name)))
        finally:
            shutil.rmtree(staging, ignore_errors=True)
        step("Booting")
        self.lima.start(name, wait="10m")

    def import_image(self, upload: Path, name: str, cpus: int, memory_gib: float, disk_gib: int,
                     engine: str | None = None, shared_network: bool = False, source: str = "api") -> Job:
        """Make a server VM from a standard disk image (cloud image, VirtualBox, VMware, Hyper-V, .ova).

        The image is untrusted: it's probed with an explicit format, refused if it points at other
        files, converted to a plain raw disk, and checked for a 64-bit ARM (UEFI) bootloader before it
        boots. It must have cloud-init (cloud images do) so Homestack can add your login.
        """
        lim = self.cfg.limits
        engine = engine or self.cfg.vm_type
        try:
            self.check_create(name, cpus, memory_gib, max(disk_gib, lim.min_disk_gib), "server", engine)
            with self._create_lock:
                port = self._reserve(name, disk_gib)
                self.store.set_vm_meta(name, ssh_port=port, created=time.time(), last_active=time.time(),
                                       importing=True, kind="server", engine=engine,
                                       network="shared" if shared_network else "isolated")
        except ServiceError:
            upload.unlink(missing_ok=True)
            raise
        staging = upload.with_suffix(".d")

        def work():
            created = False
            try:
                size = self._prepare_disk(upload, staging, disk_gib)
                upload.unlink(missing_ok=True)
                self.lima.create(name, cpus, memory_gib, size, port, engine, DISTROS[DEFAULT_DISTRO].template,
                                 shared_network=shared_network)
                created = True
                disks.adopt_disks(staging, self._instance_dir(self.lima.get(name)))
                shutil.rmtree(staging, ignore_errors=True)
                step("Booting")
                try:
                    self.lima.start(name, wait="8m")
                except LimaError as e:
                    raise ServiceError("The disk booted but never finished setting up, so Homestack removed it. "
                                       "Most likely it has no cloud-init (VirtualBox, VMware and Hyper-V disks "
                                       "usually don't). Use a cloud image instead. Details: " + str(e)[-200:]) from e
                osr = self.lima.os_release(name)
                ids = [osr.get("ID", "")] + osr.get("ID_LIKE", "").split()
                alias = {"rhel": "almalinux", "centos": "centos", "opensuse-leap": "opensuse",
                         "suse": "opensuse", "archlinux": "arch"}
                distro = next((alias.get(i, i) for i in ids if alias.get(i, i) in DISTROS), "other")
                step("Setting up your login and firewall")
                self.lima.bootstrap(name, shared_network=shared_network)
                self.store.set_vm_meta(name, distro=distro, imported=time.time(), importing=False,
                                       last_active=time.time(), image=osr.get("PRETTY_NAME", "")[:80])
                self.share(name)
                return {"vm": name, "distro": distro}
            except Exception as e:
                if created:
                    try:
                        self.lima.delete(name)
                    except LimaError:
                        pass
                self.store.drop_vm(name)
                if isinstance(e, disks.DiskError):
                    raise ServiceError(str(e)) from e
                raise
            finally:
                upload.unlink(missing_ok=True)
                shutil.rmtree(staging, ignore_errors=True)

        return self._submit("import", name, work, source)

    # -- run commands, ports ------------------------------------------------------------
    def exec_vm(self, name: str, command: str, checkpoint: bool = False, timeout: int = 600,
                source: str = "api") -> Job:
        """Run a command in the VM as the login user. checkpoint=True takes a snapshot first,
        so a bad deploy can be rolled back with restore_snapshot."""
        vm = self._require(name)
        if vm.status != "Running":
            raise ServiceError(f"Start '{name}' first.", 409)
        if not command.strip():
            raise ServiceError("The command is empty.")
        timeout = max(5, min(int(timeout), 3600))
        if checkpoint:
            self._need_free_space("take a checkpoint")

        def work():
            snap = None
            if checkpoint:
                label = "Checkpoint: " + " ".join(command.split())[:60]
                snap = self._while_stopped(name, lambda: self._snapshot_now(name, label, auto=True))
            out = self.lima.run_command(name, command, timeout=timeout)
            self.store.set_vm_meta(name, last_active=time.time())
            return {**out, "checkpoint": snap["id"] if snap else None}

        return self._submit("exec", name, work, source)

    def ports(self, name: str) -> list[dict]:
        vm = self._require(name)
        if vm.status != "Running":
            return []
        return self.lima.listening_ports(name)


def os_chmod(path: Path) -> None:
    import os
    os.chmod(path, 0o700)
