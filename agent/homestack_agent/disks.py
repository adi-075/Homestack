"""VM disk files: copy-on-write copies, safety checks, and .hsvm packages.

A Lima VM keeps its disk in its instance folder:
  Lima 2.1+:  disk      one standalone disk
  older:      basedisk  the distro image it was made from
              diffdisk  the VM's own disk (raw for Apple Virtualization, qcow2 on top of basedisk for QEMU)
Use main_disk() and single_disk_layout() instead of naming files directly.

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
    # Not APFS (or not macOS, e.g. tests): copy, skipping empty space so thin disks stay thin.
    sparse_copy(src, dst)


def sparse_copy(src: Path, dst: Path, block: int = 1024 * 1024) -> None:
    zero = bytes(block)
    size = src.stat().st_size
    with open(src, "rb") as fi, open(dst, "wb") as fo:
        while True:
            chunk = fi.read(block)
            if not chunk:
                break
            if chunk == zero[:len(chunk)]:
                fo.seek(len(chunk), os.SEEK_CUR)
            else:
                fo.write(chunk)
        fo.truncate(size)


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
    if base.stat().st_size > 0 and disk_info(base)["backing"]:
        raise DiskError("Refused: the base disk points at another file.")
    d = disk_info(diff)
    if d["backing"] and Path(d["backing"]).name != "basedisk":
        raise DiskError("Refused: the VM disk points at an unexpected file.")
    if d["virtual_gib"] > max_disk_gib + 1:
        raise DiskError(f"The VM disk is {d['virtual_gib']:.0f} GiB, over this host's limit of {max_disk_gib} GiB.")


def _lima_version(instance_dir: Path) -> tuple[int, int]:
    try:
        parts = (instance_dir / "lima-version").read_text().strip().lstrip("v").split(".")
        return int(parts[0]), int(parts[1])
    except (OSError, ValueError, IndexError):
        return (0, 0)


def single_disk_layout(instance_dir: Path) -> bool:
    """True when the instance uses Lima 2.1's single `disk` file."""
    if (instance_dir / "disk").exists():
        return True
    if (instance_dir / "diffdisk").exists():
        return False
    return _lima_version(instance_dir) >= (2, 1)


def main_disk(folder: Path) -> Path:
    """The VM's own disk in an instance (or staging) folder, whichever layout it uses."""
    d = folder / "disk"
    if d.exists():
        return d.resolve()  # may be a symlink to a legacy diffdisk
    return folder / "diffdisk"


def _has_backing(path: Path) -> bool:
    return is_qcow2(path) and bool(disk_info(path)["backing"])


def flatten_qcow2(src: Path, out: Path) -> None:
    """Copy a qcow2 overlay with its backing data merged in, so it stands alone."""
    qi = _qemu_img()
    if not qi:
        raise DiskError("qemu-img is needed for QEMU disks (brew install qemu).")
    r = subprocess.run([qi, "convert", "-O", "qcow2", str(src), str(out)], capture_output=True, text=True, timeout=3600)
    if r.returncode != 0:
        raise DiskError("Couldn't copy the disk: " + r.stderr.strip()[-200:])


def adopt_disks(src: Path, instance_dir: Path) -> None:
    """Put a VM's disk(s) from src (an instance, staging or snapshot folder) into a stopped or
    never-started Lima instance, in whichever layout that instance uses."""
    src_disk = main_disk(src)
    if single_disk_layout(instance_dir):
        target = instance_dir / "disk"
        for f in ("disk", "diffdisk", "basedisk"):
            (instance_dir / f).unlink(missing_ok=True)
        if _has_backing(src_disk):
            # Old QEMU layout (overlay on basedisk): rebase onto the copied base, then merge.
            tmp = instance_dir / ".import-base"
            cow_copy(src / "basedisk", tmp)
            ovl = instance_dir / ".import-overlay"
            cow_copy(src_disk, ovl)
            rebase_qcow2(ovl, tmp)
            flatten_qcow2(ovl, target)
            tmp.unlink(missing_ok=True)
            ovl.unlink(missing_ok=True)
        else:
            cow_copy(src_disk, target)
    else:
        for f in ("basedisk", "diffdisk"):
            (instance_dir / f).unlink(missing_ok=True)
        if (src / "basedisk").exists() and (src / "basedisk").stat().st_size > 0:
            cow_copy(src / "basedisk", instance_dir / "basedisk")
        cow_copy(src_disk, instance_dir / "diffdisk")
        if _has_backing(instance_dir / "diffdisk"):
            rebase_qcow2(instance_dir / "diffdisk", instance_dir / "basedisk")
    # A new machine identity, so two copies never look like the same Mac VM.
    (instance_dir / "vz-identifier").unlink(missing_ok=True)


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


