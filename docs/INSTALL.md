# Install guide

About 10 minutes, mostly waiting for downloads. You only type a few commands; the app does the rest.

**First, pick where your VMs run:**

- **On this Mac** (most people): follow steps 1 and 2a.
- **On a spare Mac at home** that you use from this one: follow steps 1 and 2b.

You can switch later in Settings → Connect.

## 1. Install the app

Open Terminal and paste:

```bash
xcode-select --install   # Apple's command line tools. Skip if you already have them
git clone https://github.com/adi-075/Homestack.git ~/Developer/Homestack
cd ~/Developer/Homestack/app && ./scripts/bundle.sh --install && open /Applications/Homestack.app
```

A Homestack icon appears in the menu bar (top right). Click it → **Start the guided tour**.

> Keep the folder in `~/Developer`. An iCloud-synced Desktop or Documents folder slows the build down.

## 2a. VMs on this Mac

1. In the tour, pick **On this Mac**.
2. Click **Open it in Terminal for me**. Type your Mac password when asked.
3. Wait for it to say **Done**, then click **It finished** in the tour.

That's it. Skip to [Your first VM](#3-your-first-vm).

## 2b. VMs on a spare Mac

On the **spare Mac**, turn on **Remote Login** (System Settings → General → Sharing).

1. In the tour on **this Mac**, pick **On another Mac**. It makes keys and shows a command.
2. On the **spare Mac**, open Terminal and paste that command. It ends by printing a **pairing code** (starts with `hs1:`).
3. Paste the pairing code back into the tour on this Mac.
4. The tour tests the connection and tells you exactly what's wrong, if anything.

Keep the spare Mac plugged in, and turn off sleep (System Settings → Energy → "Prevent automatic sleeping").

### Reach your VMs from anywhere (optional)

At home it just works. To use the spare Mac's VMs from a café or campus:

1. Install [Tailscale](https://tailscale.com/download) on **both** Macs and sign in to the **same account**.
   Leave "Tailscale SSH" off.
2. In Homestack: Settings → Connect → **Anywhere, with Tailscale** → **Find**.

No router changes. At home Homestack still connects directly.

## 3. Your first VM

Menu → **New VM**:

1. Give it a name, like `web1`.
2. Pick a distro (Ubuntu is a safe start) and a size (**Medium** is fine).
3. Click **Create VM**.

The first VM of each distro downloads about 1 GB, so it takes a few minutes. After that, new VMs take seconds.

When it says **Running**, click the **terminal button** to log in. Next steps: [How to use Homestack](GUIDE.md).

## Updates

Homestack checks GitHub every few hours. When there's something new, it asks you. Click **Update Now**:
Terminal opens and updates everything. On the Mac that runs your VMs, type your password when asked.
Your VMs keep running. To check right away: menu → ⋯ → **Check for updates…**

## Something wrong?

On the Mac that runs your VMs:

```bash
cd ~/Developer/Homestack
./host/install.sh --check    # tells you what's wrong, changes nothing
./host/install.sh --repair   # fixes what it safely can
```

Then see [Troubleshooting](TROUBLESHOOTING.md).

## Removing Homestack

```bash
cd ~/Developer/Homestack && sudo ./host/uninstall-host.sh   # add --keep-vms to keep VM disks
```

Then menu → Settings → **Remove Homestack from this Mac**.

**What Homestack puts on your Mac**, all removed by the above:

- A hidden, non-admin user `vmhost`. It holds the agent and every VM, snapshot, export, setting and log. You get read-only access to each VM's folder (for Show in Finder) and nothing else in it.
- One startup file: `/Library/LaunchDaemons/dev.homestack.agent.plist`.
- With a spare host Mac only: a hidden `hsjump` user that can only open tunnels.
- On the Mac you use: the app, `~/Library/Application Support/Homestack`, a few Keychain items, and a local
  signing key ("Homestack Local Signing"). One line in `~/.ssh/config` only if you turn that on.

Nothing goes into `/opt`, `/usr/local` or `/etc`, and your own account isn't changed.
