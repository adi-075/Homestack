# Coming from Proxmox

Homestack isn't a Proxmox clone. It's the same idea, sized for one Mac (the one you use, or a spare one), and it
keeps macOS as macOS. Here's how your habits translate.

| In Proxmox | In Homestack |
|---|---|
| Node | Your Mac (or a spare Mac you use as a host) |
| Create VM wizard | Menu bar → **New VM** (or `homestack create`) |
| KVM / QEMU | **Apple Virtualization** (default, fastest) or **QEMU**, chosen per VM |
| Console (noVNC) | Desktop VMs: **Screen Sharing**. Servers: Terminal or VS Code |
| Web UI on :8006 | Menu bar app, plus an optional one-page dashboard behind your SSH tunnel |
| `qm list`, `qm start` | `homestack ls`, `homestack start` |
| Summary graphs | Per-VM CPU sparkline in the menu, `homestack top` on the host |
| Scheduled tasks / cron | Built-in schedules: create, start, stop, delete or update, once or on chosen days |
| Ballooning / overcommit | Memory budget + automatic stop of the least recently used idle VM under memory pressure |
| Storage pools | VM disks live in the `vmhost` user's home, with a total disk budget |
| Firewall | Every VM gets an `nftables` firewall, and your home network is blocked from VMs by default |
| Remote access (VPN) | Coming soon (WireGuard or Tailscale). Home network only for now |
| Snapshots / backups | On the roadmap |
| Clustering, HA, Ceph | Not planned. One Mac, kept simple |

## What's different on purpose

- **macOS stays your OS.** No wiping, no dual boot. Your apps keep running next to your VMs.
- **Nothing open to the network.** No web port on the LAN. Everything goes through SSH.
- **VMs are contained.** They run as a separate non-admin user with no shared folders.
- **Idle VMs go to sleep.** An 8 GB Mac can't keep everything running, so Homestack
  stops what nobody's using and starts it again in seconds when you need it.

## Good fits

- A spare Apple silicon Mac in a closet
- Class labs, Kubernetes practice, throwaway dev boxes, a Linux desktop to tinker with
- People who want "my own cloud" without a monthly bill
