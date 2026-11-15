#!/bin/zsh
# Builds, installs on the "Halo Phone" simulator and captures every screen into docs/screens.
# Uses only that simulator; never touches another project's.  Usage: scripts/screens.sh [--no-build]
set -euo pipefail
cd "$(dirname "$0")/.."
BUNDLE=app.newitools.halo.phone   # HALO_ID_PREFIX.phone from Config/Halo.xcconfig
UDID=$(xcrun simctl list devices | awk -F '[()]' '/Halo Phone \(/ {print $2; exit}')
[[ -n "$UDID" ]] || UDID=$(xcrun simctl create "Halo Phone" com.apple.CoreSimulator.SimDeviceType.iPhone-17 com.apple.CoreSimulator.SimRuntime.iOS-26-5)
if [[ "${1:-}" != "--no-build" ]]; then
  xcodebuild -project HaloPhone.xcodeproj -scheme HaloPhone -configuration Debug -destination "id=$UDID" \
    -derivedDataPath build/DerivedData build > build/screens-build.log 2>&1 || { echo "build failed: build/screens-build.log"; exit 1; }
fi
xcrun simctl bootstatus "$UDID" -b > /dev/null
xcrun simctl install "$UDID" build/DerivedData/Build/Products/Debug-iphonesimulator/HaloPhone.app
xcrun simctl status_bar "$UDID" override --time "9:41" --batteryState charged --batteryLevel 100 --cellularBars 4 --wifiBars 3
mkdir -p docs/screens

shot() {  # name, appearance, text size, wait seconds, launch args...
  local name=$1 look=$2 size=$3 wait=$4; shift 4
  xcrun simctl terminate "$UDID" $BUNDLE 2>/dev/null || true
  xcrun simctl ui "$UDID" appearance "$look"
  xcrun simctl ui "$UDID" content_size "$size"
  xcrun simctl launch "$UDID" $BUNDLE "$@" > /dev/null
  sleep "$wait"
  xcrun simctl io "$UDID" screenshot "docs/screens/$name.png" 2>/dev/null
  echo "docs/screens/$name.png"
}

for look in dark light; do
  shot home-searching-$look     $look large 3 -mock searching
  shot pairing-$look            $look large 3 -mock pairing
  shot home-connected-$look     $look large 3 -mock connected
  shot home-lower-$look         $look large 3 -mock connected -scrollBottom YES
  shot transfer-in-progress-$look $look large 3 -mock transferring
  shot incoming-$look           $look large 6 -mock incoming
  shot settings-$look           $look large 3 -mock connected -screen settings
done
shot pairing-wrong-code-dark    dark large 4 -mock pairing -pairingCode 000000
shot home-not-found-dark        dark large 4 -mock notFound
shot home-network-denied-light  light large 4 -mock localNetworkDenied
shot incoming-receiving-dark    dark large 2.2 -mock incoming
shot home-connected-ax-xl-dark  dark accessibility-extra-large 3 -mock connected
shot home-lower-ax-xl-dark      dark accessibility-extra-large 3 -mock connected -scrollBottom YES
shot pairing-ax-xl-light        light accessibility-extra-large 3 -mock pairing
shot incoming-ax-xl-dark        dark accessibility-extra-large 6 -mock incoming
shot home-connected-xxl-dark    dark extra-extra-large 3 -mock connected

xcrun simctl ui "$UDID" content_size large
xcrun simctl ui "$UDID" appearance dark
xcrun simctl terminate "$UDID" $BUNDLE 2>/dev/null || true
xcrun simctl shutdown "$UDID"
