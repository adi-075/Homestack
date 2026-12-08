#!/bin/bash
# Homestack all-in-one installer for the host Mac.
#
# Run it as your normal admin user (NOT with sudo). It asks for your password
# only when it needs it. The guided tour in the Homestack app gives you the
# exact command, with your keys filled in:
#
#   ./host/install.sh --local --key "ssh-ed25519 AAAA..."   # VMs on this Mac (no second Mac)
#   ./host/install.sh --mode wireguard --key "ssh-ed25519 AAAA..." \
#       --token-hash <64 hex> --wg-peer <client Mac WireGuard public key>
#
#   ./host/install.sh --check      # only check an existing install, change nothing
#   ./host/install.sh --repair     # check and fix everything it safely can
#   ./host/install.sh --update     # update Homestack + Lima/QEMU, keep all VMs and settings
#
# Steps:
#   1. Checks this Mac (macOS version, chip, memory, disk, sleep, Remote Login)
#   2. Installs what's missing: Homebrew, lima, python, qemu (+ wireguard-tools, bash)
#   3. Runs host/setup-host.sh (the only step that changes system files)
#   4. Verifies everything and prints a summary with fixes
#   5. Shows the pairing code for the app
#   (Also sets up the Homestack menu bar app on THIS Mac, if you install it here:
#    it gets its own token, kept in this Mac's Keychain.)
set -uo pipefail

HERE="$(cd "$(dirname "$0")" && pwd)"
VMHOST=vmhost
JUMP=hsjump
PREFIX=/Users/$VMHOST/homestack
BREW=/opt/homebrew/bin/brew

MODE=""
CHECK_ONLY=0
ACTION=install
SETUP_ARGS=()
while [ $# -gt 0 ]; do
  case "$1" in
    --check) CHECK_ONLY=1; ACTION=check; shift ;;
    --repair) ACTION=repair; shift ;;
    --update) ACTION=update; shift ;;
    --mode) MODE="$2"; SETUP_ARGS+=("$1" "$2"); shift 2 ;;
    --local) MODE=local; SETUP_ARGS+=(--mode local); shift ;;
    --key|--token-hash|--wg-peer|--wg-port) SETUP_ARGS+=("$1" "$2"); shift 2 ;;
    --dry-run) SETUP_ARGS+=("$1"); shift ;;
    -h|--help) sed -n '2,20p' "$0"; exit 0 ;;
    *) echo "Unknown option: $1 (see --help)" >&2; exit 1 ;;
  esac
done

# ---- output helpers ------------------------------------------------------------------
B=$'\033[1m'; G=$'\033[32m'; Y=$'\033[33m'; R=$'\033[31m'; D=$'\033[2m'; N=$'\033[0m'
PASS=0; WARN=0; FAIL=0
FIXES=()
step() { printf '\n%s==> %s%s\n' "$B" "$*" "$N"; }
ok()   { printf '  %s✓%s %s\n' "$G" "$N" "$*"; PASS=$((PASS + 1)); }
warn() { printf '  %s!%s %s\n' "$Y" "$N" "$1"; WARN=$((WARN + 1)); [ -n "${2:-}" ] && FIXES+=("$1 → $2"); }
bad()  { printf '  %s✗%s %s\n' "$R" "$N" "$1"; FAIL=$((FAIL + 1)); [ -n "${2:-}" ] && FIXES+=("$1 → $2"); }
info() { printf '  %s%s%s\n' "$D" "$*" "$N"; }
ask()  { local a; printf '  %s [y/N] ' "$1"; read -r a; [ "$a" = y ] || [ "$a" = Y ]; }

[ "$(uname -s)" = Darwin ] || { echo "Run this on the host Mac (macOS)."; exit 1; }
[ "$(id -u)" != 0 ] || { echo "Run as your normal user, without sudo. It asks for your password when needed."; exit 1; }

# Read the mode from an existing install when checking, repairing or updating.
if [ "$ACTION" != install ] && [ -z "$MODE" ]; then
  if sudo test -f /Library/LaunchDaemons/dev.homestack.wireguard.plist 2>/dev/null; then MODE=wireguard
  elif id "$VMHOST" >/dev/null 2>&1 && ! id "$JUMP" >/dev/null 2>&1; then MODE=local
  else MODE=home; fi
