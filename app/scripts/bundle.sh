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

# Sign with a local key that stays the same across builds. macOS ties Keychain access to the
# app's signature: with a throwaway (ad-hoc) signature every update looks like a new app and
# Keychain asks for your password again. The key is made once, lives only in this Mac's login
# keychain, and only codesign may use it. It can't sign anything for other Macs to trust.
# For public releases, sign with a Developer ID and notarize (see .github/workflows/release.yml).
SIGN_ID="Homestack Local Signing"
ensure_signing_key() {
  security find-certificate -c "$SIGN_ID" >/dev/null 2>&1 && return 0
  local tmp pass
  tmp="$(mktemp -d /tmp/homestack-sign.XXXXXX)"
  pass="$(/usr/bin/openssl rand -hex 16)"
  cat > "$tmp/req.cnf" <<CNF
[req]
distinguished_name = dn
x509_extensions = ext
prompt = no
[dn]
CN = $SIGN_ID
[ext]
basicConstraints = critical,CA:false
keyUsage = critical,digitalSignature
extendedKeyUsage = critical,codeSigning
CNF
  /usr/bin/openssl req -x509 -newkey rsa:2048 -nodes -days 3650 -config "$tmp/req.cnf" \
      -keyout "$tmp/key.pem" -out "$tmp/cert.pem" >/dev/null 2>&1 \
    && /usr/bin/openssl pkcs12 -export -inkey "$tmp/key.pem" -in "$tmp/cert.pem" -name "$SIGN_ID" \
      -out "$tmp/id.p12" -passout "pass:$pass" >/dev/null 2>&1 \
    && security import "$tmp/id.p12" -k "$HOME/Library/Keychains/login.keychain-db" -P "$pass" \
      -T /usr/bin/codesign >/dev/null 2>&1
  local rc=$?
  rm -rf "$tmp"
  [ $rc = 0 ] && echo "Made a local signing key ($SIGN_ID) in your login keychain"
  return $rc
}
if ensure_signing_key && codesign --force --deep --sign "$SIGN_ID" "$APP" 2>/dev/null; then
  echo "Signed with $SIGN_ID"
else
  echo "warning: local signing didn't work; using an ad-hoc signature (Keychain may ask again after updates)" >&2
  codesign --force --deep --sign - "$APP"
fi

echo "Built $APP"
if [ "${1:-}" = "--install" ]; then
  rm -rf /Applications/Homestack.app
  cp -R "$APP" /Applications/
  echo "Installed to /Applications/Homestack.app"
fi
