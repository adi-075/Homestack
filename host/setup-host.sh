#!/bin/bash
# Homestack host setup for the host Mac.
#
# The easiest way to get this command is the Homestack app's guided tour: it
# fills in every value for you. By hand:
#
#   sudo ./host/setup-host.sh --key "ssh-ed25519 AAAA..." --token-hash <64 hex> \
#        --mode home|wireguard|tailscale [--wg-peer <client Mac WireGuard public key>] \
#        [--wg-port 51820] [--dry-run]
#
# What it does:
#   1. Creates "vmhost": a hidden, NON-admin user. The agent, every VM, every
#      disk, setting and log live in /Users/vmhost and nowhere else.
#   2. Creates "hsjump": a hidden user that can ONLY open SSH tunnels to the
#      agent and the VM SSH ports. The lockdown lives on its key line
#      (forced command, no terminal, tunnels only to Homestack's ports).
#   3. Adds one startup file: /Library/LaunchDaemons/dev.homestack.agent.plist
#   4. (wireguard mode) Adds a second startup file and /var/root/homestack/.
#   5. Prints a pairing code for the app.
#
# That's the whole footprint. Your own account, files and apps are never
# touched. host/uninstall-host.sh removes all of it.
set -euo pipefail

VMHOST=vmhost
JUMP=hsjump
PREFIX=/Users/$VMHOST/homestack          # agent lives inside vmhost's home
DAEMON=/Library/LaunchDaemons/dev.homestack.agent.plist
WG_DAEMON=/Library/LaunchDaemons/dev.homestack.wireguard.plist
WG_DIR=/var/root/homestack                # root's own home: private by design
WG_CONF=$WG_DIR/homestack.conf
REPO="$(cd "$(dirname "$0")/.." && pwd)"

PUBKEY=""
TOKEN_HASH=""
HOST_TOKEN_HASH=""
MODE=home
WG_PEER=""
WG_PORT=51820
DRY=0
while [ $# -gt 0 ]; do
  case "$1" in
    --key) PUBKEY="$2"; shift 2 ;;
    --token-hash) TOKEN_HASH="$2"; shift 2 ;;
    --host-token-hash) HOST_TOKEN_HASH="$2"; shift 2 ;;
    --mode) MODE="$2"; shift 2 ;;
    --wg-peer) WG_PEER="$2"; shift 2 ;;
    --wg-port) WG_PORT="$2"; shift 2 ;;
    --dry-run) DRY=1; shift ;;
    -h|--help) sed -n '2,24p' "$0"; exit 0 ;;
    *) echo "Unknown option: $1" >&2; exit 1 ;;
  esac
done

say()  { printf '\033[1;34m==>\033[0m %s\n' "$*"; }
warn() { printf '\033[1;33mwarning:\033[0m %s\n' "$*" >&2; }
die()  { printf '\033[1;31merror:\033[0m %s\n' "$*" >&2; exit 1; }
run()  { if [ "$DRY" = 1 ]; then printf '   [dry-run] %s\n' "$*"; else "$@"; fi; }

# ---- checks ---------------------------------------------------------------
[ "$(uname -s)" = "Darwin" ] || die "Run this on the host Mac (macOS)."
[ "$(id -u)" = 0 ] || [ "$DRY" = 1 ] || die "Run with sudo."

# Allow --key @file for people setting up by hand.
case "$PUBKEY" in @*) PUBKEY="$(head -n1 "${PUBKEY#@}")" ;; esac
case "$PUBKEY" in
  ssh-ed25519\ *|ecdsa-sha2-nistp256\ *|ecdsa-sha2-nistp384\ *|sk-ssh-ed25519@openssh.com\ *|sk-ecdsa-sha2-nistp256@openssh.com\ *|ssh-rsa\ *) ;;
  *) die "--key must be your client Mac's SSH public key (the guided tour gives you this command)." ;;
esac
printf '%s' "$TOKEN_HASH" | grep -Eq '^[0-9a-f]{64}$' || die "--token-hash must be 64 hex characters (from the guided tour)."
[ -z "$HOST_TOKEN_HASH" ] || printf '%s' "$HOST_TOKEN_HASH" | grep -Eq '^[0-9a-f]{64}$' || die "--host-token-hash must be 64 hex characters."
case "$MODE" in local|home|wireguard|tailscale) ;; *) die "--mode must be local, home, wireguard or tailscale." ;; esac
if [ "$MODE" = wireguard ] && [ "${HOMESTACK_EXPERIMENTAL_REMOTE:-0}" != 1 ]; then
  die "Remote access ($MODE) is coming soon. This version supports --mode home (home Wi-Fi)."
