"""VM disk files: copy-on-write copies, safety checks, and .hsvm packages.

A Lima VM keeps its disks in its instance folder:
  basedisk  the distro image it was made from
  diffdisk  the VM's own disk (raw for Apple Virtualization, qcow2 for QEMU)

Snapshots, clones and exports copy these with APFS clones (`cp -c`), which are
instant and take no extra space until the VM writes new data.

Everything here treats disk files from other people as untrusted:
- .hsvm archives may only contain three plain files, checked before extracting.
- qcow2 disks must not point at any other file (backing files or data files
  could otherwise read files from the host Mac into the VM).
"""

from __future__ import annotations

import json
import os
import platform
import re
import shutil
import subprocess
import tarfile
from pathlib import Path

HSVM_FORMAT = 1
HSVM_FILES = ("homestack.json", "basedisk", "diffdisk")
QCOW2_MAGIC = b"QFI\xfb"


class DiskError(Exception):
    pass


def cow_copy(src: Path, dst: Path) -> None:
    """Copy a file as an APFS clone when possible (instant, shares blocks)."""
    dst.parent.mkdir(parents=True, exist_ok=True)
    if platform.system() == "Darwin":
        r = subprocess.run(["/bin/cp", "-c", str(src), str(dst)], capture_output=True, text=True)
        if r.returncode == 0:
            return
    # Not APFS (or not macOS, e.g. tests): a normal copy.
    shutil.copyfile(src, dst)


def allocated_gib(path: Path) -> float:
    """Space really used on disk (thin and cloned files use less than their size)."""
    total = 0
    paths = [path] if path.is_file() else [p for p in path.rglob("*") if p.is_file()]
    for p in paths:
        try:
            total += p.stat().st_blocks * 512
        except (OSError, AttributeError):
            total += p.stat().st_size
    return round(total / 1024**3, 2)


def is_qcow2(path: Path) -> bool:
    with open(path, "rb") as f:
        return f.read(4) == QCOW2_MAGIC


def _qemu_img() -> str | None:
    return shutil.which("qemu-img") or next(
        (p for p in ("/opt/homebrew/bin/qemu-img", "/usr/local/bin/qemu-img") if os.path.exists(p)), None)


def disk_info(path: Path) -> dict:
    """Format and virtual size. Refuses qcow2 files that reference other files."""
    if not is_qcow2(path):
        return {"format": "raw", "virtual_gib": path.stat().st_size / 1024**3, "backing": None}
    qi = _qemu_img()
    if not qi:
        raise DiskError("This disk is in qcow2 format, which needs QEMU's qemu-img to check (brew install qemu).")
    r = subprocess.run([qi, "info", "--output=json", "-U", str(path)], capture_output=True, text=True, timeout=60)
    if r.returncode != 0:
        raise DiskError("qemu-img couldn't read the disk.")
    info = json.loads(r.stdout)
    data_file = (info.get("format-specific") or {}).get("data", {}).get("data-file")
    if data_file:
        raise DiskError("Refused: the disk points at an external data file.")
    return {"format": info.get("format", "qcow2"),
            "virtual_gib": int(info.get("virtual-size", 0)) / 1024**3,
            "backing": info.get("backing-filename")}


def rebase_qcow2(diff: Path, base: Path) -> None:
    """Point a qcow2 overlay at the base disk in its new folder (metadata only)."""
    qi = _qemu_img()
    if not qi:
        raise DiskError("qemu-img is needed for QEMU disks (brew install qemu).")
    base_fmt = "qcow2" if is_qcow2(base) else "raw"
    r = subprocess.run([qi, "rebase", "-u", "-b", str(base), "-F", base_fmt, str(diff)],
                       capture_output=True, text=True, timeout=120)
    if r.returncode != 0:
        raise DiskError("qemu-img rebase failed: " + r.stderr.strip()[-200:])


