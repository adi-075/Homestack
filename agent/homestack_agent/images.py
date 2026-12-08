"""Official cloud images that Lima has no template for (Kali Linux).

The image comes from the distro's own server over HTTPS, its SHA-256 is checked against the
distro's published SHA256SUMS before anything uses it, and it's kept in a cache so the next VM
starts from the same file without downloading again. Downloads run as the non-admin vmhost user.
"""

from __future__ import annotations

import hashlib
import logging
import os
import re
import urllib.request
from dataclasses import dataclass
from pathlib import Path

log = logging.getLogger("homestack.images")


class ImageError(Exception):
    pass


@dataclass(frozen=True)
class Source:
    base: str     # folder holding SHA256SUMS and the images; "current" tracks the latest release
    pattern: str  # regex for the image file name; {arch} is arm64 or amd64


SOURCES = {
    "kali": Source("https://kali.download/cloud-images/current/",
                   r"kali-linux-[0-9.]+-cloud-genericcloud-{arch}\.tar\.xz"),
}
USER_AGENT = "Homestack (https://github.com/adi-075/Homestack)"
MAX_BYTES = 4 * 1024**3


def _get(url: str, timeout: int = 60):
    if not url.startswith("https://"):
        raise ImageError("Refused: images are only downloaded over HTTPS.")
    req = urllib.request.Request(url, headers={"User-Agent": USER_AGENT})
    return urllib.request.urlopen(req, timeout=timeout)  # noqa: S310 - https only, checked above


def latest(source: str, arch: str) -> tuple[str, str]:
    """(file name, sha256) of the newest image for this CPU, from the distro's SHA256SUMS."""
    src = SOURCES[source]
    deb_arch = {"aarch64": "arm64", "arm64": "arm64", "x86_64": "amd64", "amd64": "amd64"}[arch]
    want = re.compile(r"^([0-9a-f]{64})\s+\*?(" + src.pattern.format(arch=deb_arch) + r")$")
    with _get(src.base + "SHA256SUMS") as r:
        sums = r.read(64 * 1024).decode("utf-8", "replace")
    for line in sums.splitlines():
        m = want.match(line.strip())
        if m:
            return m.group(2), m.group(1)
    raise ImageError(f"Couldn't find a {deb_arch} image in {src.base}SHA256SUMS.")


def fetch(source: str, arch: str, cache: Path, progress=None) -> Path:
    """Download (or reuse) the newest verified image. Returns its path in the cache."""
    name, sha = latest(source, arch)
    cache.mkdir(parents=True, exist_ok=True)
    os.chmod(cache, 0o700)
    final = cache / name
    if final.exists() and _sha256(final) == sha:
        return final
    for old in cache.glob("*"):  # one image per source is enough
        old.unlink(missing_ok=True)
    part = cache / (name + ".partial")
    h = hashlib.sha256()
    done = 0
    with _get(SOURCES[source].base + name, timeout=120) as r, open(part, "wb") as f:
        total = int(r.headers.get("Content-Length") or 0)
        while True:
            chunk = r.read(4 * 1024 * 1024)
            if not chunk:
                break
            done += len(chunk)
            if done > MAX_BYTES:
                part.unlink(missing_ok=True)
                raise ImageError("Refused: the download is far bigger than expected.")
            h.update(chunk)
            f.write(chunk)
            if progress and total:
                progress(done, total)
    if h.hexdigest() != sha:
        part.unlink(missing_ok=True)
        raise ImageError("The download didn't match its published checksum, so it wasn't used. Try again.")
    os.replace(part, final)
    return final


def _sha256(path: Path) -> str:
    h = hashlib.sha256()
    with open(path, "rb") as f:
        for chunk in iter(lambda: f.read(4 * 1024 * 1024), b""):
            h.update(chunk)
    return h.hexdigest()
