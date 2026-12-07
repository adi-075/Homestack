#!/bin/bash
# Build Homestack.app from the Swift package (no Xcode project needed).
# Usage: ./scripts/bundle.sh            -> build/Homestack.app
#        ./scripts/bundle.sh --install  -> also copy to /Applications
set -euo pipefail

cd "$(dirname "$0")/.."
case "$PWD" in
  "$HOME/Desktop"*|"$HOME/Documents"*) echo "warning: this folder may be synced by iCloud; build files will sync too. Consider ~/Developer." >&2 ;;
esac
swift build -c release

BIN="$(swift build -c release --show-bin-path)/Homestack"
APP="build/Homestack.app"

rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"
cp "$BIN" "$APP/Contents/MacOS/Homestack"
cp Support/Info.plist "$APP/Contents/Info.plist"
# Remember the commit and folder this build came from, so the app can tell when GitHub
# has newer changes and run this folder's update.sh (see UpdateChecker.swift).
if COMMIT="$(git rev-parse HEAD 2>/dev/null)" && [ -z "$(git status --porcelain --untracked-files=no 2>/dev/null)" ]; then
  /usr/libexec/PlistBuddy -c "Add :HomestackCommit string $COMMIT" "$APP/Contents/Info.plist"
fi
SRC="$(cd .. && pwd)"
/usr/libexec/PlistBuddy -c "Add :HomestackSource string \"$SRC\"" "$APP/Contents/Info.plist"
if [ -f Support/AppIcon.icns ]; then
  cp Support/AppIcon.icns "$APP/Contents/Resources/AppIcon.icns"
  /usr/libexec/PlistBuddy -c "Add :CFBundleIconFile string AppIcon" "$APP/Contents/Info.plist" || true
fi

# Ad-hoc signature: enough to run on your own Mac. For releases, sign with a
# Developer ID and notarize (see the release workflow in .github/workflows/release.yml).
codesign --force --deep --sign - "$APP"

echo "Built $APP"
if [ "${1:-}" = "--install" ]; then
  rm -rf /Applications/Homestack.app
  cp -R "$APP" /Applications/
  echo "Installed to /Applications/Homestack.app"
fi
