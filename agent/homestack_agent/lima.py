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
import re
import subprocess
from pathlib import Path
from dataclasses import dataclass
from importlib import resources

from .config import Config
from .validation import valid_hostname, valid_name, valid_pubkey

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
    dir: str = ""

    def to_dict(self) -> dict:
        return self.__dict__.copy()


def _gib(value) -> float:
    """Lima reports memory and disk in bytes in JSON output."""
    try:
        return round(int(value) / (1024**3), 2)
    except (TypeError, ValueError):
        return 0.0


def _is_noise(line: str) -> bool:
    """Ubuntu's needrestart status notes, which aren't errors."""
    l = line.strip()
    return (l.startswith("No ") and ("outdated" in l or "need to be restarted" in l)) \
        or l.startswith("Running kernel seems to be up-to-date")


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
            lines = [ln for ln in (proc.stderr or proc.stdout).strip().splitlines()
                     if ln.strip() and not _is_noise(ln)]
            ours = [ln for ln in lines if ln.lstrip().startswith("homestack:")]
            tail = ours[-2:] if ours else lines[-5:]  # our own message says it best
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
                    dir=d.get("dir", ""),
                )
            )
        return vms

    def get(self, name: str) -> VMInfo | None:
        return next((v for v in self.list() if v.name == name), None)

    # -- actions -----------------------------------------------------------
    def create(self, name: str, cpus: int, memory_gib: float, disk_gib: int, ssh_port: int,
               engine: str | None = None, template: str = "ubuntu-lts", shared_network: bool = False) -> None:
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
                f"--set=.ssh.localPort = {int(ssh_port)} | .ssh.loadDotSSHPubKeys = false"
                + self._console_set(engine, ssh_port),
                # Optional private network shared by Homestack VMs (no root needed on the Mac).
                *(["--network=lima:user-v2"] if shared_network else []),
                self.template_ref(template),
            ]
        )

    def _console_set(self, engine: str, ssh_port: int) -> str:
        """QEMU VMs share their real screen over VNC, on 127.0.0.1 only (password-protected by Lima)."""
        if engine != "qemu":
            return ""
        display = self.cfg.console_port_for(ssh_port) - 5900
        return f' | .video.display = "vnc" | .video.vnc.display = "127.0.0.1:{display}"'

    def console(self, instance_dir: Path) -> tuple[int, str] | None:
        """(port, password) of a running QEMU VM's screen, from Lima's vncdisplay/vncpassword files."""
        try:
            disp = (instance_dir / "vncdisplay").read_text().strip()
            pw = (instance_dir / "vncpassword").read_text().strip()
        except OSError:
            return None
        host, _, num = disp.split(",")[0].rpartition(":")
        if host not in ("127.0.0.1", "localhost") or not num.isdigit():
            return None
        port = int(num) if int(num) >= 5900 else 5900 + int(num)
        return port, pw

    def start(self, name: str, wait: str | None = None) -> None:
        """wait: how long Lima waits for the VM to finish booting (e.g. "8m"), else Lima's default."""
        self._check_name(name)
        # The first start of a distro downloads its image (0.5-1 GB): allow time for slow Wi-Fi.
        extra = [f"--timeout={wait}"] if wait and re.fullmatch(r"\d{1,3}m", wait) else []
        self._run(["start", "--tty=false", *extra, name], timeout=2400)

    def prune(self) -> None:
        """Delete Lima's cached downloads. VMs don't need them: each has its own disk."""
        self._run(["prune"], timeout=300)

    def os_release(self, name: str) -> dict:
        """The VM's /etc/os-release as a dict ({} if it can't be read)."""
        self._check_name(name)
        try:
            out = self._run(["shell", "--workdir=/", name, "cat", "/etc/os-release"], timeout=60)
        except LimaError:
            return {}
        info = {}
        for line in out.splitlines():
            if "=" in line:
                k, v = line.split("=", 1)
                info[k.strip()] = v.strip().strip('"')
        return info

    def stop(self, name: str) -> None:
        self._check_name(name)
        self._run(["stop", name], timeout=180)

    def delete(self, name: str) -> None:
        self._check_name(name)
        self._run(["delete", "--force", name], timeout=180)

    def bootstrap(self, name: str, desktop: bool = False, vnc_password: str = "",
                  shared_network: bool = False, desktop_style: str = "xfce") -> None:
        """Create the login user, harden SSH, enable firewall and auto-updates (+ desktop)."""
        self._check_name(name)
        key = self.cfg.authorized_key.strip()
        if not valid_pubkey(key):  # belt and braces; config load checks too
            raise LimaError("authorized_key in config is invalid")
        if desktop and not (vnc_password.isalnum() and len(vnc_password) == 8):
            raise LimaError("bad VNC password")
        if desktop_style not in ("xfce", "mate", "lxqt", "kde"):
            raise LimaError("bad desktop style")
        script = resources.files("homestack_agent").joinpath("bootstrap.sh").read_text()
        script = (
            script.replace("@@VM_USER@@", self.cfg.vm_user)
            .replace("@@AUTHORIZED_KEY@@", key)
            .replace("@@BLOCK_LAN@@", "true" if self.cfg.block_lan else "false")
            .replace("@@DESKTOP@@", "true" if desktop else "false")
            .replace("@@DESKTOP_STYLE@@", desktop_style)
            .replace("@@VNC_PASSWORD@@", vnc_password if desktop else "")
            .replace("@@SHARED_NET@@", "true" if shared_network else "false")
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

    def rekey(self, name: str) -> None:
        """Replace the login user's SSH key (used after importing someone else's VM)."""
        self._check_name(name)
        key = self.cfg.authorized_key.strip()
        if not valid_pubkey(key):
            raise LimaError("authorized_key in config is invalid")
        user = self.cfg.vm_user
        script = (
            "set -e\n"
            f"id -u {user} >/dev/null 2>&1 || useradd --create-home --shell /bin/bash {user}\n"
            f"install -d -m 700 -o {user} /home/{user}/.ssh\n"
            f"printf '%s\\n' '{key}' > /home/{user}/.ssh/authorized_keys\n"
            f"chown {user} /home/{user}/.ssh/authorized_keys && chmod 600 /home/{user}/.ssh/authorized_keys\n"
            "echo homestack-rekey-ok\n"
        )
        out = self._run(["shell", "--workdir=/", name, "sudo", "bash", "-s"], stdin=script, timeout=120)
        if "homestack-rekey-ok" not in out:
            raise LimaError("couldn't install your SSH key in the imported VM")

    def ensure_screen(self, name: str) -> dict:
        """Which of the desktop's screens are up inside the VM: {"vnc": bool, "rdp": bool}.

        VNC on 127.0.0.1:5901 and Remote Desktop (xrdp) on 127.0.0.1:3389. Services that aren't
        running are restarted (never a working session), then given up to 15 s to listen.
        """
        self._check_name(name)
        script = (
            "if ! systemctl is-active --quiet homestack-vnc; then\n"
            "  systemctl restart homestack-vnc homestack-desktop >/dev/null 2>&1 || true\n"
            "fi\n"
            "if systemctl cat xrdp.service >/dev/null 2>&1 && ! systemctl is-active --quiet xrdp; then\n"
            "  systemctl restart xrdp-sesman xrdp >/dev/null 2>&1 || systemctl restart xrdp >/dev/null 2>&1 || true\n"
            "fi\n"
            "for _ in $(seq 1 15); do\n"
            "  if ss -ltn 2>/dev/null | grep -q '127.0.0.1:5901 '; then echo homestack-screen-ok; break; fi\n"
            "  sleep 1\n"
            "done\n"
            "if systemctl cat xrdp.service >/dev/null 2>&1; then\n"
            "  for _ in $(seq 1 5); do\n"
            "    if ss -ltn 2>/dev/null | grep -q '127.0.0.1:3389 '; then echo homestack-rdp-ok; break; fi\n"
            "    sleep 1\n"
            "  done\n"
            "fi\n"
            "echo homestack-screen-checked\n"
        )
        try:
            out = self._run(["shell", "--workdir=/", name, "sudo", "bash", "-s"], stdin=script, timeout=60)
        except LimaError:
            return {"vnc": False, "rdp": False}
        return {"vnc": "homestack-screen-ok" in out, "rdp": "homestack-rdp-ok" in out}

    def set_hostname(self, name: str, host: str) -> None:
        """Set the hostname inside the VM, and keep it across reboots."""
        self._check_name(name)
        if not valid_hostname(host):
            raise LimaError("invalid hostname")
        short = host.split(".")[0]
        script = (
            "set -e\n"
            f"H='{host}'\n"
            "if command -v hostnamectl >/dev/null 2>&1; then hostnamectl set-hostname \"$H\"\n"
            "else echo \"$H\" > /etc/hostname; hostname \"$H\"; fi\n"
            # cloud-init would put Lima's name back on the next boot
            "mkdir -p /etc/cloud/cloud.cfg.d\n"
            "printf 'preserve_hostname: true\\n' > /etc/cloud/cloud.cfg.d/99-homestack-hostname.cfg\n"
            # so sudo and local tools can resolve the new name
            "if grep -q '^127\\.0\\.1\\.1' /etc/hosts; then\n"
            f"  sed -i 's/^127\\.0\\.1\\.1.*/127.0.1.1 {host} {short}/' /etc/hosts\n"
            f"else echo '127.0.1.1 {host} {short}' >> /etc/hosts; fi\n"
            "echo homestack-hostname-ok\n"
        )
        out = self._run(["shell", "--workdir=/", name, "sudo", "bash", "-s"], stdin=script, timeout=120)
        if "homestack-hostname-ok" not in out:
            raise LimaError("couldn't set the hostname")

    def run_command(self, name: str, command: str, timeout: int = 600) -> dict:
        """Run a shell command in the VM as the login user. Never raises on a non-zero exit."""
        self._check_name(name)
        if not command.strip() or len(command) > 20000 or "\x00" in command:
            raise LimaError("command is empty or too long")
        cmd = [self.cfg.limactl, "shell", "--workdir=/", name,
               "sudo", "-u", self.cfg.vm_user, "-i", "bash", "-s"]
        try:
            proc = subprocess.run(cmd, input=command, capture_output=True, text=True,
                                  timeout=timeout, check=False)
        except subprocess.TimeoutExpired as e:
            raise LimaError(f"command timed out after {timeout}s") from e
        limit = 64 * 1024  # keep responses small; the tail matters most

        def tail(t: str) -> str:
            return t if len(t) <= limit else "[...cut...]\n" + t[-limit:]

        return {"exit_code": proc.returncode, "stdout": tail(proc.stdout), "stderr": tail(proc.stderr)}

    def listening_ports(self, name: str) -> list[dict]:
        """TCP ports something is listening on inside the VM."""
        self._check_name(name)
        try:
            out = self._run(["shell", "--workdir=/", name, "sh", "-c",
                             "ss -ltnpH 2>/dev/null || ss -ltnH"], timeout=20)
        except LimaError:
            return []
        ports: dict[int, dict] = {}
        for line in out.splitlines():
            parts = line.split()
            if len(parts) < 4:
                continue
            addr = parts[3]
            port_s = addr.rsplit(":", 1)[-1]
            if not port_s.isdigit():
                continue
            port = int(port_s)
            proc = ""
            if "users:((" in line:
                proc = line.split('users:(("', 1)[-1].split('"', 1)[0]
            ports.setdefault(port, {"port": port, "address": addr.rsplit(":", 1)[0], "process": proc})
        return sorted(ports.values(), key=lambda p: p["port"])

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
