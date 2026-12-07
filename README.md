<p align="center">
  <img src="docs/assets/banner.svg" alt="Homestack: your own private cloud on any Mac" width="100%">
</p>

<p align="center">
  <a href="https://github.com/adi-075/Homestack/actions/workflows/ci.yml?query=branch%3Amain"><img alt="CI" src="https://github.com/adi-075/Homestack/actions/workflows/ci.yml/badge.svg?branch=main&event=push"></a>
  <a href="https://github.com/adi-075/Homestack/releases"><img alt="Release" src="https://img.shields.io/github/v/release/adi-075/Homestack?label=release&color=7B6CFF&cacheSeconds=3600"></a>
  <img alt="Status: alpha" src="https://img.shields.io/badge/status-alpha-orange">
  <img alt="macOS 13+" src="https://img.shields.io/badge/macOS-13%2B-111111">
  <img alt="Apple silicon" src="https://img.shields.io/badge/Apple%20silicon-native-6E8BFF">
  <a href="LICENSE"><img alt="License: MIT" src="https://img.shields.io/badge/license-MIT-2ea44f"></a>
</p>

<p align="center">
  <b>Turn any Mac into a small private cloud, and manage it from your menu bar.</b><br>
  A free, open-source, self-hosted <b>Proxmox alternative for macOS</b>: Linux virtual machines on Apple silicon,<br>
  using Apple Virtualization or QEMU, with schedules, patching and idle auto-stop. A homelab that keeps macOS as macOS.
</p>


<p align="center">
  <a href="docs/INSTALL.md"><b>Install</b></a> ·
  <a href="#features">Features</a> ·
  <a href="docs/SECURITY.md">Security</a> ·
  <a href="docs/TROUBLESHOOTING.md">Troubleshooting</a> ·
  <a href="docs/PROXMOX.md">Coming from Proxmox</a> ·
  <a href="CHANGELOG.md">Changelog</a>
</p>

<p align="center">
  <img src="docs/assets/preview.svg" width="400" alt="The Homestack menu (illustration)">
</p>

---

## Project status: please read

Homestack is **early software (v0.5.0, alpha)** made by one developer. Here's exactly where it stands:

