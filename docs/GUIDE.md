# How to use Homestack

Click the Homestack icon in your menu bar. Each VM is one row with a few buttons and a **⋯** menu.
For more room, click **Open**: the Homestack window lists your VMs on the left. Pick one to open its screen or a
terminal, and to see its live CPU and memory, network details, ports and snapshots.

## The basics

| I want to… | Do this |
|---|---|
| Make a VM | **New VM** → name, distro, size → **Create VM** |
| Log in to a VM | Click its **terminal button** (`>_`) |
| Open it in VS Code | VM **⋯** → **Open shell in VS Code** |
| Stop or start it | The **■** / **▶** button |
| Delete it | VM **⋯** → **Delete…** |
| See its files in Finder | VM **⋯** → **Show in Finder** (on the Mac that runs your VMs; read-only) |
| Change its hostname | Type one in **Hostname** when creating, or later: VM **⋯** → **Change hostname…** |
| Keep it from stopping on its own | VM **⋯** → **Keep awake (no auto-stop)** (a cup icon shows) |
| Free up disk space | **Open** → **Storage & memory** → **Free Up…** (removes downloads and exports; never VMs) |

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

2. Wait. The row shows what it's doing ("Installing the XFCE desktop · 12 min"). The first time takes 10–30 minutes.
3. When it's ready, **the desktop opens by itself** and logs you in. Later, use the **screen button**
   (or VM **⋯** → **View screen**).

**For the smoothest screen, install FreeRDP once:** `brew install freerdp`. Desktops then open over Remote
Desktop (RDP): smoother, no tearing, the desktop resizes to your window, and copy-paste works both ways.
Homestack logs you in. Without FreeRDP it uses Windows App or Jump Desktop if you have one (the password is
copied for you), or else macOS Screen Sharing. VM **⋯** → **View screen with Screen Sharing** always uses
Screen Sharing.

## Kali Linux

**New VM** → **Kali Linux**. Homestack downloads Kali's official ARM64 cloud image (about 220 MB, once),
checks it against Kali's published checksum, and sets it up like any other VM. As a desktop it uses Kali's
own XFCE look.

The cloud image is minimal, so Kali's tools aren't preinstalled. Add them inside the VM:

```bash
sudo apt update && sudo apt install -y kali-linux-default   # the usual toolset (several GB)
```

Kali is a rolling release, so it doesn't update itself: use VM **⋯** → **Install updates**, or an update schedule.
Take a snapshot first if you're mid-project.

## A QEMU VM's own screen

QEMU VMs share their real screen, like a monitor plugged into the VM: VM **⋯** → **View VM screen (from power-on)**.

- See boot messages while a VM starts, which shows exactly where it's stuck if it never finishes.
- Log in at the console, or install any desktop you like (even GNOME) and use it there.
- It opens in Screen Sharing. The screen is only reachable from the Mac itself (or through Homestack's tunnel),
  with a password.

Apple Virtualization VMs don't have this. Use desktop VMs and **View screen** for those.

## Omarchy (Arch + Hyprland)

Omarchy needs real 3D graphics, which Homestack's streamed screens can't give it. UTM (free) can, so Homestack
hands it off: **Open** → **Omarchy (in UTM)** → **Set Up Omarchy**.

1. Install [UTM](https://mac.getutm.app) if you don't have it.
2. For smooth graphics: UTM → Settings → Display → Renderer Backend → **Apple Core OpenGL**.
3. Click **Set Up Omarchy**. Homestack downloads Omarchy's official ARM installer (about 4 GB, once), checks it
   against Omarchy's published SHA-256, then makes and starts the VM in UTM (QEMU, GPU display, 64 GB disk).
   macOS asks once whether Homestack may control UTM.
4. Follow Omarchy's installer in UTM's window. When it's done, shut down, clear the VM's CD/DVD drive in UTM,
   and start it again.

The VM belongs to UTM from then on. Only on Macs with 16 GB+ memory and 8+ cores (not a plain M1).

## Snapshots (save and undo)

- **Save:** VM **⋯** → **Take snapshot**. Do this before anything risky.
- **Undo:** VM **⋯** → **Snapshots…** → pick one → **Restore**. Your current state is saved first, so you can undo the undo.

Snapshots take almost no space until the VM changes.

## Copy and share

- **Clone:** VM **⋯** → **Clone…**. A copy with its own name and identity.
- **Share with someone:** VM **⋯** → **Export as .hsvm file…**. You get one file. They use menu **⋯** → **Import a VM (.hsvm)…** in
  their own Homestack. [More on sharing](SHARING.md).

## Import a disk image

Menu **⋯** → **Import a disk image (.qcow2, .vmdk, .ova…)…** makes a server VM from a standard disk file.

| File | Works? |
|---|---|
| **Cloud images** (`.qcow2`, `.img`, `.raw`), ARM64 | ✅ Best choice. Ubuntu, Debian and Fedora publish them |
| VirtualBox, VMware, Hyper-V (`.vdi`, `.vmdk`, `.vhdx`, `.vhd`, `.ova`) | ⚠️ Converted automatically, but most won't finish setup (no cloud-init) |
| Anything for Intel/AMD PCs (x86_64) | ❌ Can't run on Apple silicon. Homestack tells you before trying |

Homestack checks the file first (it must be a single, self-contained disk), converts it, and adds your login.
If a disk can't work, you get a clear reason instead of a VM that never starts. Needs QEMU's tools on the Mac
that runs your VMs: `brew install qemu`.

**Try it:** download Ubuntu's ARM64 cloud image from
[cloud-images.ubuntu.com](https://cloud-images.ubuntu.com/releases/) (the file ending in `-server-cloudimg-arm64.img`)
and import it.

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
