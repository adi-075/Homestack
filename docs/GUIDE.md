# How to use Homestack

Everything happens from the Homestack icon in your menu bar. Each VM is one row with a few buttons and a **⋯** menu.

## The basics

| I want to… | Do this |
|---|---|
| Make a VM | **New VM** → name, distro, size → **Create VM** |
| Log in to a VM | Click its **terminal button** (`>_`) |
| Open it in VS Code | VM **⋯** → **Open shell in VS Code** |
| Stop or start it | The **■** / **▶** button |
| Delete it | VM **⋯** → **Delete…** |
| Keep it from stopping on its own | VM **⋯** → **Keep awake (no auto-stop)** (a cup icon shows) |

Stopped VMs use no memory. Homestack stops a VM by itself after 30 idle minutes (nobody logged in, low CPU), and
when the Mac runs critically low on memory. **Keep awake** turns both off for that VM.

## Desktop VMs (a Linux screen)

Only on Macs with **16 GB+ memory and 8+ cores** (not a plain M1). Desktops are heavy.

1. **New VM** → **Desktop**, then pick a desktop style:

   | Style | Good for | Memory |
   |---|---|---|
   | **XFCE** | Simple and quick (default) | 2 GB+ |
   | **MATE** | Classic, a bit more polished | 2 GB+ |
   | **LXQt** | Lightest | 2 GB+ |
   | **KDE Plasma** | Most modern look | 4 GB+ |

2. Wait until it's **Running** and the spinner is gone. The first time takes 10–20 minutes while the desktop installs.
3. Click the **screen button** (or VM **⋯** → **View screen**). macOS Screen Sharing opens and logs in for you.

## Snapshots (save and undo)

- **Save:** VM **⋯** → **Take snapshot**. Do this before anything risky.
- **Undo:** VM **⋯** → **Snapshots…** → pick one → **Restore**. Your current state is saved first, so you can undo the undo.

Snapshots take almost no space until the VM changes.

## Copy and share

- **Clone:** VM **⋯** → **Clone…**. A copy with its own name and identity.
- **Share with someone:** VM **⋯** → **Export as .hsvm file…**. You get one file. They use menu **⋯** → **Import a VM (.hsvm)…** in
  their own Homestack. [More on sharing](SHARING.md).

## Reach a web app inside a VM

VM **⋯** → **Open ports…** → pick the port (for example `3000`) → **Forward**. Now open `http://localhost:3000` on your Mac.

## VMs that talk to each other

Turn on **Shared network** when creating each VM. They reach each other by name, for example `lima-db.internal`.
Your home network stays blocked either way.

## Schedules

Menu → **Schedules** → for example "snapshot every night at 3", "install updates on Sundays", "start at 9 on weekdays".

## Updates

- **Homestack itself:** it asks you when there's an update. Click **Update Now**.
- **Inside your VMs:** most distros install security updates on their own. For the rest: VM **⋯** → **Install updates**,
  or ⋯ → **Install updates on all running VMs**.

## Let AI tools drive your VMs

Settings → **AI tools (MCP)** → copy the line for Claude Code, Claude Desktop or Cursor. Then ask, for example,
"make a Debian VM and install Postgres". [Details](MCP.md).

## Command line (optional)

On the Mac that runs your VMs:

```bash
alias homestack='sudo -u vmhost -H /Users/vmhost/homestack/venv/bin/homestack'
homestack ls          # list VMs
homestack top         # live CPU and memory
homestack --help      # everything else
```

## Where to go next

- Problems: [Troubleshooting](TROUBLESHOOTING.md)
- How it's kept safe: [Security](SECURITY.md)
- Coming from Proxmox: [Proxmox comparison](PROXMOX.md)
