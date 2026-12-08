"""Agent configuration, loaded from a TOML file owned by the vmhost user.

The API can never change this file. Limits, the SSH key that gets installed in
VMs, and the token hash all live here, so a stolen API token cannot raise
limits or plant a different key.
"""

from __future__ import annotations

import hashlib
import os
import math
import re
import subprocess
import tomllib
from dataclasses import dataclass, field
from pathlib import Path

from .validation import valid_pubkey

DEFAULT_CONFIG_PATH = Path(
    os.environ.get("HOMESTACK_CONFIG", "~/.config/homestack/agent.toml")
).expanduser()


@dataclass(frozen=True)
class Limits:
    max_vms: int = 4
    # max_cpus, max_memory_gib and total_memory_gib may be "auto" in the config file:
    # then they're sized from this Mac when the agent starts (see auto_limits).
    max_cpus: int = 4
    max_memory_gib: float = 4.0
    min_memory_gib: float = 0.5
    max_disk_gib: int = 40
    min_disk_gib: int = 5
    # Total memory all running VMs may use together.
    total_memory_gib: float = 5.0
    # Total disk all VMs may claim together (disks are thin, this is the ceiling).
    total_disk_gib: int = 120
    # Refuse new VMs when the Mac's free space drops below this.
    min_free_disk_gib: int = 15
    # Desktop VMs need more room.
    desktop_min_memory_gib: float = 2.0
    desktop_min_disk_gib: int = 15
    # Snapshots kept per VM (oldest automatic ones are removed first).
    max_snapshots: int = 10
    # Largest .hsvm file accepted for import (compressed size).
    max_import_gib: int = 40


@dataclass(frozen=True)
class Config:
    token_sha256: str
    authorized_key: str
    # Second token for the Homestack menu bar app running on the host Mac itself
    # (kept in that Mac's Keychain). Empty = not set up.
    host_token_sha256: str = ""
    listen_host: str = "127.0.0.1"
    listen_port: int = 7878
    limactl: str = "limactl"
    distros: tuple[str, ...] = ("ubuntu", "debian", "fedora", "almalinux", "centos", "arch", "opensuse", "kali")
    vm_type: str = "vz"  # default engine
    engines: tuple[str, ...] = ("vz", "qemu")  # engines people may pick
    vm_user: str = "dev"
    ssh_port_base: int = 60100
    idle_stop_minutes: int = 30
    idle_cpu_pct: float = 5.0  # below this smoothed CPU (and nobody logged in) counts as idle
    # Desktop VMs (a screen you open in Screen Sharing). "auto": only on Macs with 16 GB+ memory,
    # 8+ cores and not a plain M1, since desktops are heavy. "on" or "off" overrides.
    desktops: str = "auto"
    # QEMU VMs share their real screen (VNC) on 127.0.0.1 from this port up, one per VM.
    console_port_base: int = 5910
    # The Mac's admin who installed Homestack. Gets read-only access to each VM's folder, so
    # "Show in Finder" works. Empty: nobody (VM folders stay closed).
    owner_user: str = ""
    pressure_stop: bool = True  # stop the least recently used idle VM when macOS is low on memory
    block_lan: bool = True
    state_dir: Path = field(default_factory=lambda: Path("~/.local/state/homestack").expanduser())
    limits: Limits = field(default_factory=Limits)
    # This Mac, measured when the config loads (0 = unknown).
    host_memory_gib: float = 0.0
    host_cpus: int = 0
    host_chip: str = ""  # e.g. "Apple M1 Pro"

    @property
    def desktops_ok(self) -> bool:
        if self.desktops in ("on", "off"):
            return self.desktops == "on"
        return desktop_capable(self.host_memory_gib, self.host_cpus, self.host_chip)

    def ssh_ports(self) -> list[int]:
        """Fixed pool of SSH ports. The jump user may only reach these."""
        return [self.ssh_port_base + i for i in range(self.limits.max_vms)]

    def console_ports(self) -> list[int]:
        """Fixed pool of QEMU screen (VNC) ports on 127.0.0.1, one per SSH port slot."""
        return [self.console_port_base + i for i in range(self.limits.max_vms)]

    def console_port_for(self, ssh_port: int) -> int:
        return self.console_port_base + (int(ssh_port) - self.ssh_port_base)

    def check_token(self, token: str) -> bool:
        import hmac

        digest = hashlib.sha256(token.encode()).hexdigest()
        ok = hmac.compare_digest(digest, self.token_sha256)
        if self.host_token_sha256:
            ok = hmac.compare_digest(digest, self.host_token_sha256) or ok
        return ok


class ConfigError(Exception):
    pass


AUTO_KEYS = ("max_cpus", "max_memory_gib", "total_memory_gib")


def host_specs() -> tuple[float, int]:
    """(memory in GiB, CPU cores) of this Mac. Falls back to portable calls elsewhere."""
    try:
        mem = int(subprocess.run(["/usr/sbin/sysctl", "-n", "hw.memsize"], capture_output=True,
                                 text=True, timeout=5, check=True).stdout) / 1024**3
        cpus = int(subprocess.run(["/usr/sbin/sysctl", "-n", "hw.ncpu"], capture_output=True,
                                  text=True, timeout=5, check=True).stdout)
    except (OSError, ValueError, subprocess.SubprocessError):
        try:
            mem = os.sysconf("SC_PAGE_SIZE") * os.sysconf("SC_PHYS_PAGES") / 1024**3
        except (OSError, ValueError, AttributeError):
            mem = 8.0
        cpus = os.cpu_count() or 2
    return round(mem, 1), cpus


