#!/bin/bash
# Build DanceApp (Release), sign it with the local Xcode-managed wildcard dev profile, and
# install it on a paired iPhone. No Xcode account session needed.
#   scripts/deploy-dance.sh [device-udid] [-- launch args...]
set -euo pipefail
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
DEVICE=""
if [ $# -gt 0 ] && [ "$1" != "--" ]; then DEVICE="$1"; shift; fi
if [ "${1:-}" = "--" ]; then shift; fi
[ -n "$DEVICE" ] || DEVICE="$(xcrun devicectl list devices 2>/dev/null | grep -i physical | grep -oE '[0-9A-F-]{25,40}' | head -1 || true)"
[ -n "$DEVICE" ] || { echo "No paired iPhone found: unlock it and plug it in."; exit 1; }
BUNDLE_ID="dev.poseml.dance"
TMP="$(mktemp -d)"; trap 'rm -rf "$TMP"' EXIT

PROFILE=""
for f in "$HOME/Library/Developer/Xcode/UserData/Provisioning Profiles"/*.mobileprovision; do
  security cms -D -i "$f" > "$TMP/p.plist" 2>/dev/null || continue
  name=$(plutil -extract Name raw -o - "$TMP/p.plist" 2>/dev/null || true)
  if [[ "$name" == "iOS Team Provisioning Profile: *" ]] && grep -q "$DEVICE" "$TMP/p.plist"; then PROFILE="$f"; break; fi
done
[ -n "$PROFILE" ] || { echo "No wildcard dev profile covers $DEVICE: run the DanceApp scheme once from Xcode instead."; exit 1; }

(cd "$ROOT/ios" && xcodegen generate -q)
DD="${DERIVED_DATA:-$ROOT/ios/build}"
xcodebuild -project "$ROOT/ios/PoseML.xcodeproj" -scheme DanceApp -configuration Release \
  -destination 'generic/platform=iOS' -derivedDataPath "$DD" CODE_SIGNING_ALLOWED=NO -quiet build
APP="$TMP/DanceApp.app"
cp -R "$DD/Build/Products/Release-iphoneos/DanceApp.app" "$APP"

plutil -extract Entitlements xml1 -o "$TMP/ents.plist" "$TMP/p.plist"
TEAM=$(plutil -extract TeamIdentifier.0 raw -o - "$TMP/p.plist")
plutil -replace application-identifier -string "$TEAM.$BUNDLE_ID" "$TMP/ents.plist"
cp "$PROFILE" "$APP/embedded.mobileprovision"
codesign --force --sign "Apple Development" --timestamp=none --entitlements "$TMP/ents.plist" "$APP"
xcrun devicectl device install app --device "$DEVICE" "$APP"
xcrun devicectl device process launch --terminate-existing --device "$DEVICE" "$BUNDLE_ID" -- "$@" \
  || echo "Installed. Unlock the phone and open Adjust Dance."
