# Updates

## How updates work

Homestack checks GitHub for you. You don't need to run `./update.sh` by hand anymore.

1. **Check:** on launch, every 6 hours, and when you open the menu (at most once an hour), the
   app asks GitHub how many commits `main` has that this build doesn't. It's one anonymous,
   read-only request. Nothing about you or your VMs is sent.
2. **Ask:** when there's something new, Homestack asks once: **Update Now** or **Later**. The
   menu keeps an "Update available" row until you update.
3. **Update:** Homestack opens Terminal and runs `./update.sh` in the folder the app was built
   from. You see every step. On the Mac that runs your VMs, it asks for your password there,
   because updating the agent needs admin rights. The app itself never gets them.
4. **Your VMs keep running.** The agent restarts in about a second.

With two Macs, each Mac asks for itself. Update both so their versions match (the menu tells
you if they don't).

Turn checks off in **Settings → Check for updates automatically**. **Check for updates…** in
the ⋯ menu checks right away.

### Notes

- Checks need a build made by `./update.sh` or `app/scripts/bundle.sh` from a clean git clone.
  It records which commit and folder it came from.
- `update.sh` switches your clone to `main` if you're on another branch with no unsaved
  changes. With unsaved changes it stops and tells you.

| What | How |
|---|---|
| Lima and QEMU | `./host/install.sh --update` upgrades them with Homebrew (update.sh runs it on the Mac with your VMs) |
| Inside VMs | Most distros install security updates on their own. **Install updates** (per VM or all) and **Update** schedules cover the rest, restarting only if needed |

## Later: signed release downloads

For people who don't build from source, the plan is to publish signed, notarized releases
(`Homestack.app.zip` and a signed `SHA256SUMS`) and let the app download, verify and install
them. Until then, updates build from the git clone as above.
