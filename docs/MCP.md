# AI tools (MCP)

Homestack includes an **MCP server**, so AI assistants like Claude Code, Claude Desktop and Cursor can work with
your VMs: create a dev box, run commands in it, deploy with a checkpoint, and roll back if something breaks.

It's one Python file (`mcp/homestack_mcp.py`) that needs nothing but the Python that comes with macOS's Command Line
Tools. No packages to install, no servers, no accounts.

## Set it up

First set up Homestack with the guided tour (on this Mac, or with a separate host Mac). Then:

**Claude Code**

```bash
claude mcp add homestack -- python3 ~/Developer/Homestack/mcp/homestack_mcp.py
```

**Claude Desktop, Cursor and other MCP apps** (add to the app's MCP settings JSON):

```json
{
  "mcpServers": {
    "homestack": { "command": "python3", "args": ["/Users/YOU/Developer/Homestack/mcp/homestack_mcp.py"] }
  }
}
```

The Homestack menu shows both lines with your real path under **Settings → AI tools (MCP)**.

The first time, macOS may ask whether `security` can read Homestack's key from your Keychain. Click **Always Allow**.

## What it can do

| Tool | What it does | Changes things? |
|---|---|---|
| `list_vms`, `host_status` | VMs, sizes, usage; host memory, disk and limits | no |
| `create_vm`, `start_vm`, `stop_vm` | Make and run VMs (any distro, server or desktop, shared network) | yes |
| `delete_vm` | Delete a VM, its disk and snapshots | **destructive** |
| `run_command` | Run a bash command in a VM (optionally with a checkpoint first) | yes |
| `deploy` | Checkpoint, run deploy commands, **roll back automatically if they fail** | yes |
| `snapshot_vm`, `list_snapshots` | Save and list save points | yes / no |
| `restore_snapshot`, `delete_snapshot` | Roll back (current state is saved first), remove a snapshot | **destructive** |
| `clone_vm` | Copy a VM | yes |
| `list_ports`, `ssh_command` | What's listening in a VM; the command to open a shell | no |
| `export_vm`, `import_vm` | Save a VM as a `.hsvm` file in ~/Downloads; import one | yes |
| `get_job` | Check on a long task (creating, cloning, exporting...) | no |

Destructive tools are marked as such, so MCP apps ask you before running them. Long tasks return a job id after
about 50 seconds, and the assistant can check on them with `get_job`.

## Try it

> Make an Ubuntu VM called `pg`, install PostgreSQL 16, and create a database called `app`.

> Snapshot `api`, then deploy: `cd app && git pull && make migrate && make restart`. Roll back if it fails.

> Clone `pg` as `pg-test` and drop all tables in the clone.

## How it connects

In this order:

1. `HOMESTACK_AGENT_URL` and `HOMESTACK_TOKEN` environment variables, if you set them.
2. **Same Mac:** the agent on `127.0.0.1:7878`, using the key the installer put in your Keychain.
3. **Separate host Mac:** its own SSH tunnel to the host Mac, using the Homestack app's SSH settings and Keychain key.

It never listens on a port itself; it only talks over stdin/stdout to the app that started it.

## Protocol

Supports MCP **2026-07-28** (stateless, `server/discover`) and the earlier `initialize`-based versions
(2025-11-25, 2025-06-18, 2025-03-26, 2024-11-05), so it works with both new and older MCP apps.
