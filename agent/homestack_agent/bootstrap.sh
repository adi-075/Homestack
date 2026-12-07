#!/bin/bash
# Runs once inside each new VM as root (piped over `limactl shell ... sudo bash -s`).
# The agent fills in the placeholder values below after validating them.
# Works on Debian/Ubuntu, Fedora, AlmaLinux/CentOS, Arch and openSUSE.
set -euo pipefail

VM_USER="@@VM_USER@@"
AUTHORIZED_KEY="@@AUTHORIZED_KEY@@"
BLOCK_LAN="@@BLOCK_LAN@@"
SHARED_NET="@@SHARED_NET@@"   # on the private network shared by Homestack VMs
DESKTOP="@@DESKTOP@@"
DESKTOP_STYLE="@@DESKTOP_STYLE@@"   # xfce | mate | lxqt | kde
VNC_PASSWORD="@@VNC_PASSWORD@@"

export DEBIAN_FRONTEND=noninteractive

# ---- which family is this? -----------------------------------------------------
# shellcheck source=/dev/null
. /etc/os-release
FAMILY=unknown
case " ${ID:-} ${ID_LIKE:-} " in
  *" debian "*|*" ubuntu "*) FAMILY=debian ;;
  *" fedora "*) [ "${ID:-}" = fedora ] && FAMILY=fedora || FAMILY=rhel ;;
  *" rhel "*|*" centos "*) FAMILY=rhel ;;
  *" arch "*) FAMILY=arch ;;
  *" suse "*|*" opensuse "*) FAMILY=suse ;;
esac
echo "homestack: setting up ${PRETTY_NAME:-Linux} (family: $FAMILY)"

pkg_install() {
  case "$FAMILY" in
    debian) apt-get update -q && apt-get install -y -q --no-install-recommends "$@" ;;
    fedora|rhel) dnf install -y -q "$@" ;;
    arch) pacman -Syu --noconfirm --needed "$@" ;;  # Arch: never a partial upgrade
    suse) zypper -n -q install --no-recommends "$@" ;;
    *) echo "homestack: unknown distro, skipping packages: $*" ;;
  esac
}

# ---- 1. login user -----------------------------------------------------------------
if ! id "$VM_USER" >/dev/null 2>&1; then
  useradd --create-home --shell /bin/bash "$VM_USER"
fi
install -d -m 700 -o "$VM_USER" -g "$(id -gn "$VM_USER")" "/home/$VM_USER/.ssh"
printf '%s\n' "$AUTHORIZED_KEY" > "/home/$VM_USER/.ssh/authorized_keys"
chown "$VM_USER:$(id -gn "$VM_USER")" "/home/$VM_USER/.ssh/authorized_keys"
chmod 600 "/home/$VM_USER/.ssh/authorized_keys"
mkdir -p /etc/sudoers.d
printf '%s ALL=(ALL) NOPASSWD:ALL\n' "$VM_USER" > /etc/sudoers.d/90-homestack
chmod 440 /etc/sudoers.d/90-homestack

# ---- 2. SSH: keys only ---------------------------------------------------------------
mkdir -p /etc/ssh/sshd_config.d
cat > /etc/ssh/sshd_config.d/90-homestack.conf <<'EOF'
PasswordAuthentication no
KbdInteractiveAuthentication no
PermitRootLogin no
X11Forwarding no
EOF
systemctl reload ssh 2>/dev/null || systemctl reload sshd 2>/dev/null || true

# ---- 3. firewall (nftables, same rules on every distro) ---------------------------------
pkg_install nftables
mkdir -p /etc/homestack
{
  echo 'table inet homestack {'
  echo '  chain input {'
  echo '    type filter hook input priority 0; policy drop;'
  echo '    ct state established,related accept'
  echo '    iif lo accept'
  echo '    meta l4proto { icmp, ipv6-icmp } accept'
  echo '    udp dport { 68, 546 } accept'
  echo '    tcp dport 22 accept'
  if [ "$SHARED_NET" = "true" ]; then
    echo '    ip saddr 192.168.104.0/24 accept'
  fi
  echo '  }'
  if [ "$BLOCK_LAN" = "true" ]; then
    echo '  chain output {'
    echo '    type filter hook output priority 0; policy accept;'
    echo '    ct state established,related accept'
    echo '    ip daddr 192.168.5.0/24 accept'
    if [ "$SHARED_NET" = "true" ]; then
      echo '    ip daddr 192.168.104.0/24 accept'
    fi
    echo '    ip daddr { 10.0.0.0/8, 172.16.0.0/12, 192.168.0.0/16, 169.254.0.0/16, 100.64.0.0/10 } drop'
    echo '    ip6 daddr fc00::/7 drop'
    echo '  }'
  fi
  echo '}'
} > /etc/homestack/firewall.nft
cat > /etc/systemd/system/homestack-firewall.service <<'EOF'
[Unit]
Description=Homestack firewall
Before=network-pre.target
Wants=network-pre.target

[Service]
Type=oneshot
RemainAfterExit=yes
ExecStartPre=-/usr/sbin/nft delete table inet homestack
ExecStart=/usr/sbin/nft -f /etc/homestack/firewall.nft
ExecStop=/usr/sbin/nft delete table inet homestack

[Install]
WantedBy=multi-user.target
EOF
systemctl daemon-reload
systemctl enable --now homestack-firewall.service