fi
if [ "$MODE" = wireguard ]; then
  printf '%s' "$WG_PEER" | grep -Eq '^[A-Za-z0-9+/]{42}[AEIMQUYcgkosw048]=$' || die "--wg-peer must be a WireGuard public key."
  printf '%s' "$WG_PORT" | grep -Eq '^[0-9]{2,5}$' || die "--wg-port must be a number."
fi

BREW_BIN=/opt/homebrew/bin
LIMACTL="$(command -v limactl || echo "$BREW_BIN/limactl")"
[ -x "$LIMACTL" ] || die "Lima not found. As your normal user run: brew install lima python"

PY=""
for c in "$BREW_BIN/python3.13" "$BREW_BIN/python3.12" "$BREW_BIN/python3.11" "$BREW_BIN/python3" python3; do
  if command -v "$c" >/dev/null 2>&1 && "$c" -c 'import sys; sys.exit(sys.version_info < (3, 11))' 2>/dev/null; then
    PY="$(command -v "$c")"; break
  fi
done
[ -n "$PY" ] || die "Python 3.11+ not found. As your normal user run: brew install python"
[ -x "$BREW_BIN/qemu-system-aarch64" ] \
  || warn "QEMU not installed: only Apple Virtualization VMs will be offered. For QEMU too: brew install qemu"

if [ "$MODE" = wireguard ]; then
  [ -x "$BREW_BIN/wg" ] && [ -x "$BREW_BIN/wg-quick" ] && [ -x "$BREW_BIN/wireguard-go" ] \
    || die "WireGuard tools not found. As your normal user run: brew install wireguard-tools"
  # Single quotes on purpose: the check runs inside the newer bash.
  # shellcheck disable=SC2016
  "$BREW_BIN/bash" -c 'exit $((BASH_VERSINFO[0] < 4))' 2>/dev/null \
    || die "wg-quick needs a newer bash. As your normal user run: brew install bash"
fi

if [ "$MODE" != local ] && ! systemsetup -getremotelogin 2>/dev/null | grep -qi ': on'; then
  warn "Remote Login looks off. Turn it on: System Settings > General > Sharing > Remote Login."
fi

randpw() { openssl rand -base64 30; }

make_user() {  # name, full name, shell
  if id "$1" >/dev/null 2>&1; then
    say "User $1 already exists, keeping it"
    return
  fi
  say "Creating hidden non-admin user $1"
  run sysadminctl -addUser "$1" -fullName "$2" -password "$(randpw)" -shell "$3" -home "/Users/$1"
  run dscl . -create "/Users/$1" IsHidden 1
  run createhomedir -c -u "$1" >/dev/null
}

# ---- 1 & 2: users -----------------------------------------------------------
make_user "$VMHOST" "Homestack VM host" /bin/zsh
# A real shell is required: macOS refuses SSH for accounts whose shell isn't in
# /etc/shells. Commands are still blocked by the forced command on its key line.
if [ "$MODE" != local ]; then  # same-Mac setups need no jump user and no Remote Login
make_user "$JUMP" "Homestack jump" /bin/sh
run dscl . -create "/Users/$JUMP" UserShell /bin/sh
if dscl . -read /Groups/com.apple.access_ssh >/dev/null 2>&1; then
  # Remote Login is limited to certain users; allow the jump user (not vmhost).
  run dseditgroup -o edit -a "$JUMP" -t user com.apple.access_ssh
  say "Allowed $JUMP to use Remote Login"
fi
fi

# ---- 3: agent install (inside vmhost's home) ----------------------------------------
say "Installing the agent into $PREFIX"
if [ "$DRY" = 0 ]; then
  sudo -u "$VMHOST" -H mkdir -p "$PREFIX"
  # Copy the source somewhere vmhost can read, install, then remove the copy.
  SRC="$(mktemp -d /tmp/homestack-src.XXXXXX)"
  cp -R "$REPO/agent/." "$SRC/"
  chown -R "$VMHOST" "$SRC"
  sudo -u "$VMHOST" -H "$PY" -m venv "$PREFIX/venv"
  sudo -u "$VMHOST" -H "$PREFIX/venv/bin/pip" install --quiet --upgrade pip
  sudo -u "$VMHOST" -H "$PREFIX/venv/bin/pip" install --quiet "$SRC"
  rm -rf "$SRC"
