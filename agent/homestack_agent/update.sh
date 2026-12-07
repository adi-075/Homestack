#!/bin/bash
# Installs all available updates inside a VM (the "Update" button / patch schedule).
# Runs as root via `limactl shell ... sudo bash -s`.
set -euo pipefail
export DEBIAN_FRONTEND=noninteractive
# shellcheck source=/dev/null
. /etc/os-release
case " ${ID:-} ${ID_LIKE:-} " in
  *" debian "*|*" ubuntu "*)
    apt-get update -q
    apt-get -y -q -o Dpkg::Options::=--force-confdef -o Dpkg::Options::=--force-confold full-upgrade
    apt-get -y -q autoremove ;;
  *" fedora "*|*" rhel "*|*" centos "*) dnf -y -q upgrade --refresh ;;
  *" arch "*) pacman -Syu --noconfirm ;;
  *" suse "*|*" opensuse "*) zypper -n refresh && zypper -n update ;;
  *) echo "homestack: don't know how to update ${ID:-this distro}"; exit 1 ;;
esac
if [ -f /var/run/reboot-required ] || { command -v needs-restarting >/dev/null && ! needs-restarting -r >/dev/null 2>&1; }; then
  echo "homestack-reboot-needed"
fi
echo "homestack-update-ok"
