# Install guide

About 15 minutes, most of it waiting for downloads. You need two Macs on the **same home Wi-Fi**:
the **Host Mac** (runs the VMs) and your **Client Mac** (where you use them).

> Remote access from outside your home (WireGuard / Tailscale) is **coming soon**. For now, both Macs
> must be on the same network.

## Before you start

| On the host Mac | On the client Mac |
|---|---|
| macOS 13 or later, Apple silicon recommended | macOS 13 or later |
| 40 GB+ free disk (check: Apple menu → About This Mac → More Info → Storage) | Apple Command Line Tools |
| An admin account you know the password for | |
| **Remote Login** on: System Settings → General → Sharing → Remote Login | |

Install the Command Line Tools on **both** Macs (they include `git` and `swift`):

```bash
xcode-select --install
```

Keep Homestack in `~/Developer`, **not** on an iCloud-synced Desktop or Documents folder.
iCloud would sync build files and setup files between your Macs and mix them up.

## 1. Client Mac: build and open the app

```bash
git clone https://github.com/adi-075/Homestack.git ~/Developer/Homestack
cd ~/Developer/Homestack/app
./scripts/bundle.sh --install
open /Applications/Homestack.app
```

A Homestack icon appears in the menu bar (top right). Click it, then **Start the guided tour**.

## 2. Follow the tour

1. **Make keys.** The app makes an SSH key and a token on your client Mac. Secrets never leave it.
2. **Copy the host Mac command.** The tour shows two commands. Run them **on the host Mac** in Terminal
   (sit at it, or use Screen Sharing):

   ```bash
   git clone https://github.com/adi-075/Homestack.git ~/Developer/Homestack && cd ~/Developer/Homestack
   ./host/install.sh --mode home --key '...' --token-hash ...   # exact line comes from the tour
   ```

   The installer:
   - checks the Mac (macOS version, disk, Remote Login, Homebrew)
   - installs Lima, Python and QEMU with Homebrew (asks first if Homebrew is missing)
   - creates the hidden users `vmhost` and `hsjump` and starts the agent
   - builds and opens the **host menu** on the host Mac
   - prints a ✓ / ! / ✗ report and a **pairing code** (starts with `hs1:`)

3. **Paste the pairing code** back into the tour on your client Mac.
4. **Test.** The tour checks each step (network, SSH, agent) and tells you exactly what failed, if anything.

Done. Click **New VM** to create your first one. The first VM of each distro downloads its image (about
0.5-1 GB), so it takes a few minutes. After that, new VMs are fast.

## Updating

Run this on **each** Mac:

```bash
cd ~/Developer/Homestack && ./update.sh
```

It pulls the latest code, rebuilds the app, and on the host Mac also updates the agent, Lima and QEMU.
Your VMs and settings are kept.

## Checking and repairing

On the host Mac:

```bash
./host/install.sh --check    # report only, changes nothing
./host/install.sh --repair   # fix what it safely can
```

The host menu has the same buttons under **Maintenance**. See [TROUBLESHOOTING.md](TROUBLESHOOTING.md) for common problems.

## Uninstalling

- **Host Mac:** `sudo ./host/uninstall-host.sh` (add `--keep-vms` to keep VM disks).
- **Client Mac:** Homestack menu → Settings → **Remove Homestack from this Mac**.
