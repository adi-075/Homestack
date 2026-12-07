# Updates

## Today

| What | How |
|---|---|
| Homestack | `./update.sh` rebuilds the app and, on the Mac that runs your VMs, also runs `host/install.sh --update`. With two Macs, run it on both. |
| Lima and QEMU | `./host/install.sh --update` upgrades them with Homebrew |
| Inside VMs | Most distros install security updates on their own. **Install updates** (per VM or all) and **Update** schedules cover the rest, restarting only if needed |
| Version check | With two Macs, the menu shows a note when they're on different versions |

## Planned: automatic updates from GitHub (placeholder)

The hooks are in place but switched off:

- `app/Sources/Homestack/UpdateChecker.swift`: `repo` (set to `adi-075/Homestack`) and `isEnabled` (off)
- Settings → "Check for updates automatically" (shown as coming soon)
- `update.sh`: `REPO=adi-075/Homestack` (downloads the latest code when the folder isn't a git clone)

How it will work:

1. **Publish** signed releases on GitHub: `Homestack.app.zip` (Developer ID signed and
   notarized), `homestack-agent.tar.gz`, and a `SHA256SUMS` file signed with a minisign key
   whose public half is built into the app.
2. **Check:** once a day, only while the menu is open, the app asks GitHub for the latest
   release. No background polling and no tracking.
3. **Verify:** before installing anything, check the SHA-256 and the signature. If either
   fails, nothing is installed.
4. **Install:**
   - Client Mac: replace the app, relaunch.
   - Host Mac: the app asks you to confirm, then runs `install.sh --update` (it needs an admin
     password). VMs keep running, and the agent restarts in about a second.
5. **Roll back:** keep the previous agent's venv as `venv.previous`. If the new agent fails its
   health check, switch back automatically.
6. **Channels:** `stable` by default; an optional `beta` for testers.

Until then, `./update.sh` does the same steps by hand.
