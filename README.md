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
  <a href="docs/INSTALL.md"><b>Install</b></a> ·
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

## Project status: please read

Homestack is **early software (v0.6.0, alpha)** made by one developer. Here's exactly where it stands:

| | |
|---|---|
| ✅ **Tested on real hardware** | Two-Mac setup (an 8 GB M1 Mac as host), current macOS, home Wi-Fi, Ubuntu server VMs on Apple Virtualization (v0.5) |
| 🧪 **New in 0.6, covered by automated tests, not yet tried on real hardware** | Same-Mac setup, snapshots and rollback, clones, .hsvm export/import, shared network, port forwarding, the resource monitor, the MCP server |
| 🧪 **Built and unit-tested, not yet tried on real hardware** | Debian, Fedora, AlmaLinux, CentOS Stream, Arch and openSUSE VMs; desktop VMs; the QEMU engine; schedules |
| 🧪 **New, not yet tried on real hardware** | Using a host Mac's VMs from anywhere with **Tailscale** |
| 🔜 **Coming soon** | WireGuard (direct, no outside servers; built but switched off until tested); signed downloads; automatic updates |
| 📵 **No telemetry** | Homestack sends nothing anywhere. It only talks to your own Mac(s) and, when you create a VM, downloads the distro's image (via Lima). |
| 🧰 **Build from source** | There's no signed download yet ([why](#why-build-from-source)). Building takes one command and about a minute. |

