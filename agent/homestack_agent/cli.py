"""homestack-agent command line."""

from __future__ import annotations

import argparse
import asyncio
import hashlib
import logging
import os
import re
import secrets
import shutil
import socket
import sys
import threading
from pathlib import Path

from . import __version__
from .config import DEFAULT_CONFIG_PATH, ConfigError, load_config
from .validation import valid_pubkey

CONFIG_TEMPLATE = """\
# Homestack agent config. Owned by the vmhost user, mode 600.
# The API can never change this file.

token_sha256 = "{token_hash}"
host_token_sha256 = "{host_hash}"   # the menu bar app on the host Mac itself

# Public key that gets installed for the login user in every new VM.
# Use the key from your client Mac (Secretive / Secure Enclave keys work great).
authorized_key = "{key}"

listen_host = "127.0.0.1"   # loopback only, reached through SSH
listen_port = 7878
limactl = "{limactl}"
distros = ["ubuntu", "debian", "fedora", "almalinux", "centos", "arch", "opensuse", "kali"]
vm_type = "vz"               # default engine: "vz" (Apple Virtualization) or "qemu"
engines = ["vz", "qemu"]     # engines you can pick per VM (qemu needs: brew install qemu)
vm_user = "dev"
ssh_port_base = 60100        # VMs get 60100, 60101, ... (one per VM slot)
idle_stop_minutes = 30       # 0 turns auto-stop off
idle_cpu_pct = 5.0           # idle = nobody logged in AND average CPU below this
desktops = "auto"            # desktop VMs: "auto" = only on Macs with 16 GB+, 8+ cores, not a plain M1
pressure_stop = true         # when macOS runs low on memory, stop the least recently used idle VM
block_lan = true             # VMs can reach the internet but not your home network

[limits]
max_vms = 4
max_cpus = "auto"           # "auto": all cores but one (or a number)
max_memory_gib = "auto"     # "auto": the whole VM memory budget (or a number)
min_memory_gib = 0.5
max_disk_gib = 40
min_disk_gib = 5
total_memory_gib = "auto"   # all running VMs together. "auto" leaves macOS a quarter (at least 3 GB)
total_disk_gib = 120         # all VM disks together
min_free_disk_gib = 15       # keep this much free space on the Mac
desktop_min_memory_gib = 2.0
desktop_min_disk_gib = 15
max_snapshots = 10           # per VM; snapshots are APFS clones, so they start almost free
max_import_gib = 40          # biggest .hsvm file accepted for import
"""


def _new_token() -> tuple[str, str]:
    token = "hs_" + secrets.token_urlsafe(32)
    return token, hashlib.sha256(token.encode()).hexdigest()


def cmd_init(args) -> int:
    path = Path(args.config).expanduser()
    if path.exists() and not args.force:
        print(f"{path} already exists. Use --force to overwrite.", file=sys.stderr)
        return 1
    key = args.key.strip()
    if args.key.startswith("@"):
        key = Path(args.key[1:]).expanduser().read_text().strip()
    if not valid_pubkey(key):
        print("That doesn't look like an SSH public key (ssh-ed25519 / ecdsa-sha2-nistp256 ...).", file=sys.stderr)
        return 1
    limactl = shutil.which("limactl") or "/opt/homebrew/bin/limactl"
    host_hash = (args.host_token_sha256 or "").strip().lower()
    if host_hash and not re.fullmatch(r"[0-9a-f]{64}", host_hash):
        print("--host-token-sha256 must be 64 hex characters.", file=sys.stderr)
        return 1
    if args.token_sha256:
        # Preferred: the client Mac made the token and only sends its hash.
        token_hash = args.token_sha256.strip().lower()
        if not re.fullmatch(r"[0-9a-f]{64}", token_hash):
            print("--token-sha256 must be 64 hex characters.", file=sys.stderr)
            return 1
        token = None
    else:
        token, token_hash = _new_token()
    path.parent.mkdir(parents=True, exist_ok=True)
    os.chmod(path.parent, 0o700)
    fd = os.open(path, os.O_WRONLY | os.O_CREAT | os.O_TRUNC, 0o600)
    with os.fdopen(fd, "w") as f:
        f.write(CONFIG_TEMPLATE.format(token_hash=token_hash, host_hash=host_hash, key=key, limactl=limactl))
    print(f"Wrote {path}")
    if token:
        print("\nYour API token (shown once, paste it into the Homestack app):\n")
        print(f"    {token}\n")
    else:
        print("Using the token from your client Mac (only its hash is stored here).")
    return 0


def cmd_rotate_token(args) -> int:
    path = Path(args.config).expanduser()
    text = path.read_text()
    token, token_hash = _new_token()
    new = re.sub(r'^token_sha256\s*=\s*".*"$', f'token_sha256 = "{token_hash}"', text, flags=re.M)
    if new == text:
        print("token_sha256 line not found.", file=sys.stderr)
        return 1
    path.write_text(new)
    print(f"New token (restart the agent, then update the app):\n\n    {token}\n")
    return 0


def jump_key_line(cfg, pubkey: str) -> str:
    """authorized_keys line for the jump user. The lockdown lives on the key itself,
    so no sshd config file is needed:
      restrict          no shell, no TTY, no agent/X11 forwarding
      port-forwarding   ...except tunnels, and only to:
      permitopen        the agent, the VM SSH ports and the QEMU screen ports
      permitlisten      port 1 (can't be opened), so no reverse tunnels
      command           any command just exits
    """
    targets = [cfg.listen_port] + cfg.ssh_ports() + cfg.console_ports()
    opens = ",".join(f'permitopen="127.0.0.1:{p}"' for p in targets)
    return f'restrict,port-forwarding,{opens},permitlisten="127.0.0.1:1",command="/usr/bin/false" {pubkey.strip()}'


