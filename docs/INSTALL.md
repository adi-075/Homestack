# Install guide

About 10 minutes, most of it waiting for downloads. Homestack runs VMs either **on the Mac you're using** (simplest)
or **on another Mac** at home that you use from this one. The guided tour asks which.

## Before you start

- macOS 13 or later, Apple silicon recommended, 40 GB+ free disk
- An admin account you know the password for
- The Apple Command Line Tools (they include `git`, `swift` and `python3`):

```bash
xcode-select --install
```

Keep Homestack in `~/Developer`, **not** on an iCloud-synced Desktop or Documents folder.

## 1. Build and open the app

```bash
git clone https://github.com/adi-075/Homestack.git ~/Developer/Homestack
cd ~/Developer/Homestack/app
./scripts/bundle.sh --install
open /Applications/Homestack.app
```

A Homestack icon appears in the menu bar (top right). Click it, then **Start the guided tour**.

## 2a. VMs on this Mac

Pick **On this Mac**. The tour makes an SSH key (it never leaves this Mac) and shows one command. Click
**Open it in Terminal for me**, or copy it into Terminal yourself:

```bash
cd ~/Developer/Homestack && ./host/install.sh --local --key '...'   # exact line comes from the tour
```

The installer checks the Mac, installs Lima and Python with Homebrew (asks first if Homebrew is missing), creates
the hidden user `vmhost` that your VMs run as, starts the agent, and prints a ✓ / ! / ✗ report. No Remote Login,
no second user, no pairing. Back in the tour, click **It finished**: it checks the install and you're done.

## 2b. VMs on another Mac

Pick **On another Mac**. On that Mac, turn on **Remote Login** (System Settings → General → Sharing), then:

1. **Make keys.** The app makes an SSH key and a token here. Secrets never leave this Mac.
2. **Run the host command on the other Mac** (sit at it, or use Screen Sharing):

   ```bash
   git clone https://github.com/adi-075/Homestack.git ~/Developer/Homestack && cd ~/Developer/Homestack
   ./host/install.sh --mode home --key '...' --token-hash ...   # exact line comes from the tour
   ```

   Besides what 2a does, this creates the locked-down `hsjump` user (tunnels only), builds the host menu on that
   Mac, and prints a **pairing code** (starts with `hs1:`).
3. **Paste the pairing code** back into the tour.
4. **Test.** The tour checks each step (network, SSH, agent) and tells you exactly what failed, if anything.

### Use your VMs from anywhere (Tailscale)

Want the host Mac's VMs (shells, desktop screens, everything) when you're away from home? Use **Tailscale**:

1. Install [Tailscale](https://tailscale.com/download) on **both** Macs and sign in to the **same account**.
   Keep the "Tailscale SSH" option off; Homestack uses normal SSH.
2. In the tour's "How will you reach your host Mac?" step, pick **Anywhere, with Tailscale**
   (or later: Settings → Connect → Anywhere, with Tailscale).
3. Click **Find** next to the Tailscale name. Homestack looks it up from Tailscale; you can also type it,
   for example `my-mac` or `my-mac.tail1234.ts.net`.

At home, Homestack still connects directly over your home network; away, it goes through Tailscale. No router
changes. A desktop VM's screen opens in Screen Sharing exactly as at home.

Already set up for home only? Nothing changes on the host Mac: install Tailscale on both Macs and switch the
Connect setting.

> WireGuard (a direct option with no outside servers) is built and coming soon. You can switch from one Mac to two later.

## 3. Optional: AI tools

Settings → **AI tools (MCP)** has a copy-paste line for Claude Code, Claude Desktop and Cursor. See [MCP.md](MCP.md).

Done. Click **New VM** to create your first one. The first VM of each distro downloads its image (about
0.5-1 GB), so it takes a few minutes. After that, new VMs are fast.

## Updating

Homestack checks for updates by itself and asks before installing them
([how it works](UPDATES.md)). To update by hand, run this in your Homestack folder (with two Macs, on both):

```bash
cd ~/Developer/Homestack && ./update.sh
```

It pulls the latest code, rebuilds the app, and on the Mac that runs your VMs it also updates the agent, Lima and QEMU.
Your VMs and settings are kept.

## Checking and repairing

On the Mac that runs your VMs:

```bash
./host/install.sh --check    # report only, changes nothing
./host/install.sh --repair   # fix what it safely can
```

The host menu has the same buttons under **Maintenance**. See [TROUBLESHOOTING.md](TROUBLESHOOTING.md) for common problems.

## Uninstalling

- **Host Mac:** `sudo ./host/uninstall-host.sh` (add `--keep-vms` to keep VM disks).
- **Client Mac:** Homestack menu → Settings → **Remove Homestack from this Mac**.
