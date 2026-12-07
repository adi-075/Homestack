# Architecture

Homestack has three parts. Each one is small and does one job.

| Part | Where | Language | Job |
|---|---|---|---|
| **App** (`app/`) | Client Mac and host Mac | Swift, SwiftUI | Menu bar UI. On the client Mac it opens an SSH tunnel to the host Mac. On the host Mac it shows the host menu and talks to the agent directly. |
| **Agent** (`agent/`) | Host Mac, as user `vmhost` | Python (FastAPI) | Runs VMs through Lima, tracks usage, runs schedules, stops idle VMs. |
| **Host scripts** (`host/`) | Host Mac | Bash | Install, check, repair, update, uninstall. |

## Request path

```
client Mac app ──ssh (key, pinned host key)──▶ hsjump ──tunnel──▶ 127.0.0.1:7878 agent ──limactl──▶ VM
```

- The agent only listens on `127.0.0.1` and on a private Unix socket (mode 600) for the `homestack` CLI.
- `hsjump` has a forced command (`/usr/bin/false`) and `permitopen` rules. It can only open tunnels to the agent and to VM SSH ports.
- Every API call needs a token. The host Mac stores only its SHA-256 hash.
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
| `bootstrap.sh` / `update.sh` | Run inside each VM: firewall, auto-updates, desktop setup, patching |

**Idle detection:** a VM is idle when nobody is connected *and* its CPU average (EWMA) is below the threshold
for the whole idle window. Busy builds aren't stopped.

**Memory pressure:** when macOS reports pressure, the agent stops the least recently used idle VM first.

## Files on disk

See "What Homestack puts on your Macs" in the [README](../README.md#what-homestack-puts-on-your-macs).

## Feature flags

Remote access (WireGuard / Tailscale) is built but off: `Features.remoteAccess = false` in the app, and the
installer refuses those modes unless `HOMESTACK_EXPERIMENTAL_REMOTE=1` is set. It's for development only and isn't supported yet.