else
  printf '   [dry-run] create %s/venv as %s and install the agent\n' "$PREFIX" "$VMHOST"
fi

# ---- 4: agent config (as vmhost) ---------------------------------------------------
CFG="/Users/$VMHOST/.config/homestack/agent.toml"
say "Writing agent config as $VMHOST"
HOST_ARGS=()
[ -n "$HOST_TOKEN_HASH" ] && HOST_ARGS=(--host-token-sha256 "$HOST_TOKEN_HASH")
run sudo -u "$VMHOST" -H "$PREFIX/venv/bin/homestack-agent" init --force \
  --key "$PUBKEY" --token-sha256 "$TOKEN_HASH" ${HOST_ARGS[@]+"${HOST_ARGS[@]}"}
if [ "$DRY" = 0 ]; then
  sed -i '' "s|^limactl = .*|limactl = \"$LIMACTL\"|" "$CFG"
  # The admin running this gets read-only access to each VM's folder (Show in Finder).
  OWNER="${SUDO_USER:-}"
  if [ -n "$OWNER" ] && [ "$OWNER" != root ] && printf '%s' "$OWNER" | grep -Eq '^[A-Za-z0-9_][A-Za-z0-9_.-]{0,31}$'; then
    sed -i '' "s|^\(limactl = .*\)$|\1\\
owner_user = \"$OWNER\"|" "$CFG"
  fi
fi

# ---- 5a: jump user: tunnels only (rules live on the key line) ------------------------
if [ "$MODE" != local ]; then
say "Locking down $JUMP (tunnels only)"
JHOME="/Users/$JUMP"
run mkdir -p "$JHOME/.ssh"
if [ "$DRY" = 0 ]; then
  # Root-owned so the jump user can't change its own key or rules.
  # shellcheck disable=SC2024
  sudo -u "$VMHOST" -H "$PREFIX/venv/bin/homestack-agent" jump-keys > "$JHOME/.ssh/authorized_keys"
fi
run chown -R root:wheel "$JHOME/.ssh"
run chmod 755 "$JHOME/.ssh"
run chmod 644 "$JHOME/.ssh/authorized_keys"
fi

# ---- 5b: agent LaunchDaemon -----------------------------------------------------------
say "Installing LaunchDaemon (runs the agent as $VMHOST at boot)"
if [ "$DRY" = 0 ]; then
  cat > "$DAEMON" <<EOF
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
  <key>Label</key><string>dev.homestack.agent</string>
  <key>UserName</key><string>$VMHOST</string>
  <key>ProgramArguments</key>
  <array>
    <string>$PREFIX/venv/bin/homestack-agent</string>
    <string>serve</string>
  </array>
  <key>EnvironmentVariables</key>
  <dict>
    <key>HOME</key><string>/Users/$VMHOST</string>
    <key>PATH</key><string>$BREW_BIN:/usr/local/bin:/usr/bin:/bin:/usr/sbin:/sbin</string>
  </dict>
  <key>RunAtLoad</key><true/>
  <key>KeepAlive</key><true/>
  <key>ProcessType</key><string>Background</string>
  <key>StandardOutPath</key><string>/Users/$VMHOST/.local/state/homestack/launchd.log</string>
  <key>StandardErrorPath</key><string>/Users/$VMHOST/.local/state/homestack/launchd.log</string>
</dict>
</plist>
EOF
  chown root:wheel "$DAEMON"
  chmod 644 "$DAEMON"
  sudo -u "$VMHOST" -H mkdir -p "/Users/$VMHOST/.local/state/homestack"
  chmod 700 "/Users/$VMHOST/.local/state/homestack"
  launchctl bootout system "$DAEMON" 2>/dev/null || true
  launchctl bootstrap system "$DAEMON"
else
  printf '   [dry-run] write and load %s\n' "$DAEMON"
fi

# ---- 6: WireGuard (optional) ---------------------------------------------------------
WG_SERVER_PUB=""
if [ "$MODE" = wireguard ]; then
  say "Setting up WireGuard (only your client Mac can join)"
  if [ "$DRY" = 0 ]; then
    mkdir -p "$WG_DIR"
    chmod 700 "$WG_DIR"
    if [ -f "$WG_CONF" ]; then
      WG_PRIV="$(awk -F' = ' '/^PrivateKey/ {print $2}' "$WG_CONF")"
    else
      WG_PRIV="$("$BREW_BIN/wg" genkey)"
    fi
    WG_SERVER_PUB="$(printf '%s' "$WG_PRIV" | "$BREW_BIN/wg" pubkey)"
    umask 077
    # No routing or NAT: your client Mac can reach the host Mac itself (10.66.0.1)
    # and nothing else on your home network.
    cat > "$WG_CONF" <<EOF
