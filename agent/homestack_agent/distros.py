"""Linux distros Homestack can create, mapped to Lima templates.

family decides how the VM is set up (package manager, auto-updates, desktop).
desktop=True means the XFCE + VNC desktop option is offered for that distro.
"""

from __future__ import annotations

import platform
from dataclasses import asdict, dataclass


@dataclass(frozen=True)
class Distro:
    id: str
    name: str
    template: str  # Lima template name (without the template: prefix)
    family: str  # debian | fedora | rhel | arch | suse
    desktop: bool
    badge: str  # 1-2 letters shown in the app's badge
    color: str  # badge colour (hex)
    auto_updates: bool  # security updates install themselves
    apple_silicon: bool = True  # boots on Apple Silicon Macs (Lima's Arch image doesn't, as of Lima 2)
    image: str = ""  # official cloud image downloaded by Homestack (images.SOURCES) instead of a Lima template


DISTROS: dict[str, Distro] = {
    d.id: d
    for d in [
        Distro("ubuntu", "Ubuntu LTS", "ubuntu-lts", "debian", True, "U", "#E95420", True),
        Distro("debian", "Debian", "debian", "debian", True, "D", "#A80030", True),
        Distro("fedora", "Fedora", "fedora", "fedora", True, "F", "#3C6EB4", True),
        Distro("almalinux", "AlmaLinux", "almalinux", "rhel", False, "A", "#0F4266", True),
        Distro("centos", "CentOS Stream", "centos-stream", "rhel", False, "C", "#9C27B0", True),
        Distro("arch", "Arch Linux", "archlinux", "arch", True, "Ar", "#1793D1", False, apple_silicon=False),
        Distro("opensuse", "openSUSE Leap", "opensuse", "suse", False, "S", "#73BA25", False),
        # Kali's official generic cloud image (Lima has no Kali template). Rolling: no auto-updates.
        Distro("kali", "Kali Linux", "debian", "debian", True, "K", "#367BF0", False, image="kali"),
    ]
}

DEFAULT_DISTRO = "ubuntu"


@dataclass(frozen=True)
class DesktopStyle:
    id: str
    name: str
    min_memory_gib: float


# All work over VNC (X11). GNOME is left out: it wants a GPU and Wayland and is unreliable here.
DESKTOP_STYLES: dict[str, DesktopStyle] = {
    s.id: s
    for s in [
        DesktopStyle("xfce", "XFCE", 2.0),
        DesktopStyle("mate", "MATE", 2.0),
        DesktopStyle("lxqt", "LXQt", 2.0),
        DesktopStyle("kde", "KDE Plasma", 4.0),
    ]
}
DEFAULT_DESKTOP = "xfce"


def on_apple_silicon() -> bool:
    return platform.system() == "Darwin" and platform.machine() == "arm64"


def works_here(d: Distro) -> bool:
    """False for distros whose images don't boot on this kind of Mac."""
    return d.apple_silicon or not on_apple_silicon()


def catalog() -> list[dict]:
    """Distros that boot on this Mac."""
    return [asdict(d) for d in DISTROS.values() if works_here(d)]
