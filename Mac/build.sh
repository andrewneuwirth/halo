#!/usr/bin/env bash
# Builds Halo into build/Halo.app, signed with the Apple Development identity (a stable signature
# keeps the Location and Full Disk Access grants across rebuilds). --install puts it in
# /Applications and relaunches it. --release ignores config.local.env and signs with Developer ID (hardened
# runtime + secure timestamp) for notarization: see ../../Kit/tools/release-app.sh.
set -euo pipefail
cd "$(dirname "$0")"

# Optional, gitignored: BUNDLE_ID, SIGN_IDENTITY and PREVIOUS_BUNDLE_ID (settings are copied once from it), see config.example.env.
BUNDLE_ID=app.newitools.Halo
SIGN_IDENTITY=""
PREVIOUS_BUNDLE_ID=""
RELEASE=0; [[ "${1:-}" == "--release" ]] && RELEASE=1
# A public release never reads the local file: no previous id or personal settings in the shipped app.
[[ "$RELEASE" == 0 && -f config.local.env ]] && source ./config.local.env

echo "==> Building (release)…"
swift build -c release

APP="build/Halo.app"
rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"
cp .build/release/Halo "$APP/Contents/MacOS/Halo"
cp Info.plist "$APP/Contents/Info.plist"
/usr/libexec/PlistBuddy -c "Set :CFBundleIdentifier $BUNDLE_ID" "$APP/Contents/Info.plist"
[ -z "$PREVIOUS_BUNDLE_ID" ] || /usr/libexec/PlistBuddy -c "Add :HaloPreviousBundleID string $PREVIOUS_BUNDLE_ID" "$APP/Contents/Info.plist"
# 8a9199 is the family's muted ink: Halo has no accent of its own.
[ -f build/AppIcon.icns ] || swift ../../Kit/tools/icon-tile.swift 8a9199 circle.dashed build/AppIcon.icns   # the Dispatch-style tile
cp build/AppIcon.icns "$APP/Contents/Resources/AppIcon.icns"
echo -n "APPL????" > "$APP/Contents/PkgInfo"

# The optional private folder (see Package.swift) may add usage strings and entitlements for its own modules.
ENTITLEMENTS=Halo.entitlements
[ -f Sources/Halo/Private/bundle.sh ] && source Sources/Halo/Private/bundle.sh

IDENTITY=${SIGN_IDENTITY:-}
SIGN_FLAGS=()
if [[ "$RELEASE" == 1 ]]; then
  [[ -n "$IDENTITY" ]] || IDENTITY=$(security find-identity -v -p codesigning 2>/dev/null | awk -F'"' '/Developer ID Application/ {print $2; exit}')
  [[ -n "$IDENTITY" ]] || { echo "No Developer ID Application identity in the keychain" >&2; exit 1; }
  SIGN_FLAGS=(--options runtime --timestamp)
fi
[ -n "$IDENTITY" ] || IDENTITY=$(security find-identity -v -p codesigning 2>/dev/null | grep "Apple Development" | head -1 | sed -E 's/.*"(.*)"/\1/')
if [ -z "$IDENTITY" ]; then
  echo "==> No Apple Development identity; ad-hoc signing (permissions must be re-granted after each build)"
  IDENTITY=-
fi

# Now Playing reads MediaRemote through the open-source mediaremote-adapter (perl loads the
# framework). Without it Halo still runs and shows Now Playing Unavailable.
ADAPTER=build/adapter
if [ ! -d "$ADAPTER/MediaRemoteAdapter.framework" ] && command -v cmake >/dev/null; then
  cmake -S Vendor/mediaremote-adapter -B "$ADAPTER" -DCMAKE_BUILD_TYPE=Release \
    && cmake --build "$ADAPTER" --target MediaRemoteAdapter || true
fi
if [ -d "$ADAPTER/MediaRemoteAdapter.framework" ]; then
  mkdir -p "$APP/Contents/Frameworks"
  cp -R "$ADAPTER/MediaRemoteAdapter.framework" "$APP/Contents/Frameworks/"
  cp Vendor/mediaremote-adapter/bin/mediaremote-adapter.pl "$APP/Contents/Resources/"
  cp Vendor/mediaremote-adapter/LICENSE "$APP/Contents/Resources/mediaremote-adapter-LICENSE.txt"
  codesign --force ${SIGN_FLAGS[@]+"${SIGN_FLAGS[@]}"} --sign "$IDENTITY" "$APP/Contents/Frameworks/MediaRemoteAdapter.framework"   # inside-out: framework first
else
  echo "==> WARNING: mediaremote-adapter was not built (cmake missing or the build failed); Now Playing will be unavailable"
fi

# Sparkle (updates): embedded and its helpers signed inside-out before the app, see Kit's docs/updates.md.
KIT=../../Kit; [ -d "$KIT" ] || KIT=.build/checkouts/mac-tools-kit
if [[ "$RELEASE" == 1 ]]; then "$KIT/tools/embed-sparkle.sh" "$APP" "$IDENTITY" --release; else "$KIT/tools/embed-sparkle.sh" "$APP" "$IDENTITY"; fi

echo "==> Signing with $IDENTITY"
# The hardened runtime silently refuses Location without this entitlement: no prompt, no fix.
codesign --force --options runtime ${SIGN_FLAGS[@]+"${SIGN_FLAGS[@]}"} --entitlements "$ENTITLEMENTS" --sign "$IDENTITY" "$APP"
[[ "$RELEASE" == 1 ]] && { codesign --verify --deep --strict --verbose=2 "$APP"; echo "Built $APP (release)"; exit 0; }

if [[ "${1:-}" == "--install" ]]; then
  # A running timer dies with the app.
  if defaults read "$BUNDLE_ID" timerEnd >/dev/null 2>&1 && [ "$(defaults read "$BUNDLE_ID" timerEnd | cut -d. -f1)" -gt "$(date +%s)" ]; then
    echo "A Halo timer is running; install after it ends." >&2; exit 1
  fi
  pkill -x Halo 2>/dev/null || true
  while pgrep -x Halo >/dev/null; do sleep 0.2; done
  rm -rf /Applications/Halo.app
  cp -R "$APP" /Applications/Halo.app
  open /Applications/Halo.app
  echo "Installed and launched /Applications/Halo.app"
else
  echo "Built $APP"
fi