fi
MODE="${MODE:-home}"
# WireGuard is built but not released yet. (Tailscale needs nothing extra on the host side.)
if [ "$ACTION" = install ] && [ "$MODE" = wireguard ] && [ "${HOMESTACK_EXPERIMENTAL_REMOTE:-0}" != 1 ]; then
  echo "WireGuard is coming soon. To reach your VMs from anywhere today, use --mode tailscale."
  exit 1
fi

# ---- 1. preflight ----------------------------------------------------------------------
preflight() {
  step "Checking this Mac"
  local ver major
  ver="$(sw_vers -productVersion)"; major="${ver%%.*}"
  if [ "$major" -ge 13 ]; then ok "macOS $ver"; else bad "macOS $ver is too old" "Homestack needs macOS 13 (Ventura) or newer"; fi

  if [ "$(uname -m)" = arm64 ]; then ok "Apple Silicon"
  else warn "Intel Mac: only QEMU VMs, and slower" "Apple Silicon is recommended"; fi

  local mem_gb; mem_gb=$(( $(sysctl -n hw.memsize) / 1024 / 1024 / 1024 ))
  if [ "$mem_gb" -ge 16 ]; then ok "${mem_gb} GB memory"
  elif [ "$mem_gb" -ge 8 ]; then ok "${mem_gb} GB memory (room for about 2-3 small VMs)"
  else warn "${mem_gb} GB memory is tight" "Expect one small VM at a time"; fi

  local free_gb; free_gb=$(df -g / | awk 'NR==2 {print $4}')
  if [ "$free_gb" -ge 40 ]; then ok "${free_gb} GB free disk"
  elif [ "$free_gb" -ge 20 ]; then warn "Only ${free_gb} GB free disk" "Free up space; each VM needs 10-40 GB"
  else bad "Only ${free_gb} GB free disk" "Free up at least 20 GB first"; fi

  # A sleeping host Mac can't serve VMs.
  local sleep_min; sleep_min=$(pmset -g | awk '$1 == "sleep" {print $2; exit}')
  if [ "${sleep_min:-1}" = 0 ]; then ok "Never sleeps"
  elif [ "$MODE" = local ]; then info "VMs pause while this Mac sleeps and carry on when it wakes"
  else
    warn "Host Mac sleeps after ${sleep_min} min, so VMs go offline" "sudo pmset -a sleep 0 womp 1"
    if [ "$CHECK_ONLY" = 0 ] && ask "Set the host Mac to never sleep (the display can still turn off)?"; then
      sudo pmset -a sleep 0 && sudo pmset -a womp 1 && ok "Set to never sleep, wake for network on"
    fi
  fi

  # iCloud "Desktop & Documents" syncs these folders to your other Macs. Scripts that
  # run with sudo shouldn't live where another device can change them.
  case "$HERE" in
    "$HOME/Desktop"*|"$HOME/Documents"*|*"Mobile Documents"*)
      warn "Homestack is in a folder iCloud may sync ($HERE)" \
           "Move it: mkdir -p ~/Developer && mv \"$(dirname "$HERE")\" ~/Developer/" ;;
    *) ok "Homestack folder isn't synced by iCloud" ;;
  esac

  if [ "$MODE" = tailscale ]; then
    if [ -d /Applications/Tailscale.app ] || command -v tailscale >/dev/null 2>&1; then ok "Tailscale is installed"
    else warn "Tailscale isn't installed on this Mac" "Get it from tailscale.com/download or the App Store, sign in, then keep it running"; fi
  fi
  if [ "$MODE" = local ]; then info "VMs run on this Mac: Remote Login isn't needed"
  elif nc -z -G 2 127.0.0.1 22 >/dev/null 2>&1; then ok "Remote Login is on"
  else
    bad "Remote Login is off" "System Settings → General → Sharing → Remote Login"
    if [ "$CHECK_ONLY" = 0 ]; then
      info "Opening the Sharing settings for you. Turn on Remote Login, then press Return here."
      open "x-apple.systempreferences:com.apple.Sharing-Settings.extension" 2>/dev/null || true
      read -r _
      if nc -z -G 2 127.0.0.1 22 >/dev/null 2>&1; then ok "Remote Login is on now"; FAIL=$((FAIL - 1)); unset 'FIXES[${#FIXES[@]}-1]'; fi
    fi
  fi
}