def check_disks(folder: Path, max_disk_gib: int) -> None:
    """Validate a basedisk + diffdisk pair before a VM is allowed to use them."""
    base, diff = folder / "basedisk", folder / "diffdisk"
    b = disk_info(base)
    if b["backing"]:
        raise DiskError("Refused: the base disk points at another file.")
    d = disk_info(diff)
    if d["backing"] and Path(d["backing"]).name != "basedisk":
        raise DiskError("Refused: the VM disk points at an unexpected file.")
    if d["virtual_gib"] > max_disk_gib + 1:
        raise DiskError(f"The VM disk is {d['virtual_gib']:.0f} GiB, over this host's limit of {max_disk_gib} GiB.")


def adopt_disks(src: Path, instance_dir: Path) -> None:
    """Put a basedisk + diffdisk pair into a (stopped or never-started) Lima instance."""
    for f in ("basedisk", "diffdisk"):
        target = instance_dir / f
        if target.exists():
            target.unlink()
        cow_copy(src / f, target)
    # A new machine identity, so two copies never look like the same Mac VM.
    (instance_dir / "vz-identifier").unlink(missing_ok=True)
    if is_qcow2(instance_dir / "diffdisk"):
        rebase_qcow2(instance_dir / "diffdisk", instance_dir / "basedisk")


# -- .hsvm packages -------------------------------------------------------------------
NAME_RE = re.compile(r"^[a-z][a-z0-9-]{0,31}-\d{8}-\d{6}\.hsvm$")


def pack(staging: Path, out: Path) -> None:
    """Write staging/{homestack.json,basedisk,diffdisk} to a gzip tar (sparse-aware tar)."""
    out.parent.mkdir(parents=True, exist_ok=True)
    tmp = out.with_suffix(".partial")
    r = subprocess.run(["tar", "-czf", str(tmp), "-C", str(staging), *HSVM_FILES],
                       capture_output=True, text=True)
    if r.returncode != 0:
        tmp.unlink(missing_ok=True)
        raise DiskError("Couldn't write the export: " + r.stderr.strip()[-200:])
    os.chmod(tmp, 0o600)
    os.replace(tmp, out)


def inspect_package(path: Path) -> dict:
    """List the archive without extracting. Only three plain files are allowed."""
    try:
        with tarfile.open(path, "r:gz") as tf:
            members = tf.getmembers()
            seen = set()
            for m in members:
                name = m.name[2:] if m.name.startswith("./") else m.name
                if name not in HSVM_FILES or name in seen or not m.isfile():
                    raise DiskError(f"Refused: unexpected item in the file ({m.name!r}).")
                seen.add(name)
            if seen != set(HSVM_FILES):
                raise DiskError("This isn't a Homestack VM file (missing parts).")
            meta_member = next(m for m in members if m.name.endswith("homestack.json"))
            if meta_member.size > 64 * 1024:
                raise DiskError("Refused: the settings part is too large.")
            meta = json.loads(tf.extractfile(meta_member).read())
            sizes = {(m.name[2:] if m.name.startswith("./") else m.name): m.size for m in members}
    except (tarfile.TarError, OSError, json.JSONDecodeError) as e:
        raise DiskError("This isn't a valid Homestack VM file.") from e
    if not isinstance(meta, dict) or meta.get("format") != HSVM_FORMAT:
        raise DiskError("This VM file was made by a newer or unknown version of Homestack.")
    return {"meta": meta, "sizes": sizes}


def unpack(path: Path, dest: Path) -> None:
    """Extract an archive that inspect_package() already approved."""
    dest.mkdir(parents=True, exist_ok=True)
    args = ["tar", "-xzf", str(path), "-C", str(dest)]
    if platform.system() == "Darwin":
        args.insert(1, "-S")  # recreate holes, so thin disks stay thin
    r = subprocess.run(args + list(HSVM_FILES), capture_output=True, text=True)
    if r.returncode != 0:
        raise DiskError("Couldn't unpack the VM file: " + r.stderr.strip()[-200:])
    for f in HSVM_FILES:
        p = dest / f
        if p.is_symlink() or not p.is_file():
            raise DiskError("Refused: the VM file didn't unpack as plain files.")
