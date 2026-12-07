"""Linux distros Homestack can create, mapped to Lima templates.

family decides how the VM is set up (package manager, auto-updates, desktop).
desktop=True means the XFCE + VNC desktop option is offered for that distro.
"""

from __future__ import annotations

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


DISTROS: dict[str, Distro] = {
    d.id: d
    for d in [
        Distro("ubuntu", "Ubuntu LTS", "ubuntu-lts", "debian", True, "U", "#E95420", True),
        Distro("debian", "Debian", "debian", "debian", True, "D", "#A80030", True),
        Distro("fedora", "Fedora", "fedora", "fedora", True, "F", "#3C6EB4", True),
        Distro("almalinux", "AlmaLinux", "almalinux", "rhel", False, "A", "#0F4266", True),
        Distro("centos", "CentOS Stream", "centos-stream", "rhel", False, "C", "#9C27B0", True),
        Distro("arch", "Arch Linux", "archlinux", "arch", True, "Ar", "#1793D1", False),
        Distro("opensuse", "openSUSE Leap", "opensuse", "suse", False, "S", "#73BA25", False),
    ]
}

DEFAULT_DISTRO = "ubuntu"


def catalog() -> list[dict]:
    return [asdict(d) for d in DISTROS.values()]