Found a bug? [Open an issue](https://github.com/adi-075/Homestack/issues/new/choose). That's the fastest way to make this better.

## Why Homestack?

You want **Linux machines you can throw away**: a box to try a risky upgrade, a clean environment for a class
project, a Postgres + API + worker stack, a place where an AI agent can run commands without touching your Mac.

Homestack gives you that on any Apple silicon Mac. One click makes a VM. A snapshot saves it, and a restore takes
it back in seconds. Clone a set-up VM instead of building it again. Send a whole working system to a friend as one
file. And with the built-in **MCP server**, Claude Code, Claude Desktop or Cursor can create VMs, run commands and
deploy with automatic rollback.

No cloud account, no subscription, no telemetry. Your Mac stays a normal Mac.

## Features

<table>
<tr>
<td width="50%" valign="top"><img src="docs/assets/icons/laptop.svg" width="28" align="left">&nbsp;<b>One Mac is enough</b><br>Run VMs on the Mac you're using. Have a spare Mac mini or old laptop? Make it the host, and use it from your main Mac.</td>
<td width="50%" valign="top"><img src="docs/assets/icons/vms.svg" width="28" align="left">&nbsp;<b>One-click VMs</b><br>Pick a size and go. Seven distros: Ubuntu, Debian, Fedora, AlmaLinux, CentOS Stream, Arch (Intel Macs only for now) and openSUSE. Sizes follow your Mac's memory and cores.</td>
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
<td valign="top"><img src="docs/assets/icons/monitor.svg" width="28" align="left">&nbsp;<b>Resource monitor</b><br>Live CPU history and memory per VM, the host's memory budget, free disk and snapshot space, in one window.</td>
</tr>
<tr>
<td valign="top"><img src="docs/assets/icons/network.svg" width="28" align="left">&nbsp;<b>Networking that stays safe</b><br>VMs on the shared network reach each other by name (<code>lima-db.internal</code>). Your home network stays blocked. Forward any VM port to <code>localhost</code> in one click.</td>
<td valign="top"><img src="docs/assets/icons/desktop.svg" width="28" align="left">&nbsp;<b>Servers and desktops</b><br>Open servers in Terminal or VS Code, or a light XFCE desktop in macOS Screen Sharing.</td>
</tr>
<tr>
<td valign="top"><img src="docs/assets/icons/schedule.svg" width="28" align="left">&nbsp;<b>Schedules and backups</b><br>"Snapshot every night at 3", "patch on Sundays", "start lab at 9 on weekdays". Old automatic snapshots are pruned for you.</td>
<td valign="top"><img src="docs/assets/icons/idle.svg" width="28" align="left">&nbsp;<b>Smart idle stop</b><br>Nobody logged in <i>and</i> low CPU for 30 minutes means the VM stops and frees its RAM. Busy builds keep running.</td>
</tr>
<tr>
<td valign="top"><img src="docs/assets/icons/shield.svg" width="28" align="left">&nbsp;<b>Contained by design</b><br>VMs run as a separate non-admin user, with no shared folders and no open ports. Imported files are checked before use. <a href="docs/SECURITY.md">Security model →</a></td>
<td valign="top"><img src="docs/assets/icons/footprint.svg" width="28" align="left">&nbsp;<b>Tiny footprint</b><br>One hidden user, one app folder, and one command removes it all. <a href="#what-homestack-puts-on-your-macs">Full list →</a></td>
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

## How it works

```mermaid
flowchart LR
    subgraph You["💻 The Mac you use"]
      App["Homestack menu"]
      Tools["Terminal · VS Code<br/>Screen Sharing · AI tools (MCP)"]
    end
    subgraph Host["🖥️ Host: the same Mac, or a spare one"]
      Agent["homestack-agent<br/>snapshots · scheduler · usage<br/>non-admin user"]
      VMs["Linux VMs<br/>Apple VZ or QEMU (via Lima)"]
    end
    App -- "this Mac: directly<br/>other Mac: SSH tunnel" --> Agent --> VMs
    Tools -- "SSH" --> VMs
```

The agent only listens on `127.0.0.1`. On the same Mac, the menu talks to it directly. With a separate host Mac,
everything goes through SSH as a locked-down jump user that can only open tunnels. [Architecture →](docs/ARCHITECTURE.md)

## Requirements

| | |
|---|---|
| **Mac** | Apple silicon recommended (M1 or later), macOS 13 or later, 8 GB+ RAM, 40 GB+ free disk |
| **Tools** | Apple Command Line Tools (`xcode-select --install`) and [Homebrew](https://brew.sh) (the installer offers to install it) |
| **Second Mac (optional, not needed)** | Any Mac on the same home network. It hosts the VMs and should stay plugged in and awake. |

## Install

The short version (full guide: **[docs/INSTALL.md](docs/INSTALL.md)**):

```bash
git clone https://github.com/adi-075/Homestack.git ~/Developer/Homestack
cd ~/Developer/Homestack/app && ./scripts/bundle.sh --install && open /Applications/Homestack.app
```

Click the menu bar icon, then **Start the guided tour**. It asks **where your VMs should run**:

- **On this Mac:** you get one command (or a button that runs it in Terminal). It installs what's missing and
  sets Homestack up. Done.
- **On another Mac:** you get one command to run on that Mac, then the tour pairs the two and tests the connection.

> Keep the folder in `~/Developer`, not on an iCloud-synced Desktop or Documents. The scripts warn you if it is.

## Using it

- **The menu:** create, start, stop, clone and delete VMs; take and restore snapshots; export and import `.hsvm`
  files; open a shell in Terminal or VS Code; forward ports; view desktop VMs; install updates; manage schedules;
  open the resource monitor.
- **AI tools:** Settings → AI tools (MCP) has a copy-paste line for Claude Code, Claude Desktop and Cursor.
- **Command line** (on the Mac that hosts the VMs):

```text
$ alias homestack='sudo -u vmhost -H /Users/vmhost/homestack/venv/bin/homestack'
$ homestack ls
NAME            STATUS    DISTRO    KIND     ENGINE  CPU    RAM   DISK  SSH
api             Running   ubuntu    server   vz        2     2G    20G  127.0.0.1:60100
$ homestack top          # live CPU, memory and who's connected
$ homestack --help       # everything else
```

## Updating

Homestack checks GitHub every few hours and asks before updating. **Update Now** runs `./update.sh`
in Terminal for you. Your VMs, snapshots and settings are kept. To update by hand:

```bash
cd ~/Developer/Homestack && ./update.sh
```

More in [docs/UPDATES.md](docs/UPDATES.md).

Something off? `./host/install.sh --repair` checks everything and fixes what it safely can.

## What Homestack puts on your Macs

**The Mac that runs your VMs** (usually the one you use): a hidden non-admin user `vmhost` (holds the agent and every VM, snapshot, export,
setting and log) and one startup file at `/Library/LaunchDaemons/dev.homestack.agent.plist`. Only if you use a separate
host Mac, there's also a hidden `hsjump` user that holds one key file. Nothing goes into `/opt`,
`/usr/local` or `/etc`, and your own account is never touched.

**The Mac you use:** the app, one folder (`~/Library/Application Support/Homestack`) and up to two Keychain items.
One line in `~/.ssh/config` is added only if you turn it on.

**Removing it:** `sudo ./host/uninstall-host.sh`, and **Settings → Remove Homestack from this Mac**.

## Why build from source?

Apps downloaded from the internet must be signed with an Apple **Developer ID** and **notarized** to open
normally. That needs a paid Apple Developer Program membership, which this project doesn't have yet. An app you
build yourself on your own Mac isn't affected, so building from source is the smooth path for now.

## FAQ

<details><summary><b>Do I need two Macs?</b></summary>
No. Most people run VMs on the Mac they use. A second Mac is handy if you want VMs to keep running while your laptop sleeps.
</details>
<details><summary><b>Are snapshots "save states" with memory?</b></summary>
Not yet. Snapshots save the VM's disk, so a running VM restarts briefly while one is taken or restored. Your files,
installed packages and settings all come back exactly. Saving memory state too is on the roadmap.
</details>
<details><summary><b>Is it safe to import a .hsvm file from someone else?</b></summary>
Homestack checks the file before using it: only a disk and a small settings file are allowed, disks that point at
other files are refused, and the VM gets your own SSH key and this Mac's limits. The VM itself is still someone
else's system, so only import files from people you trust. <a href="docs/SHARING.md">Details →</a>
</details>
<details><summary><b>Apple Virtualization or QEMU?</b></summary>
Apple Virtualization unless you need something only QEMU does. It's faster and lighter.
</details>
<details><summary><b>Can I reach my VMs from outside my home?</b></summary>
If they run on the Mac you carry, they're always with you. If they run on a host Mac at home, yes: with
<b>Tailscale</b> on both Macs, shells and desktop screens work from anywhere, with no router changes. At home, Homestack
still connects directly. <a href="docs/INSTALL.md#use-your-vms-from-anywhere-tailscale">Set up →</a>
WireGuard (direct, no outside servers) is coming soon.
</details>
<details><summary><b>Windows or macOS guests?</b></summary>
Not yet. Linux only for now.
</details>
<details><summary><b>Is this affiliated with Apple, Proxmox or any distro?</b></summary>
No. See <a href="THIRD_PARTY_NOTICES.md">trademarks and third-party notices</a>.
</details>

## Roadmap

- [x] Same-Mac setup, snapshots, rollback, clones, `.hsvm` sharing, MCP server, resource monitor (0.6)
- [x] Use a host Mac's VMs from anywhere with Tailscale
- [ ] WireGuard mode (built, being tested)
- [ ] Memory save states (pause and resume exactly where you left off)
- [ ] Templates (Docker, k3s, Postgres, dev boxes)
- [ ] Backups to an external drive
- [ ] Signed and notarized downloads + Homebrew cask

## How Homestack is made

Homestack is designed, tested and maintained by [Aditya](https://github.com/adi-075) (adi-075).
Much of the code and documentation was written with help from **[Claude](https://claude.ai)**, Anthropic's AI
assistant. Commits it helped with are marked `Co-authored-by: Claude`. Every change is reviewed and tested before
it's released, and the [project status](#project-status-please-read) table says exactly what has and hasn't been tested.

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
