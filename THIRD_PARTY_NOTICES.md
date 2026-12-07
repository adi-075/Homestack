# Third-party notices

Homestack's own code is licensed under the GNU AGPL v3 (see [LICENSE](LICENSE)), with a commercial license also available ([COMMERCIAL.md](COMMERCIAL.md)). It depends on the projects below.
**None of them is bundled or redistributed in this repository.** They're installed on your Mac by Homebrew or pip
when you run the installer, under their own licenses.

| Project | Used for | License | Installed by |
|---|---|---|---|
| [Lima](https://github.com/lima-vm/lima) | Creating and running VMs | Apache-2.0 | Homebrew |
| [QEMU](https://www.qemu.org) | Optional VM engine | GPL-2.0 (some parts LGPL/BSD) | Homebrew |
| [Python](https://www.python.org) | Runs the agent | PSF License | Homebrew |
| [FastAPI](https://github.com/fastapi/fastapi) | Agent HTTP API | MIT | pip |
| [Uvicorn](https://github.com/encode/uvicorn) | Agent web server | BSD-3-Clause | pip |
| [Pydantic](https://github.com/pydantic/pydantic) | Data validation | MIT | pip |
| [WireGuard tools](https://www.wireguard.com) | Remote access (coming soon, off by default) | GPL-2.0 | Homebrew, only if enabled |

Homestack calls QEMU and WireGuard as separate programs and doesn't link to them, so their GPL licenses don't
apply to Homestack's code.

**Linux distributions.** VM images are downloaded by Lima straight from each distribution's official servers. Each
image is under its own licenses. Homestack doesn't host or change them.

**Apple frameworks.** The app uses SwiftUI, AppKit, Network and ServiceManagement from the macOS SDK. It shows SF Symbols
inside its interface, as Apple's license allows. The Homestack logo and icons are original artwork.

## Trademarks

Apple, Mac, macOS and Xcode are trademarks of Apple Inc., registered in the U.S. and other countries
and regions. Proxmox is a trademark of Proxmox Server Solutions GmbH. Linux® is the registered trademark of Linus
Torvalds in the U.S. and other countries. Ubuntu, Debian, Fedora, AlmaLinux, CentOS, Arch Linux, openSUSE, WireGuard
and Tailscale are trademarks of their respective owners. Distro badges in the app are simple letters and colors, not
official logos.

Homestack is an independent project. It is not affiliated with, sponsored by, or endorsed by any of these companies or projects.
