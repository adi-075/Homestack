"""Read-only access to each VM's folder for the Mac's owner, so "Show in Finder" works.

VMs live inside the hidden, non-admin `vmhost` user, whose home is closed to everyone else. This
opens exactly one thing, read-only, for exactly one person (the admin who installed Homestack):

- /Users/vmhost and its .lima folder: "search" only, i.e. pass through. Not list, not read,
  so the agent's settings, logs and Lima's SSH keys (.lima/_config) stay invisible.
- each VM's own folder (.lima/<vm>): list and read, never write or delete. New files inherit it.

Runs as vmhost, who owns these folders, so no admin rights are needed. macOS only.
"""

from __future__ import annotations

import logging
import os
import platform
import re
import subprocess
from pathlib import Path

log = logging.getLogger("homestack.sharing")

USER_RE = re.compile(r"^[A-Za-z0-9_][A-Za-z0-9_.-]{0,31}$")
DIR_ACE = "allow list,search,readattr,readextattr,readsecurity,file_inherit,directory_inherit"
FILE_ACE = "allow read,readattr,readextattr,readsecurity"


def _chmod(*args: str) -> bool:
    r = subprocess.run(["/bin/chmod", *args], capture_output=True, text=True, timeout=30)
    return r.returncode == 0


def _has_ace(path: Path, ace: str) -> bool:
    r = subprocess.run(["/bin/ls", "-led", str(path)], capture_output=True, text=True, timeout=30)
    return ace in r.stdout


def allow_pass_through(path: Path, owner: str) -> None:
    if path.is_dir() and not _has_ace(path, f"user:{owner} allow search"):
        _chmod("+a", f"user:{owner} allow search", str(path))


def share_folder(instance_dir: Path, owner: str) -> bool:
    """Give `owner` read-only access to one VM folder. Safe to run again (it resets our entries)."""
    if platform.system() != "Darwin" or not USER_RE.match(owner) or not instance_dir.is_dir():
        return False
    lima_home = instance_dir.parent
    if lima_home.name.startswith("_") or instance_dir.name.startswith("_"):
        return False  # never Lima's own config or cache folders
    allow_pass_through(lima_home.parent, owner)  # the vmhost home
    allow_pass_through(lima_home, owner)         # .lima
    ok = True
    for root, dirs, files in os.walk(instance_dir):
        for d in [root, *(os.path.join(root, x) for x in dirs)]:
            if os.path.islink(d):
                continue
            ok &= _chmod("-N", d) and _chmod("+a", f"user:{owner} {DIR_ACE}", d)
        for f in files:
            p = os.path.join(root, f)
            if os.path.islink(p) or not os.path.isfile(p):
                continue  # sockets and links: nothing to read
            ok &= _chmod("-N", p) and _chmod("+a", f"user:{owner} {FILE_ACE}", p)
        dirs[:] = [d for d in dirs if not os.path.islink(os.path.join(root, d))]
    if not ok:
        log.warning("couldn't share %s with %s", instance_dir, owner)
    return ok
