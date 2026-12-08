# Troubleshooting

## Quick fixes

| Problem | Fix |
|---|---|
| A VM stopped by itself | Idle auto-stop or low memory. VM **⋯** → **Keep awake (no auto-stop)**, then ▶ |
| "Couldn't reach the screen" | The desktop is still installing (10–20 min the first time) or booting (about 1 min). Wait, then try again |
| Can't pick **Desktop** in New VM | Desktops need 16 GB+ memory and 8+ cores. Use a server VM on smaller Macs |
| Creating a VM failed | The menu shows the reason in red. Read it, close it with ✕, and try again |
| Everything is slow | The Mac is low on memory. Stop VMs and apps you aren't using |
| Keychain asks for your password | Click **Always Allow**. It stops asking after the first update with stable signing |
| No Homestack icon in the menu bar | Run `./host/install.sh --repair`. A crowded menu bar can also hide it |
| Importing a disk image failed | The red message says why. Most often: it's for Intel PCs, or it has no cloud-init. Use an ARM64 cloud image |
| Arch Linux isn't in the list | It doesn't boot on Apple silicon yet, so it's hidden there |

## Still stuck?

Run the health check on the Mac that runs your VMs. It finds and explains most problems:

```bash
cd ~/Developer/Homestack && ./host/install.sh --check
```

`--repair` fixes what it safely can. Then [open an issue](https://github.com/adi-075/Homestack/issues/new/choose)
and paste the `--check` output (it has no secrets).

## Two-Mac setups: connecting

These only apply if your VMs run on a separate host Mac. With VMs on the same Mac, there's no SSH tunnel to break.


**"Connection closed" right after the key is accepted**
macOS refuses logins for users whose shell isn't in `/etc/shells`. Homestack ≥ 0.4 sets `hsjump`'s
shell to `/bin/sh` (it still can't run commands; the key only allows tunnels). Run `./host/install.sh --repair`.

**"Permission denied" even with the right key**
Remote Login may be limited to certain users. `--repair` adds `hsjump` to the Remote Login access list.
You can also check System Settings → General → Sharing → Remote Login (i) → "Allow access for".

**"Can't open user config file …/Application"**
An old SSH config broke on the space in "Application Support". Update both Macs (`./update.sh`). The new
config quotes the path.

**"Address already in use" (port 17878)**
A leftover tunnel from a crash. The app now cleans it up on its own. If it ever sticks, quit Homestack,
then run `pkill -f 127.0.0.1:17878` and reopen.

**It worked at home but not at a café**
Away from home you need Tailscale: install it on both Macs, sign in to the same account, and set
Settings → Connect → **Anywhere, with Tailscale**. See [INSTALL.md](INSTALL.md#reach-your-vms-from-anywhere-optional).

**Tailscale: "Couldn't find it"**
Open Tailscale on both Macs and check they're signed in to the same account and show as connected. The host Mac
must be awake. You can also type its name from the Tailscale menu (for example `my-mac.tail1234.ts.net`).

**Tailscale connects but SSH is refused**
Turn on Remote Login on the host Mac, and keep the "Tailscale SSH" option off (Homestack uses normal SSH).

**Can't find the host Mac on the network**
Make sure both Macs are on the same Wi-Fi (not a guest network) and the host Mac isn't asleep. In
System Settings → Energy on the host Mac, turn on "Prevent automatic sleeping" and "Wake for network access".

## The menu bar icon

**I don't see the Homestack icon**
Run `./host/install.sh --repair` on the Mac that runs your VMs. It builds the menu app, installs it, opens it, and sets it to open at
login. It needs the Command Line Tools (`xcode-select --install`). If the menu bar is crowded (especially with a notch),
the icon can hide behind other icons. Quit a few menu bar apps to check.

**"Homestack wants to use your Keychain"**
Click **Always Allow**. Builds are signed with a local key that stays the same, so macOS asks once and then
remembers. (Older builds changed signature every update, which is why it used to ask each time.)

**A separate host Mac with no screen, no menu wanted**
Run the installer with `HOMESTACK_NO_MENU=1`.

## VMs

**Creating a VM takes a long time**
The first VM of each distro downloads its image. Later ones reuse it. Desktop VMs also install the desktop
(10–20 minutes, longer for KDE Plasma).

**"Not enough disk" / "over budget"**
Homestack keeps free space for macOS and counts each VM's maximum disk size. Delete unused VMs, or lower
the size when creating. VM disks are thin: a 20 GB disk uses about 2-3 GB at first.

**A VM stopped on its own**
That's idle auto-stop (no sessions and low CPU for 30 minutes) or memory pressure on the Mac that runs the VMs. Turn on **Keep awake** in the VM's ⋯ menu to stop both.
Change the timeout in the agent settings, or start it again.

**Screen Sharing shows a black screen**
Give a new desktop VM a minute after it starts. If it stays black, use **Restart** on the VM.

## Building

**`swift build` fails with a macro or `@State` error**
You need the Command Line Tools from macOS 13 or later. Run `softwareupdate --list` and install updates.

**The build is slow, or files show up on my other devices**
The project is in an iCloud-synced folder. Move it to `~/Developer`.

## Snapshots, clones and sharing

**"Not enough free space to take a snapshot"**
Homestack keeps free space for macOS. Open the Homestack window → **Storage & memory** → **Free Up…** (cached
downloads and old exports), or delete old snapshots.

**Snapshots use more space than expected**
They're APFS clones: free at first, then they grow as the VM changes. Old automatic snapshots are pruned
(`max_snapshots` per VM). If your disk isn't APFS, snapshots are full copies.

**Import says "This VM uses a QEMU disk"**
The VM was exported from a QEMU VM. Install QEMU (`brew install qemu`) and keep `qemu` in the agent's `engines`.

**Import says "made for x86_64"**
VMs made on an Intel Mac can't run with Apple Virtualization on Apple silicon.

## AI tools (MCP)

**"Can't find Homestack"**
Finish the guided tour first. If macOS asked whether `security` may use the Keychain, click **Always Allow**,
then restart your AI app.

**Long tasks say "still running"**
That's normal: creating, cloning and exporting can take minutes. The assistant can check with `get_job`.

## Same-Mac setups

**The tour says "Not installed yet"**
Wait for the installer in Terminal to print Done, then click **Check again**. If it failed, run
`./host/install.sh --repair` in your Homestack folder.