def host_chip() -> str:
    """CPU name, e.g. "Apple M2 Pro". Empty if unknown."""
    try:
        return subprocess.run(["/usr/sbin/sysctl", "-n", "machdep.cpu.brand_string"], capture_output=True,
                              text=True, timeout=5, check=True).stdout.strip()
    except (OSError, subprocess.SubprocessError):
        return ""


def desktop_capable(memory_gib: float, cpus: int, chip: str) -> bool:
    """Desktop VMs need a strong Mac: 16 GB+, 8+ cores, and not a plain (base) M1."""
    return memory_gib >= 15.5 and cpus >= 8 and chip.strip() != "Apple M1"


def auto_limits(memory_gib: float, cpus: int) -> dict:
    """VM limits that fit this Mac, leaving macOS enough room.

    macOS keeps a quarter of memory, and never less than 3 GiB: 8 GB -> 5, 16 GB -> 12,
    32 GB -> 24. One VM may use the whole VM budget. CPUs: all cores but one.
    """
    reserve = max(3.0, memory_gib * 0.25)
    total = max(1.0, math.floor((memory_gib - reserve) * 2) / 2)  # 0.5 GiB steps
    return {"max_cpus": max(1, cpus - 1), "max_memory_gib": total, "total_memory_gib": total}


def load_config(path: Path | None = None) -> Config:
    path = path or DEFAULT_CONFIG_PATH
    if not path.exists():
        raise ConfigError(f"No config at {path}. Run `homestack-agent init` first.")
    mode = path.stat().st_mode & 0o777
    if mode & 0o077:
        raise ConfigError(f"{path} is readable by other users (mode {oct(mode)}). Run: chmod 600 {path}")
    raw = tomllib.loads(path.read_text())

    raw_limits = raw.pop("limits", {})
    mem, cpus = host_specs()
    auto = auto_limits(mem, cpus)
    for k in AUTO_KEYS:
        if raw_limits.get(k, "auto") == "auto":
            raw_limits[k] = auto[k]
    limits = Limits(**raw_limits)
    if "engines" in raw:
        raw["engines"] = tuple(raw["engines"])
    if "distros" in raw:
        raw["distros"] = tuple(raw["distros"])
        # Configs written before Kali existed list the old full set: offer new distros too.
        if set(raw["distros"]) == {"ubuntu", "debian", "fedora", "almalinux", "centos", "arch", "opensuse"}:
            raw["distros"] = raw["distros"] + ("kali",)
    raw.pop("template", None)  # pre-0.4 setting, replaced by `distros`
    if "state_dir" in raw:
        raw["state_dir"] = Path(raw["state_dir"]).expanduser()
    cfg = Config(limits=limits, host_memory_gib=mem, host_cpus=cpus, host_chip=host_chip(), **raw)

    if not valid_pubkey(cfg.authorized_key):
        raise ConfigError("authorized_key is not a valid SSH public key line.")
    if cfg.host_token_sha256 and not re.fullmatch(r"[0-9a-f]{64}", cfg.host_token_sha256):
        raise ConfigError("host_token_sha256 must be 64 hex characters.")
    if cfg.listen_host not in ("127.0.0.1", "::1", "localhost"):
        raise ConfigError(
            "listen_host must be loopback. Homestack is reached through an SSH tunnel, "
            "never directly over the network."
        )
    if cfg.owner_user and (not re.fullmatch(r"[A-Za-z0-9_][A-Za-z0-9_.-]{0,31}", cfg.owner_user)
                           or cfg.owner_user in ("root", cfg.vm_user)):
        raise ConfigError("owner_user must be a plain macOS account name.")
    cports = set(cfg.console_ports())
    if not (1024 <= cfg.console_port_base <= 65000) or cports & (set(cfg.ssh_ports()) | {cfg.listen_port}):
        raise ConfigError("console_port_base must be a free port range (default 5910).")
    if cfg.desktops not in ("auto", "on", "off"):
        raise ConfigError('desktops must be "auto", "on" or "off".')
    if cfg.vm_type not in ("vz", "qemu"):
        raise ConfigError("vm_type must be 'vz' or 'qemu'.")
    if not cfg.engines or any(e not in ("vz", "qemu") for e in cfg.engines) or cfg.vm_type not in cfg.engines:
        raise ConfigError("engines must list 'vz' and/or 'qemu', including vm_type.")
    from .distros import DISTROS

    if not cfg.distros or any(d not in DISTROS for d in cfg.distros):
        raise ConfigError(f"distros must be from: {', '.join(DISTROS)}")
    if not re.fullmatch(r"[a-z_][a-z0-9_-]{0,31}", cfg.vm_user):
        raise ConfigError("vm_user must be a plain Linux user name.")
    if not (1 <= cfg.limits.max_vms <= 32):
        raise ConfigError("limits.max_vms must be between 1 and 32.")
    if cfg.limits.min_disk_gib < 5:
        raise ConfigError("limits.min_disk_gib must be at least 5 (smaller Ubuntu disks fail to boot).")
    return cfg