# -- standard disk images (cloud images, VirtualBox, VMware, Hyper-V) ----------------------
IMAGE_EXTS = (".qcow2", ".img", ".raw", ".vmdk", ".vdi", ".vhdx", ".vhd", ".ova",
              ".tar.xz", ".tar.gz", ".tgz", ".txz")  # tarballs: one disk inside (Kali, Debian, Google cloud images)
TARBALL_EXTS = (".tar.xz", ".tar.gz", ".tgz", ".txz")
DISK_IN_TAR = (".raw", ".img", ".qcow2")
IMAGE_FORMATS = ("qcow2", "raw", "vmdk", "vdi", "vhdx", "vpc")
# VMDK descriptors can point at other files ("extents"); only single-file kinds are allowed.
SAFE_VMDK_TYPES = ("monolithicSparse", "streamOptimized")
EFI_ARM = b"BOOTAA64EFI"  # FAT short name of \EFI\BOOT\BOOTAA64.EFI (64-bit ARM)
EFI_X86 = b"BOOTX64 EFI"  # FAT short name of \EFI\BOOT\BOOTX64.EFI (Intel/AMD)
EFI_SCAN_BYTES = 4 * 1024**3  # the EFI partition sits near the start of the disk


def image_ext(filename: str) -> str:
    low = filename.lower()
    ext = next((e for e in TARBALL_EXTS if low.endswith(e)), Path(low).suffix)
    if ext not in IMAGE_EXTS:
        raise DiskError("Pick a disk image: " + ", ".join(IMAGE_EXTS) + ".")
    return ext


def extract_ova(ova: Path, dest: Path, max_bytes: int) -> Path:
    """An .ova is a tar of a VM description (.ovf) and its disk (.vmdk). Pull out the one disk."""
    try:
        with tarfile.open(ova, "r:") as tf:
            members = tf.getmembers()
            for m in members:
                if not m.isfile() or "/" in m.name.strip("./") or m.name.startswith(("/", "..")):
                    raise DiskError(f"Refused: unexpected item in the .ova ({m.name!r}).")
            disks_in = [m for m in members if m.name.lower().endswith(".vmdk")]
            if len(disks_in) != 1:
                raise DiskError("Homestack imports .ova files with exactly one disk.")
            m = disks_in[0]
            if m.size > max_bytes:
                raise DiskError("The disk inside the .ova is over the import limit.")
            out = dest / "disk.vmdk"
            src = tf.extractfile(m)
            with open(out, "wb") as f:
                shutil.copyfileobj(src, f, 4 * 1024 * 1024)
            return out
    except (tarfile.TarError, OSError) as e:
        raise DiskError("This isn't a valid .ova file.") from e


