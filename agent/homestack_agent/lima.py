"""Thin, safe wrapper around the limactl command line.

Rules:
- Arguments are always passed as a list (never through a shell).
- Every value comes from validated input or from the agent config.
- Only the handful of subcommands below are ever run.
"""

from __future__ import annotations

import json
import logging
import os
import subprocess
from dataclasses import dataclass
from importlib import resources

from .config import Config
from .validation import valid_name, valid_pubkey

log = logging.getLogger("homestack.lima")


class LimaError(Exception):
    pass


@dataclass
class VMInfo:
    name: str
    status: str  # Running, Stopped, Broken, ...
    cpus: int
    memory_gib: float
    disk_gib: float
    ssh_port: int
    vm_type: str
    arch: str

    def to_dict(self) -> dict:
        return self.__dict__.copy()


def _gib(value) -> float:
    """Lima reports memory and disk in bytes in JSON output."""
    try:
        return round(int(value) / (1024**3), 2)
    except (TypeError, ValueError):
        return 0.0


class Lima:
    def __init__(self, cfg: Config):
        self.cfg = cfg
        self._prefix: str | None = None

    def template_ref(self, name: str) -> str:
        """Lima 2+ writes templates as template:NAME, Lima 1.x as template://NAME."""
        if self._prefix is None:
            try:
                out = self._run(["--version"], timeout=20)
                major = int(out.strip().split()[-1].lstrip("v").split(".")[0])
            except (LimaError, ValueError, IndexError):
                major = 2
            self._prefix = "template:" if major >= 2 else "template://"
        return self._prefix + name

    # -- low level ---------------------------------------------------------
    def _run(self, args: list[str], timeout: int = 900, stdin: str | None = None) -> str:
        cmd = [self.cfg.limactl, *args]
        log.info("run: %s", " ".join(cmd[:3]) + (" ..." if len(cmd) > 3 else ""))
        try:
            proc = subprocess.run(
                cmd,
                input=stdin,
                capture_output=True,
                text=True,
                timeout=timeout,
                check=False,
            )
        except FileNotFoundError as e:
            raise LimaError(f"limactl not found at '{self.cfg.limactl}'. Install Lima: brew install lima") from e
        except subprocess.TimeoutExpired as e:
            raise LimaError(f"limactl {args[0]} timed out after {timeout}s") from e
        if proc.returncode != 0:
            # Keep the tail only; Lima logs can be long.
            tail = (proc.stderr or proc.stdout).strip().splitlines()[-5:]
            raise LimaError(f"limactl {args[0]} failed: " + " | ".join(tail))
        return proc.stdout

    @staticmethod
    def _check_name(name: str) -> None:
        if not valid_name(name):
            raise LimaError(f"invalid VM name: {name!r}")

    # -- queries -----------------------------------------------------------
    def list(self) -> list[VMInfo]:
        out = self._run(["list", "--json"], timeout=60)
        vms: list[VMInfo] = []
        for line in out.splitlines():
            line = line.strip()
            if not line:
                continue
            d = json.loads(line)
            vms.append(
                VMInfo(
                    name=d.get("name", ""),
                    status=d.get("status", "Unknown"),
                    cpus=int(d.get("cpus") or 0),
                    memory_gib=_gib(d.get("memory")),
                    disk_gib=_gib(d.get("disk")),
                    ssh_port=int(d.get("sshLocalPort") or 0),
                    vm_type=d.get("vmType", ""),
                    arch=d.get("arch", ""),
                )
            )
        return vms

    def get(self, name: str) -> VMInfo | None:
        return next((v for v in self.list() if v.name == name), None)

    # -- actions -----------------------------------------------------------
    def create(self, name: str, cpus: int, memory_gib: float, disk_gib: int, ssh_port: int,
               engine: str | None = None, template: str = "ubuntu-lts") -> None:
        self._check_name(name)
        if not template.replace("-", "").isalnum():
            raise LimaError("bad template name")
        engine = engine or self.cfg.vm_type
        if engine not in self.cfg.engines:
            raise LimaError(f"engine '{engine}' is not enabled")
        if ssh_port not in self.cfg.ssh_ports():
            raise LimaError("SSH port outside the allowed pool")
        self._run(
            [
                "create",
                f"--name={name}",
                "--tty=false",
                "--plain",  # no shared folders, no port forwarding, no containerd
                f"--vm-type={engine}",
                f"--cpus={int(cpus)}",
                f"--memory={float(memory_gib)}",
                f"--disk={int(disk_gib)}",
                f"--set=.ssh.localPort = {int(ssh_port)} | .ssh.loadDotSSHPubKeys = false",
                self.template_ref(template),
            ]
        )

    def start(self, name: str) -> None:
        self._check_name(name)
        # The first start of a distro downloads its image (0.5-1 GB): allow time for slow Wi-Fi.
        self._run(["start", "--tty=false", name], timeout=2400)

    def stop(self, name: str) -> None:
        self._check_name(name)
        self._run(["stop", name], timeout=180)

    def delete(self, name: str) -> None:
        self._check_name(name)
        self._run(["delete", "--force", name], timeout=180)

    def bootstrap(self, name: str, desktop: bool = False, vnc_password: str = "") -> None:
        """Create the login user, harden SSH, enable firewall and auto-updates (+ desktop)."""
        self._check_name(name)
        key = self.cfg.authorized_key.strip()
        if not valid_pubkey(key):  # belt and braces; config load checks too
            raise LimaError("authorized_key in config is invalid")
        if desktop and not (vnc_password.isalnum() and len(vnc_password) == 8):
            raise LimaError("bad VNC password")
        script = resources.files("homestack_agent").joinpath("bootstrap.sh").read_text()
        script = (
            script.replace("@@VM_USER@@", self.cfg.vm_user)
            .replace("@@AUTHORIZED_KEY@@", key)
            .replace("@@BLOCK_LAN@@", "true" if self.cfg.block_lan else "false")
            .replace("@@DESKTOP@@", "true" if desktop else "false")
            .replace("@@VNC_PASSWORD@@", vnc_password if desktop else "")
        )
        out = self._run(
            ["shell", "--workdir=/", name, "sudo", "bash", "-s"],
            stdin=script,
            timeout=2400 if desktop else 900,  # desktops download ~1 GB of packages
        )
        if "homestack-bootstrap-ok" not in out:
            raise LimaError("bootstrap script did not finish")

    def update(self, name: str) -> bool:
        """Install all package updates in the VM. Returns True if it needs a reboot."""
        self._check_name(name)
        script = resources.files("homestack_agent").joinpath("update.sh").read_text()
        out = self._run(["shell", "--workdir=/", name, "sudo", "bash", "-s"], stdin=script, timeout=1800)
        if "homestack-update-ok" not in out:
            raise LimaError("update did not finish")
        return "homestack-reboot-needed" in out

    def restart(self, name: str) -> None:
        self.stop(name)
        self.start(name)

    def sample(self, name: str) -> str | None:
        """One cheap call per VM: CPU counters, memory, and logged-in sessions."""
        self._check_name(name)
        user = self.cfg.vm_user  # validated in config
        script = (
            "head -n1 /proc/stat; grep -E '^(MemTotal|MemAvailable):' /proc/meminfo; "
            f"pgrep -c -u {user} -f '^sshd' || true"
        )
        try:
            return self._run(["shell", "--workdir=/", name, "sh", "-c", script], timeout=20)
        except LimaError:
            return None


def engine_available(engine: str) -> bool:
    """vz is built into macOS 13+; qemu needs `brew install qemu`."""
    import platform
    import shutil

    if engine == "vz":
        return platform.system() == "Darwin" or bool(os.environ.get("HOMESTACK_FAKE_VZ"))
    if engine == "qemu":
        return bool(shutil.which("qemu-system-aarch64") or shutil.which("qemu-system-x86_64"))
    return False
