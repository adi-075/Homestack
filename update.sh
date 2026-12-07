#!/bin/bash
# Update Homestack on THIS Mac to the latest release, keeping your VMs and settings.
#   ./update.sh
# On your client Mac it rebuilds and reinstalls the app.
# On the host Mac it updates the agent, Lima and QEMU (host/install.sh --update).
set -euo pipefail

REPO="adi-075/Homestack"
HERE="$(cd "$(dirname "$0")" && pwd)"

if [ -d "$HERE/.git" ]; then
  echo "==> Getting the latest version from GitHub"
  git -C "$HERE" fetch --quiet origin main
  BRANCH="$(git -C "$HERE" branch --show-current)"
  if [ "$BRANCH" != main ]; then
    if [ -n "$(git -C "$HERE" status --porcelain --untracked-files=no)" ]; then
      echo "You're on branch '$BRANCH' with unsaved changes. Commit or stash them, then run this again."
      exit 1
    fi
    echo "==> Switching from branch '$BRANCH' to main"
    git -C "$HERE" checkout --quiet main 2>/dev/null || git -C "$HERE" checkout --quiet -b main origin/main
  fi
  if ! git -C "$HERE" merge --ff-only --quiet origin/main 2>/dev/null; then
    echo "Your copy has changes that aren't on GitHub, or GitHub's history was rewritten."
    echo "To match GitHub exactly (this discards local changes):"
    echo "  git -C \"$HERE\" reset --hard origin/main"
    exit 1
  fi
  git -C "$HERE" branch --quiet --set-upstream-to=origin/main 2>/dev/null || true
else
  case "$REPO" in
    *)
      echo "==> Downloading the latest version from github.com/$REPO"
      echo "    Tip: install with 'git clone' next time; then updates are a simple 'git pull'."
      TMP="$(mktemp -d /tmp/homestack-update.XXXXXX)"
      curl -fsSL "https://github.com/$REPO/archive/refs/heads/main.tar.gz" | tar xz -C "$TMP"
      NEW="$(find "$TMP" -mindepth 1 -maxdepth 1 -type d | head -1)"
      rsync -a --delete --exclude .build --exclude build --exclude .git "$NEW/" "$HERE/"
      rm -rf "$TMP" ;;
  esac
fi

rebuild_app() {
  # Quit gracefully so the app closes its SSH tunnels; force only if it hangs.
  osascript -e 'quit app "Homestack"' 2>/dev/null || true
  sleep 1
  pkill -x Homestack 2>/dev/null || true
  pkill -u "$(id -u)" -f '127.0.0.1:17878:127.0.0.1:7878' 2>/dev/null || true
  "$HERE/app/scripts/bundle.sh" --install
  open /Applications/Homestack.app
}

if id vmhost >/dev/null 2>&1; then
  echo "==> This is the host Mac: updating the host side (and its menu bar app)"
  exec "$HERE/host/install.sh" --update
else
  echo "==> This is the client Mac: rebuilding the app"
  rebuild_app
  echo "Done. Homestack is updated and running."
fi