[Interface]
Address = 10.66.0.1/24
ListenPort = $WG_PORT
PrivateKey = $WG_PRIV

[Peer]
# Your client Mac
PublicKey = $WG_PEER
AllowedIPs = 10.66.0.2/32
EOF
    umask 022
    cat > "$WG_DAEMON" <<EOF
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
  <key>Label</key><string>dev.homestack.wireguard</string>
  <key>ProgramArguments</key>
  <array>
    <string>$BREW_BIN/wg-quick</string>
    <string>up</string>
    <string>$WG_CONF</string>
  </array>
  <key>EnvironmentVariables</key>
  <dict>
    <key>PATH</key><string>$BREW_BIN:/usr/bin:/bin:/usr/sbin:/sbin</string>
  </dict>
  <key>RunAtLoad</key><true/>
</dict>
</plist>
EOF
    chown root:wheel "$WG_DAEMON"
    chmod 644 "$WG_DAEMON"
    "$BREW_BIN/wg-quick" down "$WG_CONF" >/dev/null 2>&1 || true
    launchctl bootout system "$WG_DAEMON" 2>/dev/null || true
    launchctl bootstrap system "$WG_DAEMON"
  else
    printf '   [dry-run] write %s and %s, start WireGuard\n' "$WG_CONF" "$WG_DAEMON"
  fi
fi

say "Checking the setup"
run sudo -u "$VMHOST" -H "$PREFIX/venv/bin/homestack-agent" doctor || true

if [ "$MODE" = local ]; then
  cat <<EOF

Done! Homestack runs VMs on this Mac. Open the Homestack menu at the top right of your screen.

Tip: to use the command line from your account, add this alias to ~/.zshrc:
  alias homestack='sudo -u $VMHOST -H $PREFIX/venv/bin/homestack'
EOF
  exit 0
fi

# ---- 7: pairing code -----------------------------------------------------------------------
HOSTKEY="$(cut -d' ' -f1,2 /etc/ssh/ssh_host_ed25519_key.pub 2>/dev/null || true)"
LAN_NAME="$(scutil --get LocalHostName 2>/dev/null || hostname -s).local"
PAIR="$(MODE="$MODE" HOSTKEY="$HOSTKEY" LAN_NAME="$LAN_NAME" WG_PUB="$WG_SERVER_PUB" WG_PORT="$WG_PORT" \
  "$PY" - <<'EOF'
import base64, json, os
d = {"v": 1, "mode": os.environ["MODE"], "lan": os.environ["LAN_NAME"], "hostkey": os.environ["HOSTKEY"]}
if os.environ["MODE"] == "wireguard":
    d["wg"] = {"pub": os.environ["WG_PUB"], "port": int(os.environ["WG_PORT"]),
               "server": "10.66.0.1", "client": "10.66.0.2/32"}
print("hs1:" + base64.b64encode(json.dumps(d, separators=(",", ":")).encode()).decode())
EOF
)"
if [ "$DRY" = 0 ]; then
  # Kept so `install.sh --check` can show it again. No secrets in it.
  printf '%s\n' "$PAIR" > "/Users/$VMHOST/.config/homestack/pairing.txt"
  chown "$VMHOST" "/Users/$VMHOST/.config/homestack/pairing.txt"
  chmod 600 "/Users/$VMHOST/.config/homestack/pairing.txt"
fi

cat <<EOF

Tip: to use the command line from your account, add this alias to ~/.zshrc:
  alias homestack='sudo -u $VMHOST -H $PREFIX/venv/bin/homestack'

Done! Copy this pairing code back into the Homestack guided tour on your client Mac:

  $PAIR

(It has no secrets in it, so copying it over AirDrop, Messages or Universal Clipboard is fine.)
EOF

if [ "$MODE" = wireguard ]; then
  LAN_IP="$(ipconfig getifaddr en0 2>/dev/null || ipconfig getifaddr en1 2>/dev/null || echo "<this Mac's IP>")"
  cat <<EOF

One more step for WireGuard, on your home router:
  - Forward UDP port $WG_PORT to $LAN_IP (this host Mac)
  - Give this host Mac a fixed IP (DHCP reservation) so the rule keeps working
  - Do NOT forward port 22. WireGuard is the only door.
EOF
fi
