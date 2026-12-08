# Security model

> **Two setups.** Most people run VMs **on the Mac they use**: then there's no network path at all, the menu talks
> to the agent on `127.0.0.1`, and the jump user, pairing and host-key rows below don't apply. With a **separate host
> Mac**, everything goes over SSH, on your home network or through Tailscale (if you turn it on). Nothing is ever
> opened to the public internet: Tailscale only connects your own signed-in devices. WireGuard is built but
> switched off until it's tested.

Homestack's goal: **if a VM goes bad, you delete the VM. Your Mac stays safe.**

Nothing is perfectly secure, so Homestack stacks several small walls. An attacker
has to get through all of them, not just one.

## The layers

The diagram shows the two-Mac setup. On one Mac, the left and right boxes are the same machine and the SSH hop disappears.

```mermaid
flowchart LR
    subgraph "Client Mac"
      A[Homestack app<br/>token + WireGuard key in Keychain] --> T[ssh tunnel]
      S[Terminal · VS Code · Screen Sharing] -- ProxyJump --> T
    end
    T -- "home Wi-Fi / WireGuard / Tailscale" --> J
    subgraph "Host Mac"
      J[hsjump<br/>tunnels only, no shell]
      J -- 127.0.0.1:7878 --> G[agent<br/>runs as vmhost]
      J -- 127.0.0.1:601xx --> V
      C[homestack CLI] -- "private socket (600)" --> G
      G -- limactl --> V[VMs<br/>Apple VZ or QEMU, as vmhost]
      U[(your account, files, apps)]
    end
```

| Layer | What it stops |
|---|---|
| **Secrets born where you work** | The guided tour makes the SSH key, the API token and the WireGuard key on the Mac you use. A separate host Mac only ever gets public keys and a SHA-256 hash of the token. The pairing code coming back has no secrets either. |
| **Pinned host key** | The pairing code carries the host Mac's SSH host key. The app pins it, so nobody can pretend to be your host Mac, even on the first connection. |
| **Reaching home** | *Home mode*: nothing is exposed to the internet. *WireGuard mode*: one UDP port; WireGuard doesn't answer anything that isn't signed with your key, so scanners see nothing. The tunnel only reaches the host Mac itself (no routing into your LAN). *Tailscale mode*: no ports opened; only devices signed in to your Tailscale account can reach the host Mac's SSH, and Homestack's own locked-down key and pinned host key still apply on top. Tailscale's servers help devices find each other but can't read the traffic. At home, the app connects directly. |
| **Jump user `hsjump`** | Can't run commands, no password, no TTY. The rules live on its key line (`restrict`, `permitopen` only to the agent and the VM SSH ports, no reverse tunnels, forced `false` command), so no sshd config file is needed. Its `authorized_keys` is owned by root. |
| **Agent on loopback** | The API listens on `127.0.0.1` only, refuses non-loopback clients, and refuses to run as root. The `homestack` CLI uses a Unix socket readable only by `vmhost`. |
| **API token** | 256-bit random token, kept in the Keychain (`WhenUnlockedThisDeviceOnly`). 10 bad tries locks the API for 5 minutes. |
| **Allowlisted actions** | Create, start, stop, delete, schedule. No "run command", no file upload, no key changes, no limit changes. |
| **Strict input** | VM names match `^[a-z][a-z0-9-]{0,31}$`. Sizes, engines and budgets are checked against a config file the API can't edit. `limactl` gets argument lists, never shell strings. |
| **Separate non-admin user `vmhost`** | Every VM runs as `vmhost`. A VM escape (very rare) lands in an account with no admin rights and no access to your home folder. |
| **Lima plain mode** | No shared folders, no automatic port forwarding. VMs can't see your Mac's files. |
| **Desktop screens** | The VNC server listens on `127.0.0.1` *inside* the VM, with a random password. You only reach it through SSH as the VM user. |
| **Budgets** | Memory, disk and free-space limits, plus automatic stopping of the least recently used idle VM under memory pressure, keep VMs from starving or filling up macOS. |
| **Inside each VM** | Key-only SSH, root login off, an `nftables` firewall, automatic security updates, and traffic to private networks (your LAN) blocked by default. |
| **Same-Mac setups** | No jump user, no Remote Login needed. The menu talks to the agent on `127.0.0.1` with a key kept in your Keychain. |
| **App signing** | Builds are signed with a local key made once on each Mac (`Homestack Local Signing`, login keychain, usable only by `codesign`). It keeps Keychain access stable across updates. Other Macs don't trust it, and it signs nothing else. |
| **Imported disk images** | Treated as untrusted. Read with an explicit format (never guessed), refused if they point at other files (backing files, data files, split VMDKs), converted to a plain disk, and checked for an ARM64 bootloader before they boot. `.ova` files are read without extracting anything but the one disk. All of it runs as the non-admin `vmhost` user. |
| **Downloaded images (Kali)** | Fetched over HTTPS only from the distro's own server, checked against its published SHA256SUMS before use, and run through the same disk checks as imports. A mismatch is deleted, never used. |
| **Show in Finder** | The admin who installed Homestack can **read** each VM's own folder, nothing more: pass-through only on `vmhost`'s home and `.lima` (no listing), no write or delete anywhere, and Lima's keys (`.lima/_config`) and Homestack's settings stay closed. Set with macOS ACLs by `vmhost` itself. Remove `owner_user` from the agent config to turn it off. |
| **QEMU VM screens** | Shared by QEMU on `127.0.0.1` only, password-protected by Lima, on a fixed port per VM (5910+). From another Mac they're reached through the jump tunnel, whose key allows exactly those ports and nothing else. |
| **Remote Desktop (RDP)** | Desktop VMs run `xrdp` on the VM's `127.0.0.1` only, reached through the same SSH tunnel as everything else. Its password is the VM's random screen password. SSH password logins stay off. FreeRDP gets the password through a pipe, never on the command line; `.rdp` files for other apps never contain it. |
| **Shared network** | Opt-in per VM. VMs on it reach each other on a private subnet; your home network stays blocked. |
| **Imported VMs (.hsvm)** | Checked before use: only three plain files allowed, no links or paths; disks may not reference other files; the sender's Lima settings are ignored; your own SSH key replaces theirs. See [SHARING.md](SHARING.md). |
| **Snapshots and exports** | Stored inside `vmhost`'s home (mode 700), counted against free-space limits, pruned automatically. |
| **MCP server** | Runs as you, only over stdin/stdout (never opens a port), and marks destructive tools so AI apps ask before using them. |