| | |
|---|---|
| ✅ **Tested on real hardware** | An 8 GB M1 Mac as host and a second Mac as client, macOS 15+, home Wi-Fi, Ubuntu server VMs on Apple Virtualization |
| 🧪 **Built and unit-tested, not yet tried on real hardware** | Debian, Fedora, AlmaLinux, CentOS Stream, Arch and openSUSE VMs; desktop VMs; the QEMU engine; patch schedules |
| 🔜 **Coming soon** | Reaching your host Mac from outside your home (WireGuard and Tailscale modes are built but switched off until they're tested); signed downloads; automatic updates |
| 📵 **No telemetry** | Homestack sends nothing anywhere. It only talks to your own host Mac and, when you create a VM, downloads the distro's image (via Lima). |
| 🧰 **Build from source** | There's no signed download yet ([why](#why-build-from-source)). Building takes one command and about a minute. |

Found a bug? [Open an issue](https://github.com/adi-075/Homestack/issues/new/choose). That's the fastest way to make this better.

## Why Homestack?

You have a spare Mac sitting idle: a desktop, an older laptop, anything with Apple silicon. You want a **homelab**: a few **Linux VMs** for Docker, dev boxes, k3s, Pi-hole or
class projects. Your options were to wipe macOS and install Proxmox, or to juggle VM apps and command lines yourself.

Homestack is the middle path. The host Mac stays a normal Mac, and you get **one-click Linux VMs**, a native
**menu bar app**, **SSH and VS Code Remote** access, desktop VMs over **Screen Sharing**, and sensible security
defaults. No cloud account, no subscription, no telemetry.

**Good for:** self-hosting, homelab beginners, students learning Linux, developers who want throwaway dev
environments, and anyone with a spare Apple silicon Mac.

## Features

<table>
<tr>
<td width="50%" valign="top"><img src="docs/assets/icons/vms.svg" width="28" align="left">&nbsp;<b>One-click VMs</b><br>Pick a size (CPU, memory, disk) and go. Images download automatically the first time.</td>
<td width="50%" valign="top"><img src="docs/assets/icons/distros.svg" width="28" align="left">&nbsp;<b>Seven distros</b><br>Ubuntu, Debian, Fedora, AlmaLinux, CentOS Stream, Arch and openSUSE, each with its own badge.</td>
</tr>
<tr>
<td valign="top"><img src="docs/assets/icons/desktop.svg" width="28" align="left">&nbsp;<b>Servers and desktops</b><br>SSH servers, or a light XFCE desktop opened with macOS Screen Sharing.</td>
<td valign="top"><img src="docs/assets/icons/terminal.svg" width="28" align="left">&nbsp;<b>Engine per VM</b><br>Apple Virtualization (fastest) or QEMU (most flexible), chosen per VM.</td>
</tr>
<tr>
<td valign="top"><img src="docs/assets/icons/schedule.svg" width="28" align="left">&nbsp;<b>Schedules</b><br>"Create lab at 9 AM on weekdays", "stop everything at midnight". They run on the host Mac, so your laptop can sleep.</td>
<td valign="top"><img src="docs/assets/icons/idle.svg" width="28" align="left">&nbsp;<b>Smart idle stop</b><br>Nobody logged in <i>and</i> low CPU for 30 minutes means the VM stops and frees its RAM. Unattended builds keep running.</td>
</tr>
<tr>
<td valign="top"><img src="docs/assets/icons/update.svg" width="28" align="left">&nbsp;<b>Patching built in</b><br>Most distros install security updates on their own. One click (or a weekly window) updates any VM.</td>
<td valign="top"><img src="docs/assets/icons/shield.svg" width="28" align="left">&nbsp;<b>Contained by design</b><br>VMs run as a separate non-admin user, with no shared folders and no open ports. <a href="docs/SECURITY.md">Security model →</a></td>
</tr>
<tr>
<td valign="top"><img src="docs/assets/icons/footprint.svg" width="28" align="left">&nbsp;<b>Tiny footprint</b><br>Everything lives in one hidden user and one app folder, and one command removes it all. <a href="#what-homestack-puts-on-your-macs">Full list →</a></td>
<td valign="top"><img src="docs/assets/icons/wifi.svg" width="28" align="left">&nbsp;<b>Two menus</b><br>A menu on the Mac you work from and a host menu on the host Mac, plus a <code>homestack</code> command line and an optional web page.</td>
</tr>
</table>

## How it works

```mermaid
flowchart LR
    subgraph ClientMac["💻 Client Mac"]
      App["Homestack menu"]
      Term["Terminal · VS Code<br/>Screen Sharing"]
    end
    subgraph HostMac["🖥️ Host Mac"]
      Jump["hsjump<br/>(tunnels only)"]
      Agent["homestack-agent<br/>scheduler · usage tracker<br/>non-admin user"]
      VMs["VMs<br/>Apple VZ or QEMU (via Lima)"]
      Host["Host menu · homestack CLI"]
    end
    App -- "SSH over home Wi-Fi" --> Jump --> Agent --> VMs
    Term -- "SSH" --> Jump --> VMs
    Host -- "this Mac only" --> Agent
```

The agent never listens on the network. Your client Mac reaches it through SSH as a locked-down
jump user that can only open tunnels to the agent and to the VMs. [Architecture →](docs/ARCHITECTURE.md)

## Requirements

| | Host Mac | Client Mac |
|---|---|---|
| Hardware | Any Mac, desktop or laptop. Apple silicon recommended (M1 or later), 8 GB+ RAM, 40 GB+ free disk. A laptop host should stay plugged in and awake. | Any Mac |
| macOS | 13 Ventura or later | 13 Ventura or later |
| Tools | [Homebrew](https://brew.sh) (the installer offers to install it) | Apple Command Line Tools (`xcode-select --install`) |
| Network | Same home Wi-Fi/LAN as the client Mac, Remote Login on | |

## Install

The short version (full guide with screenshots-in-words: **[docs/INSTALL.md](docs/INSTALL.md)**):

```bash
# 1. On your client Mac
git clone https://github.com/adi-075/Homestack.git ~/Developer/Homestack
cd ~/Developer/Homestack/app && ./scripts/bundle.sh --install && open /Applications/Homestack.app
```

2. Click the menu bar icon, then **Start the guided tour**. It makes your keys, gives you **one command
   to paste on the host Mac**, pairs the two Macs, and tests the connection.

On the host Mac that command runs `host/install.sh`, which checks the Mac, installs what's missing
(Lima, Python, QEMU), sets Homestack up, double-checks everything with a ✓ / ! / ✗ report, and prints a
pairing code for the tour.

> Keep the folder in `~/Developer`, not on an iCloud-synced Desktop or Documents. The scripts warn you if it is.

## Using it

- **Client Mac menu:** create, start, stop and delete VMs; open a shell in Terminal or VS Code; view desktop
  VMs in Screen Sharing; install updates; manage schedules.
- **Host menu:** install the app on the host Mac too, and it shows a **host menu** with memory and disk use,
  macOS memory pressure, all VMs, **Stop all**, **Install updates on all**, **Restart agent**, and one-click
  **Health check / Repair / Update**.
- **Command line on the host Mac:**

```text
$ alias homestack='sudo -u vmhost -H /Users/vmhost/homestack/venv/bin/homestack'
$ homestack ls
NAME            STATUS    DISTRO    KIND     ENGINE  CPU    RAM   DISK  SSH
web1            Running   ubuntu    server   vz        2     2G    20G  127.0.0.1:60100
$ homestack top                     # live CPU, memory and who's connected
$ homestack create lab --distro fedora --cpus 2 --mem 2 --disk 20 [--desktop] [--engine qemu]
$ homestack update --all --reboot   # patch every running VM
```

## Updating

```bash
./update.sh   # run on each Mac: updates that side and keeps your VMs and settings
```

The menu tells you when the two Macs are on different versions. Automatic updates from GitHub are planned
([docs/UPDATES.md](docs/UPDATES.md)). Something off? `./host/install.sh --repair` checks everything and fixes
what it safely can.

## What Homestack puts on your Macs

**Host Mac:** two hidden users (`vmhost` holds the agent and every VM, disk, setting and log; `hsjump` holds one
key file), plus one startup file at `/Library/LaunchDaemons/dev.homestack.agent.plist`. Nothing goes into
`/opt`, `/usr/local` or `/etc`, and your own account is never touched.

**Client Mac:** the app, one folder (`~/Library/Application Support/Homestack`) and two Keychain items. One line in
`~/.ssh/config` is added only if you turn it on.

**Removing it:** `sudo ./host/uninstall-host.sh` on the host Mac, and **Settings → Remove Homestack from this Mac**
on the client Mac.

## Why build from source?

Apps downloaded from the internet must be signed with an Apple **Developer ID** and **notarized** to open
normally. That needs a paid Apple Developer Program membership, which this project doesn't have yet. An app you
build yourself on your own Mac isn't affected, so building from source is the smooth path for now. Signed,
notarized downloads are on the roadmap.

## FAQ

<details><summary><b>Apple Virtualization or QEMU?</b></summary>
Apple Virtualization unless you need something only QEMU does. It's faster and lighter.
</details>
<details><summary><b>Can I reach my VMs from outside my home?</b></summary>
Not yet. WireGuard (straight to your host Mac, no third-party servers) and Tailscale modes are built and will be
switched on once they're tested.
</details>
<details><summary><b>Windows or macOS guests?</b></summary>
Not yet. Linux only for now.
</details>
<details><summary><b>Which distros update themselves?</b></summary>
Ubuntu, Debian, Fedora, AlmaLinux and CentOS Stream. Arch and openSUSE update with <b>Install updates</b> or a patch schedule.
</details>
<details><summary><b>Why does a VM need 10-20 GB of disk?</b></summary>
It doesn't use that much right away. Disks are thin: a fresh Ubuntu server uses about 2-3 GB, and the size you pick is
a ceiling. The budget counts ceilings so VMs can never fill your Mac.
</details>
<details><summary><b>Is this affiliated with Apple, Proxmox or any distro?</b></summary>
No. See <a href="THIRD_PARTY_NOTICES.md">trademarks and third-party notices</a>.
</details>

## Roadmap

- [ ] Remote access: WireGuard and Tailscale modes (built, being tested)
- [ ] Signed and notarized downloads + Homebrew cask
- [ ] Automatic updates from GitHub ([plan](docs/UPDATES.md))
- [ ] Snapshots and "reset to fresh"
- [ ] Templates (Docker, k3s, dev boxes)
- [ ] Backups to an external drive

## How Homestack is made

Homestack is designed, tested and maintained by [Aditya](https://github.com/adi-075) (adi-075).
Much of the code and documentation was written with help from **[Claude](https://claude.ai)**, Anthropic's AI
assistant. Commits it helped with are marked `Co-authored-by: Claude`. Every change is reviewed and tested on real
Macs before it's released, and the [project status](#project-status-please-read) table says exactly what has and hasn't been tested.

## Contributing and support

Bug reports, ideas and pull requests are welcome: see [CONTRIBUTING.md](CONTRIBUTING.md) and
[SUPPORT.md](SUPPORT.md). Security issues: please follow [SECURITY.md](SECURITY.md) instead of opening a public issue.
Homestack started as a way to put one spare Mac to good use. If it helps you too, I'd love to hear how you're
using it in [Discussions](https://github.com/adi-075/Homestack/discussions). Forks and improvements are always welcome.

## License and trademarks

Homestack is [MIT licensed](LICENSE). It runs on other open-source projects, listed with their licenses in
[THIRD_PARTY_NOTICES.md](THIRD_PARTY_NOTICES.md).

Apple, Mac and macOS are trademarks of Apple Inc., registered in the U.S. and other countries and
regions. Proxmox is a trademark of Proxmox Server Solutions GmbH. Linux is a registered trademark of Linus Torvalds.
Distribution names belong to their owners. Homestack is an independent project, not affiliated with or endorsed by
any of them.
