# Changelog

All notable changes are listed here. The format follows [Keep a Changelog](https://keepachangelog.com),
and versions follow [Semantic Versioning](https://semver.org).

## [Unreleased]

### Added
- **The Homestack window** (menu → **Open**): VMs on the left; on the right, **Open Screen**, Terminal, Start/Stop,
  live CPU and memory, network details (SSH command, hostname, shared-network name), ports and snapshots.
  Homestack shows a Dock icon only while it's open. It replaces the Resource Monitor window.
- **See and free disk space** (window → **Storage & memory**): space per VM, downloaded distro images, exports and
  import leftovers, and one button to free what isn't needed. VMs and snapshots are never touched. Leftovers
  from interrupted imports are also cleared when the agent starts.
- **Desktop VMs open their screen after Start**, not just after they're made.
- **Omarchy, set up in UTM** (window → **Omarchy (in UTM)**): Homestack downloads Omarchy's official ARM
  installer, checks its SHA-256, then makes and starts a GPU-accelerated VM in UTM. Omarchy's Hyprland needs
  3D graphics, which UTM can give it. Macs with 16 GB+ and 8+ cores only.
- **Remote Desktop for desktop VMs:** with FreeRDP installed (`brew install freerdp`), desktops open over RDP,
  already logged in: smoother than VNC, no tearing, and the desktop resizes to your window. Falls back to
  Windows App or Jump Desktop, then Screen Sharing. VNC's screen is now 16:10 to match Mac screens.
- **QEMU VMs share their real screen** (VM ⋯ → View VM screen): boot messages, login screen and any desktop,
  even while a VM is still starting. Works from another Mac through the tunnel (it now allows screen ports).
- **Kali Linux** as a built-in distro, server or desktop, from Kali's official ARM64 cloud image (downloaded
  once over HTTPS and checked against Kali's published SHA256SUMS).
- Disk image import also takes `.tar.xz` / `.tar.gz` cloud images (one disk inside), as Kali, Debian and Google ship them.
- **Show in Finder** for VMs on the Mac that runs them. Read-only, and only each VM's own folder.
- **Desktop VMs open by themselves** in Screen Sharing when they finish setting up.
- **Hostnames:** set a VM's hostname when you create it, or change it later (VM ⋯ → Change hostname…). It stays after restarts.
- **Progress while VMs are made:** the row shows the current step and minutes so far, like "Installing the XFCE desktop · 12 min".
- **Import standard disk images:** cloud images (`.qcow2`, `.img`, `.raw`) and VirtualBox, VMware and Hyper-V disks
  (`.vdi`, `.vmdk`, `.vhdx`, `.vhd`, `.ova`). Homestack checks and converts the disk, and says clearly when one
  can't work (Intel-only, no UEFI bootloader, or no cloud-init).
- **Desktop styles:** XFCE, MATE, LXQt or KDE Plasma (4 GB+) for desktop VMs on Ubuntu, Debian and Fedora.
- **Simpler docs:** a 3-step start in the README, a shorter install guide, a new
  [How to use Homestack](docs/GUIDE.md) page, and a quick-fix table in Troubleshooting.
- **VM sizes follow your Mac.** Homestack reads the host Mac's memory and cores. VMs can use all
  cores but one, and memory up to what macOS can spare (a quarter is kept, at least 3 GB:
  8 GB → 5, 16 GB → 12, 32 GB → 24). Existing installs switch over on update unless you changed those numbers.
- Automatic update checks: Homestack asks GitHub every few hours and, when `main` has new
  changes, asks before updating. **Update Now** runs `./update.sh` in Terminal, so you see it
  and type your password yourself on the Mac that runs your VMs. Also **Check for updates…**
  in the menu, and a switch in Settings.
- **Use a host Mac's VMs from anywhere with Tailscale**, including desktop screens in Screen Sharing. No router
  changes. At home, Homestack still connects directly. Switch in the tour or Settings → Connect.
- **Find** button that looks up the host Mac's Tailscale name (read-only; never changes Tailscale settings).
- The installer checks that Tailscale is installed when you choose `--mode tailscale`.

### Changed
- Desktop VMs are offered only on Macs with 16 GB+ memory, 8+ cores, and newer than a plain M1, since
  desktops are heavy. Existing desktop VMs keep working. Override with `desktops = "on"` or `"off"` in the agent config.
- Docs make clear that a second Mac is optional.

### Fixed
- Remote Desktop with FreeRDP showed xrdp's login box instead of logging in. FreeRDP only reads a piped
  password when the server asks, and xrdp never asks. Homestack now pipes all of FreeRDP's arguments, the
  password included (still never on the command line), and opens Screen Sharing if FreeRDP fails to start.
- "Slow down." while creating a VM: the menu now checks only the job every 2 seconds (full refresh every 6),
  the agent allows more requests per minute, and a rate-limit reply is retried quietly instead of shown.
- New VM showed only Ubuntu (and one engine) if loading the list failed once; it now retries.
- New VM window opened too short to show sizes and the Create button.
- VMs made outside Homestack (e.g. with `limactl` directly) are now labeled, since shells and screens can't reach them.
- Desktop VMs failed to create on newer Ubuntu, which moved `vncpasswd` into the `tigervnc-tools` package.
- When creating a VM fails, the menu now says why and keeps the message until you close it
  (it used to vanish, so the VM seemed to disappear for no reason).
- The memory guard stopped VMs too eagerly on 8 GB Macs, even one you had just created. It now
  acts only on critical memory pressure lasting about 3 minutes and spares VMs used in the last 15 minutes.
- Keychain no longer asks for your password after every update: builds are signed with a local key
  that stays the same (made once, kept in your login keychain). It asks one last time after this update.
- A VM could show "Starting…" until you restarted Homestack. That happened when the agent restarted
  mid-job (for example during an update) and forgot the job. The menu now notices and shows the VM's real state.
- **Faster VM setup:** the package list is refreshed once instead of 4–5 times, desktop and screen packages
  install in one pass, optional extras are skipped, and Fedora downloads in parallel. Arch no longer runs a
  full system upgrade before every package.
- **Faster menu:** it asks the host Mac for everything at once (one round trip instead of five).
- "Couldn't reach the screen": the agent now checks the screen is really up inside the VM (and restarts it if
  it stopped) before Screen Sharing opens. Before, only the local end of the connection was checked.
- KDE Plasma desktops failed on Ubuntu 26.04 (and Fedora 42+), whose Plasma no longer installs the X11
  session that screen sharing needs. Homestack now adds it.
- New VMs show up in the menu right away, with what's happening and a progress bar while an image downloads
  (Kali) or a disk unpacks. Before, nothing appeared until the VM existed, so it looked like nothing was happening.
- The menu left an empty see-through area below itself after it got shorter (a VM deleted, a message closed).
  It now always fits its content.
- Error messages skip Ubuntu's "needrestart" chatter and show Homestack's own explanation first.
- Relaunching Homestack while a VM was being made hid the job, so the VM looked ready while it was still
  installing. The menu now picks running jobs back up.
- Snapshots, restore, clones and `.hsvm` export now work with Lima 2.1+, which keeps a VM's disk in one file
  instead of two. They failed on VMs made with Lima 2.1 or newer.
- Arch Linux is hidden on Apple Silicon Macs: Lima's Arch image doesn't boot there, so creating it always failed.
- Smoother menu and window: they redraw only when something really changed, and the home-network check runs
  at most once a minute instead of on every refresh.

- GitHub Actions updated (checkout v7, setup-python v7). CodeQL no longer scans JavaScript (there is none left).

### Removed
- The Resource Monitor window (its graphs are now in the Homestack window).
- The web dashboard: the app window does everything it did, and more.

## [0.6.0] - 2026-12-07

Homestack for developers.

### Added
- **One Mac is enough.** The guided tour asks where VMs should run. "On this Mac" needs one command
  (`./host/install.sh --local`): no second Mac, no Remote Login, no jump user.
- **Snapshots and rollback** for any VM (APFS copy-on-write, so they start almost free). Restores save the
  current state first, so they can be undone. Scheduled snapshots with automatic pruning.
- **Run commands with a checkpoint** (`homestack exec --checkpoint`): deploy, and roll back if it breaks.
- **Clones**: copy a set-up VM in seconds.
- **Share whole VMs** as `.hsvm` files: export from one Mac, import on another. Imports are checked before use
  and get the importer's own SSH key.
- **MCP server** (`mcp/homestack_mcp.py`, no dependencies) so Claude Code, Claude Desktop, Cursor and other AI
  tools can create VMs, run commands, deploy with automatic rollback, snapshot, clone, export and import.
  Supports MCP 2026-07-28 and earlier versions.
- **Shared network** (opt-in): VMs reach each other at `lima-<name>.internal`; the home network stays blocked.
- **Port forwarding**: see what's listening in a VM and open it on `localhost` in one click.
- **Resource monitor** window: CPU history and memory per VM, memory budget, free disk, snapshot space.
- Command line: `snapshot`, `snapshots`, `restore`, `clone`, `exec`, `ports`, `export`, `import`.

### Changed
- **License: GNU AGPL-3.0**, with a commercial license available (see COMMERCIAL.md). 0.5.0 and earlier stay MIT.
- One menu everywhere. On the Mac that hosts VMs, host tools moved to **⋯ → Host tools…**.

## [0.5.0] - 2026-12-06

First public release (alpha).

### Added
- Host menu on the host Mac is now built, opened and set to open at login by the installer (`--repair` adds it to existing installs).
- "Open this menu at login" toggle in the host menu.
- Docs: install guide, troubleshooting, architecture, third-party notices, security policy.
- GitHub issue forms, pull request template, release and secret-scan workflows.

### Changed
- Updates come from `github.com/adi-075/Homestack`. Install with `git clone`, and `./update.sh` does a `git pull`.
- Remote access (WireGuard / Tailscale) is turned off until it's tested. Home network only for now.

### Fixed
- Keychain access for the host menu is re-granted after each local build.

## [0.4.2]

### Fixed
- `hsjump` login refused by macOS because its shell wasn't in `/etc/shells`.
- `hsjump` blocked when Remote Login was limited to certain users.
- SSH config broke on the space in "Application Support".
- Leftover tunnels kept port 17878 busy after a crash.
- VM list collapsed in the menu.

### Added
- Seven distros with badges, desktop VMs, QEMU engine, patching and patch schedules, host menu.

## [0.1.0 - 0.4.1]
- Private development versions.
