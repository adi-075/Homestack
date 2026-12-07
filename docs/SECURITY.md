# Security model

> **Note:** Homestack 0.5 works on your **home network only**. The WireGuard and Tailscale modes described below
> are built but switched off until they're tested. They're coming soon. Until then, nothing about your host Mac is
> reachable from the internet.

Homestack's goal: **if a VM goes bad, you delete the VM. Your Mac stays safe.**

Nothing is perfectly secure, so Homestack stacks several small walls. An attacker
has to get through all of them, not just one.

## The layers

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
| **Secrets born on the client Mac** | The guided tour makes the SSH key, the API token and the WireGuard key on your client Mac. The host Mac only ever gets public keys and a SHA-256 hash of the token. The pairing code coming back has no secrets either. |
| **Pinned host key** | The pairing code carries the host Mac's SSH host key. The app pins it, so nobody can pretend to be your host Mac, even on the first connection. |
| **Reaching home** | *Home mode*: nothing is exposed to the internet. *WireGuard mode*: one UDP port; WireGuard doesn't answer anything that isn't signed with your key, so scanners see nothing. The tunnel only reaches the host Mac itself (no routing into your LAN). *Tailscale mode*: optional, for networks where port forwarding isn't possible. |
| **Jump user `hsjump`** | Can't run commands, no password, no TTY. The rules live on its key line (`restrict`, `permitopen` only to the agent and the VM SSH ports, no reverse tunnels, forced `false` command), so no sshd config file is needed. Its `authorized_keys` is owned by root. |
| **Agent on loopback** | The API listens on `127.0.0.1` only, refuses non-loopback clients, and refuses to run as root. The `homestack` CLI uses a Unix socket readable only by `vmhost`. |
| **API token** | 256-bit random token, kept in the Keychain (`WhenUnlockedThisDeviceOnly`). 10 bad tries locks the API for 5 minutes. |
| **Allowlisted actions** | Create, start, stop, delete, schedule. No "run command", no file upload, no key changes, no limit changes. |
| **Strict input** | VM names match `^[a-z][a-z0-9-]{0,31}$`. Sizes, engines and budgets are checked against a config file the API can't edit. `limactl` gets argument lists, never shell strings. |
| **Separate non-admin user `vmhost`** | Every VM runs as `vmhost`. A VM escape (very rare) lands in an account with no admin rights and no access to your home folder. |
| **Lima plain mode** | No shared folders, no automatic port forwarding. VMs can't see your Mac's files. |
| **Desktop screens** | The VNC server listens on `127.0.0.1` *inside* the VM, with a random password. You only reach it through SSH as the VM user. |
| **Budgets** | Memory, disk and free-space limits, plus automatic stopping of the least recently used idle VM under memory pressure, keep VMs from starving or filling up macOS. |
| **Inside each VM** | Key-only SSH, root login off, `ufw` firewall, automatic security updates, and traffic to private networks (your LAN) blocked by default. |

## What a stolen token can do

Someone with your token **and** your SSH key **and** a way onto your network could create,
stop or delete VMs within your limits. They still can't run commands on the host Mac, read
your files, change limits, or add their own SSH key. Re-run the guided tour to rotate
everything, or rotate just the token on the host Mac:

```bash
sudo -u vmhost -H /Users/vmhost/homestack/venv/bin/homestack-agent rotate-token
sudo launchctl kickstart -k system/dev.homestack.agent
```

## Known limits (honest list)

- **LAN blocking lives inside the VM** (`ufw`). Root inside a compromised VM can turn it off.
  For a hard wall, also isolate the host Mac on your router (guest network or VLAN).
- **VMs can reach the internet.** That's on purpose (apt, git, Docker).
- **Inside a VM, the login user has passwordless sudo.** Treat VMs as disposable.
- **The WireGuard server on the host Mac runs as root** (that's how macOS network
  interfaces work). It's small, widely audited, and only accepts your client Mac's key.
- **The Homestack SSH key on your client Mac has no passphrase** so the app can connect on its
  own. It lives in `~/Library/Application Support/Homestack` (mode 600) and FileVault protects
  it at rest. For more, use a Secure Enclave key (Secretive) with custom mode.

## Reporting a problem

Please use GitHub's private "Report a vulnerability" button, not a public issue.