def extract_tar_disk(tarball: Path, dest: Path, max_bytes: int) -> Path:
    """Pull the one disk out of a compressed tarball (e.g. disk.raw in a cloud image .tar.xz).

    The listing is checked first: plain files only, no paths that leave the folder, exactly one disk.
    The disk is then extracted by itself with the system tar, which keeps empty space empty.
    """
    try:
        with tarfile.open(tarball, "r:*") as tf:
            members = tf.getmembers()
    except (tarfile.TarError, OSError) as e:
        raise DiskError("This isn't a valid .tar.xz / .tar.gz disk image.") from e
    for m in members:
        name = m.name[2:] if m.name.startswith("./") else m.name
        if m.isdir() and name in ("", "."):
            continue
        if not m.isfile() or name.startswith("/") or ".." in Path(name).parts:
            raise DiskError(f"Refused: unexpected item in the file ({m.name!r}).")
    disks_in = [m for m in members if m.isfile() and m.name.lower().endswith(DISK_IN_TAR)]
    if len(disks_in) != 1:
        raise DiskError("Homestack imports tarballs with exactly one disk (.raw, .img or .qcow2) inside.")
    m = disks_in[0]
    if m.size > max_bytes:
        raise DiskError("The disk inside is over the import limit.")
    dest.mkdir(parents=True, exist_ok=True)
    args = ["tar", "-xf", str(tarball), "-C", str(dest)]
    if platform.system() == "Darwin":
        args.insert(1, "-S")  # keep empty space empty (sparse)
    r = subprocess.run(args + [m.name], capture_output=True, text=True, timeout=3600)
    out = dest / (m.name[2:] if m.name.startswith("./") else m.name)
    if r.returncode != 0 or out.is_symlink() or not out.is_file():
        raise DiskError("Couldn't unpack the disk: " + r.stderr.strip()[-200:])
    return out


def probe_image(path: Path) -> dict:
    """Format and size of an untrusted disk image. Refuses images that point at other files."""
    qi = _qemu_img()
    if not qi:
        raise DiskError("Importing disk images needs QEMU's qemu-img on the host Mac (brew install qemu).")
    r = subprocess.run([qi, "info", "--output=json", "-U", str(path)], capture_output=True, text=True, timeout=120)
    if r.returncode != 0:
        raise DiskError("This file isn't a disk image Homestack can read.")
    info = json.loads(r.stdout)
    fmt = info.get("format")
    if fmt not in IMAGE_FORMATS:
        raise DiskError(f"Disk format '{fmt}' isn't supported.")
    if info.get("backing-filename") or info.get("full-backing-filename"):
        raise DiskError("Refused: this disk depends on another file. Export it as a single file first.")
    specific = (info.get("format-specific") or {}).get("data", {}) or {}
    if specific.get("data-file"):
        raise DiskError("Refused: the disk points at an external data file.")
    if fmt == "vmdk" and specific.get("create-type") not in SAFE_VMDK_TYPES:
        raise DiskError("Refused: this VMDK is split across several files. In VMware or VirtualBox, "
                        "export it as a single file (or as an .ova) first.")
    return {"format": fmt, "virtual_gib": int(info.get("virtual-size", 0)) / 1024**3}


def convert_to_raw(src: Path, fmt: str, out: Path) -> None:
    """Convert to a raw disk (sparse, so empty space stays free). The format is never guessed."""
    qi = _qemu_img()
    if not qi:
        raise DiskError("Importing disk images needs qemu-img (brew install qemu).")
    r = subprocess.run([qi, "convert", "-f", fmt, "-O", "raw", str(src), str(out)],
                       capture_output=True, text=True, timeout=3600)
    if r.returncode != 0:
        raise DiskError("Couldn't convert the disk: " + r.stderr.strip()[-200:])


def boot_arch(raw: Path) -> str | None:
    """Which kind of CPU the disk boots on, from its EFI bootloader: "aarch64", "x86_64" or None.

    Reads the start of the disk looking for the standard bootloader file names. Holes in sparse
    files read as zeros, so this is quick even for big disks.
    """
    found = set()
    tail = b""
    with open(raw, "rb") as f:
        read = 0
        while read < EFI_SCAN_BYTES:
            chunk = f.read(8 * 1024 * 1024)
            if not chunk:
                break
            read += len(chunk)
            buf = tail + chunk
            if EFI_ARM in buf:
                found.add("aarch64")
            if EFI_X86 in buf:
                found.add("x86_64")
            if "aarch64" in found:
                break
            tail = chunk[-16:]
    if "aarch64" in found:
        return "aarch64"
    return "x86_64" if "x86_64" in found else None


def grow_raw(path: Path, size_gib: int) -> None:
    """Make a raw disk bigger (sparse: no space used until the VM writes)."""
    want = int(size_gib) * 1024**3
    if path.stat().st_size < want:
        os.truncate(path, want)
