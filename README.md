<p align="center">
  <img src="docs/assets/banner.svg" alt="Homestack: your own private cloud on any Mac" width="100%">
</p>

<p align="center">
  <a href="https://github.com/adi-075/Homestack/actions/workflows/ci.yml?query=branch%3Amain"><img alt="CI" src="https://github.com/adi-075/Homestack/actions/workflows/ci.yml/badge.svg?branch=main&event=push"></a>
  <a href="https://github.com/adi-075/Homestack/releases"><img alt="Release" src="https://img.shields.io/github/v/release/adi-075/Homestack?label=release&color=7B6CFF&cacheSeconds=3600"></a>
  <img alt="Status: alpha" src="https://img.shields.io/badge/status-alpha-orange">
  <img alt="macOS 13+" src="https://img.shields.io/badge/macOS-13%2B-111111">
  <img alt="Apple silicon" src="https://img.shields.io/badge/Apple%20silicon-native-6E8BFF">
  <img alt="MCP server" src="https://img.shields.io/badge/MCP-server-7B6CFF">
  <a href="LICENSE"><img alt="License: AGPL-3.0" src="https://img.shields.io/badge/license-AGPL--3.0-2ea44f"></a>
</p>

<p align="center">
  <b>Linux VMs on your Mac in seconds: save them, roll them back, clone them, share them, and let your AI tools drive them.</b><br>
  A lightweight, self-hosted <b>Proxmox alternative for macOS</b>, made for developers and home labs.<br>
  Runs on the Mac you're using, or on a spare Mac at home. Apple Virtualization or QEMU, managed from your menu bar.
</p>

<p align="center">
  <a href="#get-started-in-3-steps"><b>Get started</b></a> ·
  <a href="docs/GUIDE.md">How to use it</a> ·
  <a href="#features">Features</a> ·
  <a href="docs/MCP.md">AI tools (MCP)</a> ·
  <a href="docs/SECURITY.md">Security</a> ·
  <a href="docs/TROUBLESHOOTING.md">Troubleshooting</a> ·
  <a href="docs/PROXMOX.md">Coming from Proxmox</a> ·
  <a href="CHANGELOG.md">Changelog</a>
</p>

<p align="center">
  <img src="docs/assets/preview.svg" width="400" alt="The Homestack menu (illustration)">
</p>

---

## Get started in 3 steps

You need a Mac with Apple silicon (M1 or newer), macOS 13+, and about 10 minutes.

**1. Install the app.** Paste this into Terminal:

```bash
xcode-select --install   # skip if you already have Apple's command line tools
git clone https://github.com/adi-075/Homestack.git ~/Developer/Homestack
cd ~/Developer/Homestack/app && ./scripts/bundle.sh --install && open /Applications/Homestack.app
```

**2. Run the tour.** Click the new menu bar icon → **Start the guided tour** → pick **On this Mac**.
Click **Open it in Terminal for me** and type your password when asked.

**3. Make a VM.** Menu → **New VM** → pick a distro and size → **Create VM**. Then click its terminal
button to log in. That's it.

Want VMs on a spare Mac instead, or to reach them from anywhere? See the [install guide](docs/INSTALL.md).
For everyday tasks (snapshots, desktops, sharing, updates), see **[How to use Homestack](docs/GUIDE.md)**.

## Status

