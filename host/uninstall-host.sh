#!/bin/bash
# Removes Homestack from the host Mac completely.
#
#   sudo ./host/uninstall-host.sh              # everything, including all VMs
#   sudo ./host/uninstall-host.sh --keep-vms   # remove Homestack, keep the vmhost user and its VMs
#
# Afterwards, remove the UDP port forward on your router if you used WireGuard,
# and `brew uninstall lima qemu wireguard-tools` if you don't need them.
set -euo pipefail

[ "$(id -u)" = 0 ] || { echo "Run with sudo." >&2; exit 1; }
KEEP_VMS=0
[ "${1:-}" = "--keep-vms" ] && KEEP_VMS=1

if [ "$KEEP_VMS" = 0 ]; then
  printf 'This deletes Homestack AND every VM and disk on this Mac. Type "delete" to go on: '
  read -r answer
  [ "$answer" = "delete" ] || { echo "Cancelled."; exit 1; }
fi

# Stop services.
for plist in /Library/LaunchDaemons/dev.homestack.agent.plist /Library/LaunchDaemons/dev.homestack.wireguard.plist; do
  [ -f "$plist" ] || continue
  launchctl bootout system "$plist" 2>/dev/null || true
  rm -f "$plist"
done
for conf in /var/root/homestack/homestack.conf /etc/wireguard/homestack.conf; do
  [ -f "$conf" ] && /opt/homebrew/bin/wg-quick down "$conf" >/dev/null 2>&1 || true
done
rm -rf /var/root/homestack

# Files from older Homestack versions (0.1-0.2), if present.
rm -rf /opt/homestack
rm -f /usr/local/bin/homestack /etc/ssh/sshd_config.d/100-homestack.conf \
      /etc/wireguard/homestack.conf /var/log/homestack-wireguard.log

# The jump user always goes.
if id hsjump >/dev/null 2>&1; then
  sysadminctl -deleteUser hsjump >/dev/null 2>&1 || true
fi

if [ "$KEEP_VMS" = 1 ]; then
  rm -rf /Users/vmhost/homestack /Users/vmhost/.config/homestack
  echo "Removed Homestack. Kept the vmhost user and its VMs (in /Users/vmhost/.lima)."
else
  if id vmhost >/dev/null 2>&1; then
    # Stop VMs cleanly, then remove the user and its home (all VMs and disks).
    sudo -u vmhost -H /opt/homebrew/bin/limactl list -q 2>/dev/null | while read -r vm; do
      sudo -u vmhost -H /opt/homebrew/bin/limactl stop --force "$vm" >/dev/null 2>&1 || true
    done
    sysadminctl -deleteUser vmhost >/dev/null 2>&1 || true
    rm -rf /Users/vmhost
  fi
  echo "Homestack is gone. Nothing of it is left on this Mac."
fi
