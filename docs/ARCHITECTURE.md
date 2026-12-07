# Architecture

Homestack has four parts. Each one is small and does one job.

| Part | Where | Language | Job |
|---|---|---|---|
| **App** (`app/`) | Every Mac you use | Swift, SwiftUI, Charts | Menu bar UI. When VMs run on the same Mac it talks to the agent directly; otherwise through an SSH tunnel to the host Mac. |
| **Agent** (`agent/`) | Host Mac, as user `vmhost` | Python (FastAPI) | Runs VMs through Lima: snapshots, clones, export/import, commands, schedules, usage, idle stop. |
| **Host scripts** (`host/`) | Host Mac | Bash | Install (`--local` for same-Mac), check, repair, update, uninstall. |
| **MCP server** (`mcp/`) | The Mac you use | Python (stdlib only) | Lets AI tools call the agent over stdio. Reaches the agent directly or through its own SSH tunnel. |

## Request path

Same Mac:

```
Homestack app ──HTTP (token)──▶ 127.0.0.1:7878 agent ──limactl──▶ VM
```

Two Macs:

```
Homestack app ──ssh (key, pinned host key)──▶ hsjump ──tunnel──▶ 127.0.0.1:7878 agent ──limactl──▶ VM
```

- The agent only listens on `127.0.0.1` and on a private Unix socket (mode 600) for the `homestack` CLI.
- `hsjump` has a forced command (`/usr/bin/false`) and `permitopen` rules. It can only open tunnels to the agent and to VM SSH ports.
- Every API call needs a token. The agent stores only its SHA-256 hash.
- The app polls only while its menu is open, and closes the tunnel after 5 idle minutes.

## Agent internals

| Module | Job |
|---|---|
| `api.py` | HTTP API and the optional web page |
| `service.py` | VM lifecycle, budgets, idle and memory-pressure checks |
| `lima.py` | Thin wrapper around `limactl` (works with Lima 1.x and 2.x) |
| `usage.py` | Per-VM ring buffer + EWMA of CPU use: cheap, constant memory |
| `scheduler.py` | Cron-like schedules (create, start, stop, update) |
| `store.py` | Small JSON state files, written atomically |
| `distros.py` | Supported distros and their Lima templates |
| `disks.py` | APFS copy-on-write copies for snapshots and clones; `.hsvm` packing and the import safety checks |
| `bootstrap.sh` / `update.sh` | Run inside each VM: firewall, auto-updates, desktop setup, patching |

**Idle detection:** a VM is idle when nobody is connected *and* its CPU average (EWMA) is below the threshold
for the whole idle window. Busy builds aren't stopped.

**Snapshots:** a VM's `diffdisk` is copied with `cp -c` (an APFS clone) while the VM is stopped for a moment.
Restores copy it back the same way, after saving the current disk as an automatic snapshot. Each VM keeps
`limits.max_snapshots` snapshots; automatic ones are pruned first. Clones and exports use the same copies.

**Memory pressure:** when macOS reports *critical* memory pressure for about 3 minutes, the agent stops the least recently used idle VM. VMs used in the last 15 minutes and VMs set to **Keep awake** are left alone.

## Files on disk

See "What Homestack puts on your Macs" in the [README](../README.md#what-homestack-puts-on-your-macs).

## Feature flags

Remote access (WireGuard / Tailscale) is built but off: `Features.remoteAccess = false` in the app, and the
installer refuses those modes unless `HOMESTACK_EXPERIMENTAL_REMOTE=1` is set. It's for development only and isn't supported yet.