# ---- 2. prerequisites ---------------------------------------------------------------------
install_prereqs() {
  step "Installing what's missing"
  if [ ! -x "$BREW" ]; then
    info "Homebrew isn't installed. It's the standard way to add tools on a Mac (https://brew.sh)."
    if ask "Install Homebrew now?"; then
      /bin/bash -c "$(curl -fsSL https://raw.githubusercontent.com/Homebrew/install/HEAD/install.sh)" || true
    fi
    [ -x "$BREW" ] || { bad "Homebrew is required" "Install it from https://brew.sh and run this again"; return 1; }
  fi
  ok "Homebrew"

  local pkgs=(lima python qemu)
  [ "$MODE" = wireguard ] && pkgs+=(wireguard-tools bash)
  local missing=()
  for p in "${pkgs[@]}"; do
    "$BREW" list --formula "$p" >/dev/null 2>&1 || missing+=("$p")
  done
  if [ ${#missing[@]} -gt 0 ]; then
    info "Installing: ${missing[*]}"
    "$BREW" install --quiet "${missing[@]}" || { bad "brew install failed" "Run: brew install ${missing[*]}"; return 1; }
  fi
  ok "Tools: ${pkgs[*]}"
}

# ---- host token: lets the Homestack menu bar app on THIS Mac manage the agent ----------------
new_host_token() {
  HOST_TOKEN="hs_$(openssl rand -base64 32 | tr '+/' '-_' | tr -d '=\n')"
  local trust=()
  [ -d /Applications/Homestack.app ] && trust=(-T /Applications/Homestack.app)
  security add-generic-password -U -s dev.homestack.host -a agent-token -l "Homestack (this Mac)" \
    ${trust[@]+"${trust[@]}"} -w "$HOST_TOKEN" >/dev/null
  HOST_HASH="$(printf '%s' "$HOST_TOKEN" | shasum -a 256 | cut -d' ' -f1)"
  unset HOST_TOKEN
  defaults write dev.homestack.app repoPath "$(dirname "$HERE")"
}

ensure_host_token() {
  local cfg="/Users/$VMHOST/.config/homestack/agent.toml"
  if security find-generic-password -s dev.homestack.host -a agent-token >/dev/null 2>&1 \
     && sudo grep -Eq '^host_token_sha256 = "[0-9a-f]{64}"' "$cfg" 2>/dev/null; then
    ok "Menu bar app on this Mac can manage Homestack"
    return
  fi
  new_host_token
  if sudo grep -q '^host_token_sha256' "$cfg"; then
    sudo sed -i '' "s/^host_token_sha256 = .*/host_token_sha256 = \"$HOST_HASH\"/" "$cfg"
  else
    sudo sed -i '' "s/^\(token_sha256 = .*\)$/\1\\
host_token_sha256 = \"$HOST_HASH\"/" "$cfg"
  fi
  sudo launchctl kickstart -k system/dev.homestack.agent 2>/dev/null || true
  ok "Set up the menu bar app on this Mac (token in your Keychain)"
}

# Older installs wrote fixed VM sizes (4 CPUs, 4 GB, 5 GB total). If they're still the old
# defaults, switch them to "auto" so Homestack sizes VMs from this Mac's real memory and cores.
# Numbers you changed yourself are kept. Run after the new agent is installed (old ones can't read "auto").
use_auto_limits() {
  local cfg="/Users/$VMHOST/.config/homestack/agent.toml" changed=0
  sudo test -f "$cfg" || return 0
  if sudo grep -Eq '^max_cpus = 4( |$)' "$cfg"; then
    sudo sed -i '' -E 's/^max_cpus = 4( .*)?$/max_cpus = "auto"           # all cores but one (or a number)/' "$cfg"; changed=1
  fi
  if sudo grep -Eq '^max_memory_gib = 4\.0( |$)' "$cfg"; then
    sudo sed -i '' -E 's/^max_memory_gib = 4\.0( .*)?$/max_memory_gib = "auto"     # the whole VM memory budget (or a number)/' "$cfg"; changed=1
  fi
  if sudo grep -Eq '^total_memory_gib = 5\.0( |$)' "$cfg"; then
    sudo sed -i '' -E 's/^total_memory_gib = 5\.0( .*)?$/total_memory_gib = "auto"   # leaves macOS a quarter (at least 3 GB)/' "$cfg"; changed=1
  fi
  if [ "$changed" = 1 ]; then
    sudo launchctl kickstart -k system/dev.homestack.agent 2>/dev/null || true
    ok "VM sizes now follow this Mac's memory and cores"
  fi
}

# Show in Finder: the admin who runs this gets read-only access to each VM's folder (only those;
# see agent/homestack_agent/sharing.py). Older installs don't have the setting yet.
ensure_owner_access() {
  local cfg="/Users/$VMHOST/.config/homestack/agent.toml" me
  me="$(id -un)"
  sudo test -f "$cfg" || return 0
  sudo grep -q '^owner_user' "$cfg" && return 0
  printf '%s' "$me" | grep -Eq '^[A-Za-z0-9_][A-Za-z0-9_.-]{0,31}$' || return 0
  sudo sed -i '' "s|^\(limactl = .*\)$|\1\\
owner_user = \"$me\"|" "$cfg"
  sudo launchctl kickstart -k system/dev.homestack.agent 2>/dev/null || true
  ok "Show in Finder: you can open VM folders (read-only)"
}

# ---- menu bar app on THIS Mac (the host menu) ---------------------------------------------------
# Builds the app from this folder and opens it. Set HOMESTACK_NO_MENU=1 to skip (headless Macs).
install_menu_app() {
  local rebuild="${1:-}"
  if [ "${HOMESTACK_NO_MENU:-}" = 1 ]; then info "Skipping the menu bar app (HOMESTACK_NO_MENU=1)"; return 0; fi
  if [ -d /Applications/Homestack.app ] && [ "$rebuild" != rebuild ]; then
    pgrep -x Homestack >/dev/null 2>&1 || open /Applications/Homestack.app 2>/dev/null || true
    ok "Menu bar app installed"
    return 0
  fi
  if ! xcrun --find swift >/dev/null 2>&1; then
    warn "Can't build the menu bar app: Apple Command Line Tools are missing" \
         "Run: xcode-select --install, then ./host/install.sh --repair"
    return 0
  fi
  info "Building the menu bar app (about a minute)"
  osascript -e 'quit app "Homestack"' >/dev/null 2>&1 || true
  sleep 1; pkill -x Homestack 2>/dev/null || true
  if (cd "$HERE/../app" && ./scripts/bundle.sh --install) >/tmp/homestack-build.log 2>&1; then
    trust_app_keychain
    open /Applications/Homestack.app 2>/dev/null || true
    ok "Menu bar app built and opened (look for the Homestack icon at the top right)"
  else
    warn "Menu bar app didn't build (log: /tmp/homestack-build.log)" "Run: cd app && ./scripts/bundle.sh --install"
  fi
}

# Each local build gets a new signature, so re-grant the app access to its Keychain item.
trust_app_keychain() {
  [ -d /Applications/Homestack.app ] || return 0
  local tok
  tok="$(security find-generic-password -s dev.homestack.host -a agent-token -w 2>/dev/null)" || return 0
  security add-generic-password -U -s dev.homestack.host -a agent-token -l "Homestack (this Mac)" \
    -T /Applications/Homestack.app -w "$tok" >/dev/null 2>&1 || true
  tok=""
}

# ---- 3. setup ---------------------------------------------------------------------------------
run_setup() {
  new_host_token
  SETUP_ARGS+=(--host-token-hash "$HOST_HASH")
  # Same-Mac setup: only the menu on this Mac talks to the agent, so the remote token is unusable.
  if [ "$MODE" = local ] && ! printf '%s ' "${SETUP_ARGS[@]}" | grep -q -- '--token-hash '; then
    SETUP_ARGS+=(--token-hash "$(openssl rand -hex 32)")
  fi
  step "Setting up Homestack (asks for your password)"
  sudo "$HERE/setup-host.sh" "${SETUP_ARGS[@]}" || { bad "Setup failed" "Read the error above, fix it, and run this again"; return 1; }
}

# ---- 4. verify -----------------------------------------------------------------------------------
verify() {
  step "Verifying the install"
  if ! id "$VMHOST" >/dev/null 2>&1; then
    info "Homestack isn't installed on this Mac yet."
    FIXES+=("Not installed yet → run the install command from the app's guided tour (./host/install.sh --mode ...)")
    return 0
  fi
  sudo -v || true

  # Users
  local users=("$VMHOST")
  [ "$MODE" = local ] || users+=("$JUMP")
  for u in "${users[@]}"; do
    if id "$u" >/dev/null 2>&1; then
      if dseditgroup -o checkmember -m "$u" admin >/dev/null 2>&1; then
        bad "User $u is an admin" "Remove admin rights: sudo dseditgroup -o edit -d $u -t user admin"
      else ok "User $u exists and is not an admin"; fi
    else bad "User $u is missing" "Run the install again"; fi
  done
  if [ "$MODE" != local ]; then
  # Remote Login may be limited to certain users; the jump user must be allowed in.
  if dscl . -read /Groups/com.apple.access_ssh >/dev/null 2>&1; then
    if dseditgroup -o checkmember -m "$JUMP" com.apple.access_ssh >/dev/null 2>&1; then
      ok "$JUMP is allowed to use Remote Login"
    else
      bad "$JUMP isn't allowed to use Remote Login" "sudo dseditgroup -o edit -a $JUMP -t user com.apple.access_ssh"
      if [ "$CHECK_ONLY" = 0 ] && sudo dseditgroup -o edit -a "$JUMP" -t user com.apple.access_ssh; then
        ok "Fixed: $JUMP can use Remote Login now"; FAIL=$((FAIL - 1)); unset 'FIXES[${#FIXES[@]}-1]'
      fi
    fi
  else
    ok "Remote Login is open to all users (hsjump can log in)"
  fi
  local jshell; jshell="$(dscl . -read "/Users/$JUMP" UserShell 2>/dev/null | awk '{print $2}')"
  if grep -qx "$jshell" /etc/shells 2>/dev/null; then ok "$JUMP has a shell macOS accepts for SSH ($jshell)"
  else
    bad "$JUMP has shell '$jshell', which macOS refuses for SSH" "sudo dscl . -create /Users/$JUMP UserShell /bin/sh"
    if [ "$CHECK_ONLY" = 0 ] && sudo dscl . -create "/Users/$JUMP" UserShell /bin/sh; then
      ok "Fixed: $JUMP shell set to /bin/sh"; FAIL=$((FAIL - 1)); unset 'FIXES[${#FIXES[@]}-1]'
    fi
  fi

  # Jump key: root-owned and locked down
  local ak="/Users/$JUMP/.ssh/authorized_keys"
  if sudo test -f "$ak"; then
    local owner; owner="$(sudo stat -f %Su "$ak")"
    if [ "$owner" = root ]; then ok "Jump key file is owned by root"
    else
      bad "Jump key file is owned by $owner" "sudo chown root:wheel $ak"
      if [ "$CHECK_ONLY" = 0 ] && sudo chown -R root:wheel "/Users/$JUMP/.ssh"; then
        ok "Fixed: jump key owned by root"; FAIL=$((FAIL - 1)); unset 'FIXES[${#FIXES[@]}-1]'
      fi
    fi
    if sudo grep -q '^restrict,port-forwarding,permitopen=.*command="/usr/bin/false"' "$ak"; then ok "Jump key is tunnels-only (can't run commands)"
    else bad "Jump key has no lockdown rules" "Run the install again"; fi
  else bad "Jump key file is missing" "Run the install again"; fi

  fi  # jump user checks

  # Agent
  if sudo test -x "$PREFIX/venv/bin/homestack-agent"; then ok "Agent installed in $PREFIX"
  else bad "Agent not installed" "Run the install again"; fi
  local cfg="/Users/$VMHOST/.config/homestack/agent.toml"
  if sudo test -f "$cfg"; then
    local mode; mode="$(sudo stat -f %Lp "$cfg")"
    if [ "$mode" = 600 ]; then ok "Agent config is private (600)"
    else
      bad "Agent config mode is $mode" "sudo chmod 600 $cfg"
      if [ "$CHECK_ONLY" = 0 ] && sudo chmod 600 "$cfg"; then
        ok "Fixed: config is private"; FAIL=$((FAIL - 1)); unset 'FIXES[${#FIXES[@]}-1]'
      fi
    fi
  else bad "Agent config missing" "Run the install again"; fi
  if sudo launchctl print system/dev.homestack.agent >/dev/null 2>&1; then ok "Agent starts at boot"
  else
    bad "Agent service isn't loaded" "sudo launchctl bootstrap system /Library/LaunchDaemons/dev.homestack.agent.plist"
    if [ "$CHECK_ONLY" = 0 ] && sudo launchctl bootstrap system /Library/LaunchDaemons/dev.homestack.agent.plist 2>/dev/null; then
      ok "Fixed: agent service loaded"; FAIL=$((FAIL - 1)); unset 'FIXES[${#FIXES[@]}-1]'; sleep 2
    fi
  fi

  local health=""
  for _ in 1 2 3 4 5; do
    health="$(curl -s --max-time 2 http://127.0.0.1:7878/v1/health || true)"
    [ -n "$health" ] && break
    sleep 1
  done
  if [ "$CHECK_ONLY" = 0 ] && ! printf '%s' "$health" | grep -q '"ok":true'; then
    info "Agent isn't answering; restarting it once..."
    sudo launchctl kickstart -k system/dev.homestack.agent 2>/dev/null || true
    for _ in 1 2 3 4 5 6 7 8; do
      health="$(curl -s --max-time 2 http://127.0.0.1:7878/v1/health || true)"
      printf '%s' "$health" | grep -q '"ok":true' && break
      sleep 1
    done
  fi
  if printf '%s' "$health" | grep -q '"ok":true'; then
    ok "Agent answers on 127.0.0.1:7878 ($(printf '%s' "$health" | sed -n 's/.*"version":"\([^"]*\)".*/v\1/p'))"
  else bad "Agent isn't answering" "Look at /Users/$VMHOST/.local/state/homestack/launchd.log"; fi
  if sudo lsof -nP -iTCP:7878 -sTCP:LISTEN 2>/dev/null | grep -v '^COMMAND' | grep -qv '127.0.0.1:7878'; then
    bad "Agent is listening beyond localhost" "Check listen_host in $cfg"
  else ok "Agent is not reachable from the network"; fi

  # The agent's own checks (engines, limactl, ...)
  info "Agent self-check:"
  sudo -u "$VMHOST" -H "$PREFIX/venv/bin/homestack-agent" doctor 2>&1 | sed 's/^/    /' || true
  if sudo -u "$VMHOST" -H /opt/homebrew/bin/limactl list >/dev/null 2>&1; then ok "Lima works as $VMHOST"
  else bad "Lima doesn't run as $VMHOST" "sudo -u $VMHOST -H limactl list   (to see the error)"; fi
  if [ -x /opt/homebrew/bin/qemu-system-aarch64 ]; then ok "QEMU engine available"
  else warn "QEMU not installed: only Apple Virtualization VMs" "brew install qemu"; fi

  # WireGuard
  if [ "$MODE" = wireguard ]; then
    if sudo /opt/homebrew/bin/wg show homestack >/dev/null 2>&1 || sudo /opt/homebrew/bin/wg show 2>/dev/null | grep -q 'listening port'; then
      ok "WireGuard is running"
    else bad "WireGuard isn't running" "sudo launchctl kickstart -k system/dev.homestack.wireguard"; fi
    if /usr/libexec/ApplicationFirewall/socketfilterfw --getglobalstate 2>/dev/null | grep -qi enabled; then
      warn "macOS firewall is on" "If you can't connect from outside: System Settings → Network → Firewall → allow wireguard-go"
    fi
    local lan_ip; lan_ip="$(ipconfig getifaddr en0 2>/dev/null || ipconfig getifaddr en1 2>/dev/null || echo '<this Mac>')"
    warn "Router port forward can't be checked from here" "Forward UDP 51820 → $lan_ip, then test from your phone's hotspot"
  fi

  # Host menu bar app
  if [ -d /Applications/Homestack.app ]; then
    if pgrep -x Homestack >/dev/null 2>&1; then ok "Menu bar app is running"
    else warn "Menu bar app is installed but not running" "Open /Applications/Homestack.app"; fi
  else
    warn "Menu bar app isn't installed on this Mac" "Run: ./host/install.sh --repair"
  fi

  # Footprint: nothing outside the documented places
  local stray=()
  for p in /opt/homestack /usr/local/bin/homestack /etc/ssh/sshd_config.d/100-homestack.conf /etc/wireguard/homestack.conf; do
    [ -e "$p" ] && stray+=("$p")
  done
  if [ ${#stray[@]} -eq 0 ]; then ok "No files outside the documented places"
  else warn "Old files from an earlier version: ${stray[*]}" "sudo ./host/uninstall-host.sh --keep-vms, then install again"; fi
}

# ---- update ------------------------------------------------------------------------------------
update_homestack() {
  step "Updating Homestack (your VMs and settings are kept)"
  id "$VMHOST" >/dev/null 2>&1 || { bad "Homestack isn't installed yet" "Run the install command from the app's guided tour"; return 1; }
  local old; old="$(curl -s --max-time 2 http://127.0.0.1:7878/v1/health | sed -n 's/.*"version":"\([^"]*\)".*/\1/p')"
  local pkgs=(lima qemu)
  [ "$MODE" = wireguard ] && pkgs+=(wireguard-tools)
  info "Updating tools: ${pkgs[*]}"
  "$BREW" upgrade --quiet "${pkgs[@]}" 2>/dev/null || "$BREW" install --quiet "${pkgs[@]}" || warn "brew upgrade had a problem" "Run: brew upgrade ${pkgs[*]}"
  ok "Tools up to date"

  info "Installing the new agent"
  local src; src="$(mktemp -d /tmp/homestack-src.XXXXXX)"
  cp -R "$HERE/../agent/." "$src/"
  sudo chown -R "$VMHOST" "$src"
  if sudo -u "$VMHOST" -H "$PREFIX/venv/bin/pip" install --quiet --upgrade "$src"; then ok "Agent updated"
  else bad "Agent update failed" "Run ./host/install.sh --update again and read the error"; fi
  sudo rm -rf "$src"

  # Refresh the jump key line (keeps the same key; picks up any new port rules).
  # shellcheck disable=SC2024
  if [ "$MODE" != local ]; then
    sudo -u "$VMHOST" -H "$PREFIX/venv/bin/homestack-agent" jump-keys | sudo tee "/Users/$JUMP/.ssh/authorized_keys" >/dev/null \
      && ok "Jump key rules refreshed"
  fi
  sudo launchctl kickstart -k system/dev.homestack.agent 2>/dev/null || true
  sleep 2
  local new; new="$(curl -s --max-time 3 http://127.0.0.1:7878/v1/health | sed -n 's/.*"version":"\([^"]*\)".*/\1/p')"
  ok "Homestack ${old:-?} → ${new:-?}"
}

summary() {
  step "Summary"
  printf '  %s%d passed%s, %s%d warnings%s, %s%d problems%s\n' "$G" "$PASS" "$N" "$Y" "$WARN" "$N" "$R" "$FAIL" "$N"
  if [ ${#FIXES[@]} -gt 0 ]; then
    printf '\n  %sTo fix:%s\n' "$B" "$N"
    for f in "${FIXES[@]}"; do printf '   • %s\n' "$f"; done
  fi
  local pairing="/Users/$VMHOST/.config/homestack/pairing.txt"
  if sudo test -f "$pairing"; then
    printf '\n  %sPairing code%s (paste into the Homestack app; no secrets in it):\n\n    %s\n' "$B" "$N" "$(sudo cat "$pairing")"
  fi
  printf '\n'
  [ "$FAIL" -eq 0 ]
}

# ---- run ---------------------------------------------------------------------------------------
case "$ACTION" in
  check)
    preflight; verify; summary; exit $? ;;
  repair)
    preflight; verify
    if id "$VMHOST" >/dev/null 2>&1; then
      ensure_owner_access
      ensure_host_token
      step "Menu bar app"; install_menu_app
    fi
    summary; exit $? ;;
  update)
    preflight
    update_homestack || { summary; exit 1; }
    use_auto_limits
    ensure_owner_access
    ensure_host_token
    step "Menu bar app"; install_menu_app rebuild
    verify; summary; exit $? ;;
esac

[ ${#SETUP_ARGS[@]} -gt 0 ] || { echo "Missing setup options. Get the full command from the app's guided tour, or see --help."; exit 1; }
preflight
if [ "$FAIL" -gt 0 ]; then
  summary
  echo "Fix the problems above, then run this again."
  exit 1
fi
install_prereqs || { summary; exit 1; }
run_setup || { summary; exit 1; }
step "Menu bar app"; install_menu_app
verify
summary