def cmd_jump_keys(args) -> int:
    """Print the authorized_keys line for the jump-only user."""
    cfg = load_config(Path(args.config).expanduser())
    key = args.key or cfg.authorized_key
    if not valid_pubkey(key):
        print("Not a valid SSH public key.", file=sys.stderr)
        return 1
    print(jump_key_line(cfg, key))
    return 0


def cmd_doctor(args) -> int:
    ok = True
    try:
        cfg = load_config(Path(args.config).expanduser())
        print(f"config      ok  ({args.config})")
    except ConfigError as e:
        print(f"config      FAIL  {e}")
        return 1
    lim = shutil.which(cfg.limactl) or (cfg.limactl if Path(cfg.limactl).exists() else None)
    print(f"limactl     {'ok' if lim else 'FAIL (brew install lima)'}")
    ok &= bool(lim)
    if os.geteuid() == 0:
        print("user        FAIL  don't run the agent as root")
        ok = False
    else:
        print(f"user        ok  (uid {os.geteuid()})")
    from .lima import engine_available

    for e in cfg.engines:
        label = "Apple Virtualization" if e == "vz" else "QEMU"
        print(f"engine      {e:<5} {'ok' if engine_available(e) else 'missing'}  ({label})")
    print(f"vm user     {cfg.vm_user}, idle stop {cfg.idle_stop_minutes} min "
          f"(below {cfg.idle_cpu_pct}% CPU), block LAN {cfg.block_lan}")
    print(f"ssh ports   {cfg.ssh_ports()[0]}-{cfg.ssh_ports()[-1]}")
    return 0 if ok else 1


def cmd_serve(args) -> int:
    import uvicorn

    from .api import create_app
    from .scheduler import Scheduler
    from .service import Service

    if os.geteuid() == 0:
        print("Refusing to run as root. Run as the unprivileged vmhost user.", file=sys.stderr)
        return 1
    try:
        cfg = load_config(Path(args.config).expanduser())
    except ConfigError as e:
        print(e, file=sys.stderr)
        return 1

    cfg.state_dir.mkdir(parents=True, exist_ok=True)
    logging.basicConfig(
        level=logging.INFO,
        format="%(asctime)s %(name)s %(levelname)s %(message)s",
        handlers=[logging.StreamHandler(), logging.FileHandler(cfg.state_dir / "agent.log")],
    )
    service = Service(cfg)
    service.tidy()
    Scheduler(service).start()
    # Existing VMs: open their folders to the owner (read-only) for Show in Finder. In the
    # background, so the agent answers right away.
    threading.Thread(target=service.share_all, name="hs-share", daemon=True).start()

    # Two doors, same brain:
    #  - TCP on 127.0.0.1 for the client Mac app (through the SSH tunnel, token required)
    #  - a Unix socket only vmhost can open, for the `homestack` command line
    sock_path = cfg.state_dir / "agent.sock"
    sock_path.unlink(missing_ok=True)
    os.chmod(cfg.state_dir, 0o700)
    # Bind the socket ourselves so it is owner-only from the first moment
    # (uvicorn would make it world-writable).
    usock = socket.socket(socket.AF_UNIX, socket.SOCK_STREAM)
    old_umask = os.umask(0o177)
    try:
        usock.bind(str(sock_path))
    finally:
        os.umask(old_umask)
    os.chmod(sock_path, 0o600)
    servers = [
        uvicorn.Server(uvicorn.Config(create_app(service), host=cfg.listen_host, port=cfg.listen_port,
                                      log_level="warning", proxy_headers=False)),
        uvicorn.Server(uvicorn.Config(create_app(service, local=True), fd=usock.fileno(), log_level="warning")),
    ]

    async def run_all():
        await asyncio.gather(*(srv.serve() for srv in servers))

    asyncio.run(run_all())
    return 0


def main(argv: list[str] | None = None) -> int:
    p = argparse.ArgumentParser(prog="homestack-agent", description="Homestack VM agent")
    p.add_argument("--version", action="version", version=__version__)
    p.add_argument("--config", default=str(DEFAULT_CONFIG_PATH))
    sub = p.add_subparsers(dest="cmd", required=True)

    s = sub.add_parser("init", help="write a config and print a new API token")
    s.add_argument("--key", required=True, help="SSH public key line, or @path/to/key.pub")
    s.add_argument("--token-sha256", help="hash of a token made by the Homestack app (recommended)")
    s.add_argument("--host-token-sha256", help="hash of the token for the menu bar app on this Mac")
    s.add_argument("--force", action="store_true")
    s.set_defaults(fn=cmd_init)

    s = sub.add_parser("serve", help="run the agent")
    s.set_defaults(fn=cmd_serve)

    s = sub.add_parser("rotate-token", help="replace the API token")
    s.set_defaults(fn=cmd_rotate_token)

    s = sub.add_parser("jump-keys", help="print the locked-down authorized_keys line for the jump user")
    s.add_argument("--key", help="defaults to the key in the config")
    s.set_defaults(fn=cmd_jump_keys)

    s = sub.add_parser("doctor", help="check the setup")
    s.set_defaults(fn=cmd_doctor)

    args = p.parse_args(argv)
    return args.fn(args)


if __name__ == "__main__":
    sys.exit(main())
