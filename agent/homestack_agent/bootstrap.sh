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
export NEEDRESTART_MODE=a NEEDRESTART_SUSPEND=1  # Ubuntu's needrestart: no prompts or chatter during setup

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

# Package installs, tuned for a fresh VM: refresh the package index once (not per call), skip
# optional extras, download in parallel, and skip fsync/man-page work that only matters on real
# machines. Saves minutes on desktop VMs.
PKG_INDEX_FRESH=0
if [ "$FAMILY" = debian ]; then
  echo 'force-unsafe-io' > /etc/dpkg/dpkg.cfg.d/90-homestack-fast
  trap 'rm -f /etc/dpkg/dpkg.cfg.d/90-homestack-fast' EXIT  # never left behind, even on failure
  echo 'man-db man-db/auto-update boolean false' | debconf-set-selections 2>/dev/null || true
fi
pkg_install() {
  case "$FAMILY" in
    debian)
      if [ "$PKG_INDEX_FRESH" = 0 ]; then apt-get update -q && PKG_INDEX_FRESH=1; fi
      apt-get install -y -q --no-install-recommends "$@" ;;
    fedora|rhel)
      dnf install -y -q --setopt=install_weak_deps=False --setopt=max_parallel_downloads=10 "$@" ;;
    arch)
      # Arch: never a partial upgrade. Sync and upgrade once, then just install.
      if [ "$PKG_INDEX_FRESH" = 0 ]; then pacman -Syu --noconfirm && PKG_INDEX_FRESH=1; fi
      pacman -S --noconfirm --needed "$@" ;;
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
case "$FAMILY:${ID:-}" in
  debian:kali)
    # Kali is a rolling release: updating unattended can break tools mid-engagement. Use Update.
    echo "homestack: Kali updates with Homestack's Update button or schedule, not on its own"
    ;;
  debian:*)
    pkg_install unattended-upgrades
    dpkg-reconfigure -f noninteractive unattended-upgrades || true
    ;;
  fedora:*|rhel:*)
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
  # Desktop and screen-sharing packages in one go: one dependency solve, one download pass.
  case "$FAMILY" in
    debian) VNC_PKGS="dbus-x11 x11-xserver-utils tigervnc-standalone-server tigervnc-common fonts-dejavu xrdp xorgxrdp" ;;
    fedora) VNC_PKGS="tigervnc-server dbus-x11 xrdp xorgxrdp" ;;
    arch) VNC_PKGS="tigervnc" ;;
    *) VNC_PKGS="" ;;
  esac
  case "$FAMILY:$DESKTOP_STYLE" in
    debian:xfce)
      if [ "${ID:-}" = kali ]; then DESK_PKGS="kali-desktop-xfce xfce4-terminal"  # Kali's own look and menus
      else DESK_PKGS="xfce4 xfce4-terminal"; fi ;;
    debian:mate) DESK_PKGS="mate-desktop-environment-core mate-terminal" ;;
    debian:lxqt) DESK_PKGS="lxqt-core qterminal" ;;
    debian:kde)  DESK_PKGS="kde-plasma-desktop konsole" ;;
    fedora:xfce) DESK_PKGS="@xfce-desktop-environment" ;;
    fedora:mate) DESK_PKGS="@mate-desktop-environment" ;;
    fedora:lxqt) DESK_PKGS="@lxqt-desktop-environment" ;;
    fedora:kde)  DESK_PKGS="@kde-desktop-environment" ;;
    arch:xfce) DESK_PKGS="xfce4" ;;
    arch:mate) DESK_PKGS="mate mate-terminal" ;;
    arch:lxqt) DESK_PKGS="lxqt qterminal" ;;
    arch:kde)  DESK_PKGS="plasma-desktop konsole" ;;
    *) echo "homestack: no $DESKTOP_STYLE desktop on $FAMILY" >&2; exit 1 ;;
  esac
  # shellcheck disable=SC2086 # word splitting is intended: these are package lists
  pkg_install $DESK_PKGS $VNC_PKGS
  if [ "$FAMILY" = debian ]; then
    # Newer Debian/Ubuntu moved vncpasswd into tigervnc-tools; older ones don't have that package.
    command -v vncpasswd >/dev/null 2>&1 || command -v tigervncpasswd >/dev/null 2>&1 \
      || pkg_install tigervnc-tools || true
  fi
  # Newer KDE Plasma ships its X11 session as a separate package (Ubuntu 25.10+, Fedora 42+).
  # Screen sharing (VNC) needs that X11 session.
  if [ "$DESKTOP_STYLE" = kde ] && ! command -v startplasma-x11 >/dev/null 2>&1; then
    case "$FAMILY" in
      debian) pkg_install plasma-session-x11 kwin-x11 || pkg_install plasma-session-x11 || true ;;
      fedora) pkg_install plasma-workspace-x11 kwin-x11 || true ;;
      arch) pkg_install plasma-x11-session kwin-x11 || true ;;
    esac
  fi
  case "$DESKTOP_STYLE" in
    xfce) SESSION="$(command -v startxfce4 || true)" ;;
    mate) SESSION="$(command -v mate-session || true)" ;;
    lxqt) SESSION="$(command -v startlxqt || true)" ;;
    kde)  SESSION="$(command -v startplasma-x11 || command -v startkde || true)" ;;
  esac
  if [ -z "${SESSION:-}" ]; then
    if [ "$DESKTOP_STYLE" = kde ]; then
      echo "homestack: this distro's KDE Plasma has no X11 session, which screen sharing needs. Pick XFCE, MATE or LXQt" >&2
    else
      echo "homestack: the $DESKTOP_STYLE desktop installed, but its start command is missing" >&2
    fi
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
ExecStart=$XVNC :1 -localhost -rfbport 5901 -geometry 1920x1200 -depth 24 -SecurityTypes VncAuth -PasswordFile /home/$VM_USER/.vnc/passwd -AlwaysShared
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

  # Remote Desktop (RDP): smoother than VNC and resizes to your window. Only on 127.0.0.1, so it's
  # reachable through Homestack's SSH tunnel and nothing else. Same per-VM password as the screen.
  if [ -f /etc/xrdp/xrdp.ini ]; then
    sed -i -E 's|^port=.*|port=tcp://127.0.0.1:3389|' /etc/xrdp/xrdp.ini
    printf '%s:%s\n' "$VM_USER" "$VNC_PASSWORD" | chpasswd
    printf 'exec dbus-launch --exit-with-session %s\n' "$SESSION" > "/home/$VM_USER/.xsession"
    chown "$VM_USER:$(id -gn "$VM_USER")" "/home/$VM_USER/.xsession"
    chmod 644 "/home/$VM_USER/.xsession"
    # Debian/Ubuntu: let xrdp read its TLS key.
    getent group ssl-cert >/dev/null 2>&1 && usermod -aG ssl-cert xrdp 2>/dev/null || true
    # Desktops over RDP otherwise ask for an admin password to "create a color managed device".
    if [ -d /etc/polkit-1/rules.d ]; then
      cat > /etc/polkit-1/rules.d/45-homestack-rdp.rules <<'EOF2'
polkit.addRule(function(action, subject) {
  if (action.id.indexOf("org.freedesktop.color-manager.") === 0) { return polkit.Result.YES; }
});
EOF2
    fi
    systemctl enable xrdp-sesman.service >/dev/null 2>&1 || true
    systemctl enable xrdp.service >/dev/null 2>&1 || true
    systemctl restart xrdp-sesman.service xrdp.service 2>/dev/null || systemctl restart xrdp.service || true
  fi
fi

# Back to normal, careful package installs for everyday updates.
rm -f /etc/dpkg/dpkg.cfg.d/90-homestack-fast

echo "homestack-bootstrap-ok"