Homestack is **early (alpha)** and made by one developer. Ubuntu VMs, desktops, snapshots and the menu are used
daily on real Macs. Other distros, the QEMU engine, schedules and Tailscale are tested by automated tests but
less on real hardware. **No telemetry:** Homestack only talks to your own Macs and to GitHub to check for updates.
Found a bug? [Open an issue](https://github.com/adi-075/Homestack/issues/new/choose).

## Features

<table>
<tr>
<td width="50%" valign="top"><img src="docs/assets/icons/laptop.svg" width="28" align="left">&nbsp;<b>One Mac is enough</b><br>Run VMs on the Mac you're using. Have a spare Mac mini or old laptop? Make it the host, and use it from your main Mac.</td>
<td width="50%" valign="top"><img src="docs/assets/icons/vms.svg" width="28" align="left">&nbsp;<b>One-click VMs</b><br>Pick a size and go. Eight distros: Ubuntu, Debian, Fedora, AlmaLinux, CentOS Stream, openSUSE, Kali Linux and Arch (Intel Macs only for now). Sizes follow your Mac's memory and cores.</td>
</tr>
<tr>
<td valign="top"><img src="docs/assets/icons/snapshot.svg" width="28" align="left">&nbsp;<b>Snapshots</b><br>Save a VM's state before anything risky. They're APFS clones, so they take almost no space until the VM changes.</td>
<td valign="top"><img src="docs/assets/icons/rollback.svg" width="28" align="left">&nbsp;<b>Deploy and roll back</b><br><code>homestack exec --checkpoint</code> saves first, then runs your deploy. Broken? Restore in seconds. Even restores can be undone.</td>
</tr>
<tr>
<td valign="top"><img src="docs/assets/icons/clone.svg" width="28" align="left">&nbsp;<b>Clones</b><br>Set a VM up once, then clone it as many times as you need. Each clone gets its own name, port and identity.</td>
<td valign="top"><img src="docs/assets/icons/share.svg" width="28" align="left">&nbsp;<b>Share whole systems</b><br>Export a VM as one <code>.hsvm</code> file. Anyone with Homestack imports it, and it runs with their own keys. <a href="docs/SHARING.md">How →</a></td>
</tr>
<tr>
<td valign="top"><img src="docs/assets/icons/ai.svg" width="28" align="left">&nbsp;<b>Built for AI tools (MCP)</b><br>A dependency-free MCP server lets Claude Code, Claude Desktop, Cursor and others drive your VMs, with destructive actions flagged. <a href="docs/MCP.md">Set up →</a></td>
<td valign="top"><img src="docs/assets/icons/monitor.svg" width="28" align="left">&nbsp;<b>One window for everything</b><br>Your VMs on the left; screen, terminal, live CPU and memory, network, ports and snapshots on the right. See what uses disk space and free it in one click.</td>
</tr>
<tr>
<td valign="top"><img src="docs/assets/icons/network.svg" width="28" align="left">&nbsp;<b>Networking that stays safe</b><br>VMs on the shared network reach each other by name (<code>lima-db.internal</code>). Your home network stays blocked. Forward any VM port to <code>localhost</code> in one click.</td>
<td valign="top"><img src="docs/assets/icons/desktop.svg" width="28" align="left">&nbsp;<b>Servers and desktops</b><br>Open servers in Terminal or VS Code. On bigger Macs (16 GB+), add a desktop (XFCE, MATE, LXQt or KDE Plasma), opened over Remote Desktop with FreeRDP or in Screen Sharing.</td>
</tr>
<tr>
<td valign="top"><img src="docs/assets/icons/schedule.svg" width="28" align="left">&nbsp;<b>Schedules and backups</b><br>"Snapshot every night at 3", "patch on Sundays", "start lab at 9 on weekdays". Old automatic snapshots are pruned for you.</td>
<td valign="top"><img src="docs/assets/icons/idle.svg" width="28" align="left">&nbsp;<b>Smart idle stop</b><br>Nobody logged in <i>and</i> low CPU for 30 minutes means the VM stops and frees its RAM. Busy builds keep running.</td>
</tr>
<tr>
<td valign="top"><img src="docs/assets/icons/shield.svg" width="28" align="left">&nbsp;<b>Contained by design</b><br>VMs run as a separate non-admin user, with no shared folders and no open ports. Imported files are checked before use. <a href="docs/SECURITY.md">Security model →</a></td>
<td valign="top"><img src="docs/assets/icons/footprint.svg" width="28" align="left">&nbsp;<b>Tiny footprint</b><br>One hidden user, one app folder, and one command removes it all. <a href="docs/INSTALL.md#removing-homestack">Full list →</a></td>
</tr>
</table>

## For developers

```text
$ homestack create api --distro ubuntu --cpus 2 --mem 2 --shared-network
$ homestack create db  --distro debian --mem 1 --shared-network      # api reaches it at lima-db.internal
$ homestack snapshot api "clean install"
$ homestack exec api --checkpoint -- 'cd app && git pull && make deploy'
(checkpoint 3f9a12c0: undo with `homestack restore api 3f9a12c0`)
$ homestack restore api 3f9a12c0      # roll back in seconds (the current state is saved first)
$ homestack clone api api-staging
$ homestack ports api                 # then forward any of them from the menu
$ homestack export api                # one .hsvm file to share
```

Or let your AI assistant do it. Ask Claude Code to *"spin up a Debian VM, install Postgres, and roll back if
the migration fails"*, and it uses the Homestack tools for each step. [MCP setup →](docs/MCP.md)

## Requirements

- **Mac:** Apple silicon (M1 or newer), macOS 13+, 8 GB+ memory, 40 GB+ free disk
- **Desktop VMs:** 16 GB+ memory and 8+ cores (a plain M1 runs server VMs only)
- **Tools:** Apple's command line tools and [Homebrew](https://brew.sh). The installer offers to install Homebrew
- **A second Mac:** optional. Only if you want VMs to keep running while your laptop sleeps

Homestack updates itself: it checks GitHub every few hours and asks before installing anything.

## FAQ

<details><summary><b>Do I need two Macs?</b></summary>
No. Most people run VMs on the Mac they use.
</details>
<details><summary><b>Why build from source instead of a download?</b></summary>
Downloaded Mac apps must be signed and notarized with a paid Apple Developer account, which this project doesn't
have yet. An app you build on your own Mac opens normally. It takes one command and about a minute.
</details>
<details><summary><b>Apple Virtualization or QEMU?</b></summary>
Apple Virtualization. It's faster. Use QEMU only if you need something it can't do.
</details>
<details><summary><b>Why can't I make a desktop VM?</b></summary>
Desktops are heavy, so they need 16 GB+ memory and 8+ cores. On smaller Macs, server VMs work great.
</details>
<details><summary><b>Is importing someone's .hsvm file safe?</b></summary>
Homestack checks the file and gives the VM your own keys and limits. The system inside is still theirs, so only
import files from people you trust. <a href="docs/SHARING.md">Details →</a>
</details>
<details><summary><b>Can I run Omarchy (Arch + Hyprland)?</b></summary>
Yes, through UTM, which gives it real 3D graphics. Homestack downloads and checks the official installer and sets
up the VM in UTM for you. <a href="docs/GUIDE.md#omarchy-arch--hyprland">How →</a>
</details>
<details><summary><b>Windows or macOS VMs?</b></summary>
Not yet. Linux only.
</details>
<details><summary><b>How do I remove it?</b></summary>
<code>sudo ./host/uninstall-host.sh</code> in your Homestack folder, then Settings → <b>Remove Homestack from this Mac</b>.
<a href="docs/INSTALL.md#removing-homestack">What it puts on your Mac →</a>
</details>

## Roadmap

- [x] Same-Mac setup, snapshots, clones, sharing, MCP server, app window
- [x] Tailscale access, automatic updates, desktop choices
- [ ] WireGuard mode (built, being tested)
- [ ] Save and resume a running VM's memory
- [ ] Templates (Docker, k3s, Postgres, dev boxes)
- [ ] Signed downloads + Homebrew cask

## How Homestack is made

Homestack is designed, tested and maintained by [Aditya](https://github.com/adi-075) (adi-075).
Much of the code and documentation was written with help from **[Claude](https://claude.ai)**, Anthropic's AI
assistant. Commits it helped with are marked `Co-authored-by: Claude`. Every change is reviewed and tested before
it's released, and the [status](#status) section says what's been tested on real Macs.

## Contributing and support

Bug reports, ideas and pull requests are welcome: see [CONTRIBUTING.md](CONTRIBUTING.md) and
[SUPPORT.md](SUPPORT.md). Security issues: please follow [SECURITY.md](SECURITY.md) instead of opening a public issue.
Homestack started as a way to put one spare Mac to good use. If it helps you too, I'd love to hear how you're
using it in [Discussions](https://github.com/adi-075/Homestack/discussions). Forks and improvements are always welcome.

## License and trademarks

Homestack is free and open source under the [GNU AGPL v3](LICENSE). Using it on your own Macs is free, always.
If you want to ship it inside a product or run a modified version as a service without sharing your changes,
a commercial license is available: see [COMMERCIAL.md](COMMERCIAL.md). Versions 0.5.0 and earlier were MIT licensed.
Homestack runs on other open-source projects, listed with their licenses in [THIRD_PARTY_NOTICES.md](THIRD_PARTY_NOTICES.md).

Apple, Mac and macOS are trademarks of Apple Inc., registered in the U.S. and other countries and
regions. Proxmox is a trademark of Proxmox Server Solutions GmbH. Linux is a registered trademark of Linus Torvalds.
Distribution names belong to their owners. Homestack is an independent project, not affiliated with or endorsed by
any of them.
