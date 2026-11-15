#!/usr/bin/env bash
# Builds Halo into build/Halo.app, signed with the Apple Development identity (a stable signature
# keeps the Location and Full Disk Access grants across rebuilds). --install puts it in
# /Applications and relaunches it.
set -euo pipefail
cd "$(dirname "$0")"

echo "==> Building (release)…"
swift build -c release

APP="build/Halo.app"
rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"
cp .build/release/Halo "$APP/Contents/MacOS/Halo"
cp Info.plist "$APP/Contents/Info.plist"
# 8a9199 is the family's muted ink: Halo has no accent of its own.
[ -f build/AppIcon.icns ] || swift ../../Kit/tools/icon-tile.swift 8a9199 circle.dashed build/AppIcon.icns   # the Dispatch-style tile
cp build/AppIcon.icns "$APP/Contents/Resources/AppIcon.icns"
echo -n "APPL????" > "$APP/Contents/PkgInfo"

IDENTITY=$(security find-identity -v -p codesigning 2>/dev/null | grep "Apple Development" | head -1 | sed -E 's/.*"(.*)"/\1/')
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
  codesign --force --sign "$IDENTITY" "$APP/Contents/Frameworks/MediaRemoteAdapter.framework"   # inside-out: framework first
else
  echo "==> WARNING: mediaremote-adapter was not built (cmake missing or the build failed); Now Playing will be unavailable"
fi

echo "==> Signing with $IDENTITY"
# The hardened runtime silently refuses Location without this entitlement: no prompt, no fix.
codesign --force --options runtime --entitlements Halo.entitlements --sign "$IDENTITY" "$APP"

if [[ "${1:-}" == "--install" ]]; then
  pkill -x Halo 2>/dev/null || true
  while pgrep -x Halo >/dev/null; do sleep 0.2; done
  rm -rf /Applications/Halo.app
  cp -R "$APP" /Applications/Halo.app
  open /Applications/Halo.app
  echo "Installed and launched /Applications/Halo.app"
else
  echo "Built $APP"
fi