# ---- 4. automatic security updates -----------------------------------------------------
case "$FAMILY" in
  debian)
    pkg_install unattended-upgrades
    dpkg-reconfigure -f noninteractive unattended-upgrades || true
    ;;
  fedora|rhel)
    pkg_install dnf-automatic 2>/dev/null || pkg_install dnf5-plugin-automatic 2>/dev/null || true
    for f in /etc/dnf/automatic.conf /etc/dnf/dnf5-plugins/automatic.conf; do
      [ -f "$f" ] && sed -i 's/^apply_updates *=.*/apply_updates = yes/' "$f"
    done
    if [ ! -f /etc/dnf/automatic.conf ] && [ -d /etc/dnf ]; then
      mkdir -p /etc/dnf/dnf5-plugins
      printf '[commands]\napply_updates = yes\n' > /etc/dnf/dnf5-plugins/automatic.conf
    fi
    systemctl enable --now dnf-automatic.timer 2>/dev/null \
      || systemctl enable --now dnf5-automatic.timer 2>/dev/null \
      || systemctl enable --now dnf-automatic-install.timer 2>/dev/null || true
    ;;
  *)
    # Arch and openSUSE: updates are applied with Homestack's "Update" button or schedule.
    echo "homestack: no automatic updates on $FAMILY; use Update in Homestack"
    ;;
esac

# ---- 5. desktop (VNC only on 127.0.0.1 inside the VM) ------------------------------------------
if [ "$DESKTOP" = "true" ]; then
  case "$FAMILY:$DESKTOP_STYLE" in
    debian:xfce) pkg_install xfce4 xfce4-terminal ;;
    debian:mate) pkg_install mate-desktop-environment-core mate-terminal ;;
    debian:lxqt) pkg_install lxqt-core qterminal ;;
    debian:kde)  pkg_install kde-plasma-desktop konsole ;;
    fedora:xfce) dnf install -y -q @xfce-desktop-environment ;;
    fedora:mate) dnf install -y -q @mate-desktop-environment ;;
    fedora:lxqt) dnf install -y -q @lxqt-desktop-environment ;;
    fedora:kde)  dnf install -y -q @kde-desktop-environment ;;
    arch:xfce) pkg_install xfce4 ;;
    arch:mate) pkg_install mate mate-terminal ;;
    arch:lxqt) pkg_install lxqt qterminal ;;
    arch:kde)  pkg_install plasma-desktop konsole ;;
    *) echo "homestack: no $DESKTOP_STYLE desktop on $FAMILY" >&2; exit 1 ;;
  esac
  case "$FAMILY" in
    debian)
      pkg_install dbus-x11 x11-xserver-utils tigervnc-standalone-server tigervnc-common fonts-dejavu
      # Newer Debian/Ubuntu moved vncpasswd into tigervnc-tools; older ones don't have that package.
      command -v vncpasswd >/dev/null 2>&1 || command -v tigervncpasswd >/dev/null 2>&1 \
        || pkg_install tigervnc-tools || true
      ;;
    fedora) dnf install -y -q tigervnc-server dbus-x11 ;;
    arch) pkg_install tigervnc ;;
  esac
  case "$DESKTOP_STYLE" in
    xfce) SESSION="$(command -v startxfce4 || true)" ;;
    mate) SESSION="$(command -v mate-session || true)" ;;
    lxqt) SESSION="$(command -v startlxqt || true)" ;;
    kde)  SESSION="$(command -v startplasma-x11 || command -v startkde || true)" ;;
  esac
  if [ -z "${SESSION:-}" ]; then
    echo "homestack: the $DESKTOP_STYLE desktop installed, but its start command is missing" >&2
    exit 1
  fi
  XVNC="$(command -v Xvnc || command -v Xtigervnc || echo /usr/bin/Xvnc)"
  VNCPASSWD="$(command -v vncpasswd || command -v tigervncpasswd || true)"
  if [ -z "$VNCPASSWD" ]; then
    echo "homestack: the desktop installed, but its VNC password tool (vncpasswd) is missing" >&2
    exit 1
  fi
  install -d -m 700 -o "$VM_USER" -g "$(id -gn "$VM_USER")" "/home/$VM_USER/.vnc"
  printf '%s\n' "$VNC_PASSWORD" | "$VNCPASSWD" -f > "/home/$VM_USER/.vnc/passwd"
  chown "$VM_USER:$(id -gn "$VM_USER")" "/home/$VM_USER/.vnc/passwd"
  chmod 600 "/home/$VM_USER/.vnc/passwd"
  cat > /etc/systemd/system/homestack-vnc.service <<EOF2
[Unit]
Description=Homestack screen (VNC on 127.0.0.1 only)
After=network.target

[Service]
User=$VM_USER
ExecStart=$XVNC :1 -localhost -rfbport 5901 -geometry 1920x1080 -depth 24 -SecurityTypes VncAuth -PasswordFile /home/$VM_USER/.vnc/passwd -AlwaysShared
Restart=on-failure

[Install]
WantedBy=multi-user.target
EOF2
  cat > /etc/systemd/system/homestack-desktop.service <<EOF2
[Unit]
Description=Homestack desktop ($DESKTOP_STYLE)
After=homestack-vnc.service
Requires=homestack-vnc.service

[Service]
User=$VM_USER
Environment=DISPLAY=:1
Environment=HOME=/home/$VM_USER
ExecStartPre=/bin/sleep 2
ExecStart=/usr/bin/dbus-launch --exit-with-session $SESSION
Restart=on-failure
RestartSec=3

[Install]
WantedBy=multi-user.target
EOF2
  systemctl daemon-reload
  systemctl enable --now homestack-vnc.service homestack-desktop.service
fi

echo "homestack-bootstrap-ok"