## What a stolen token can do

Someone with your token **and** your SSH key **and** a way onto your network could manage your VMs within your
limits: create, stop, delete, snapshot, export them, and run commands *inside* them. They still can't run commands
on the Mac itself, read your files, change limits, or add their own SSH key to it. Re-run the guided tour to rotate
everything, or rotate just the token on the Mac that runs your VMs:

```bash
sudo -u vmhost -H /Users/vmhost/homestack/venv/bin/homestack-agent rotate-token
sudo launchctl kickstart -k system/dev.homestack.agent
```

## Known limits (honest list)

- **LAN blocking lives inside the VM** (`nftables`). Root inside a compromised VM can turn it off.
  For a hard wall with a dedicated host Mac, also isolate it on your router (guest network or VLAN).
- **VMs can reach the internet.** That's on purpose (apt, git, Docker).
- **Inside a VM, the login user has passwordless sudo.** Treat VMs as disposable.
- **AI tools can do whatever the tools allow.** An assistant with the Homestack MCP server can run commands in
  your VMs and delete them. Keep your MCP app's approval prompts on for destructive tools.
- **Exports contain the whole VM disk.** Anything inside a VM (keys, `.env` files, data) goes with the file.
- **The WireGuard server (two-Mac setups, not yet released) runs as root** (that's how macOS network
  interfaces work). It's small, widely audited, and only accepts your own key.
- **The Homestack SSH key has no passphrase** so the app can connect on its
  own. It lives in `~/Library/Application Support/Homestack` (mode 600) and FileVault protects
  it at rest. For more, use a Secure Enclave key (Secretive) with custom mode.

## Reporting a problem

Please use GitHub's private "Report a vulnerability" button, not a public issue.
