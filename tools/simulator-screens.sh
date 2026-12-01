#!/usr/bin/env bash
# Screenshots of the app in the iOS simulator (demo data: the simulator can't run VPNs). Output: $OUT/*.png
set -euo pipefail
OUT=${OUT:-ci-output}
APP=${APP:?path to "CFBTEL VPN Preview.app"}
mkdir -p "$OUT"
shoot() { # device-kind prefix
  local udid; udid=$(bash tools/pick-simulator.sh "$1")
  [ -n "$udid" ] || { echo "no $1 simulator"; return 1; }
  xcrun simctl boot "$udid" 2>/dev/null || true
  xcrun simctl bootstatus "$udid" -b
  xcrun simctl status_bar "$udid" override --time 9:41 --batteryState charged --batteryLevel 100 --cellularBars 4 --wifiBars 3 || true
  xcrun simctl install "$udid" "$APP"
  local id=com.cfbtel.vpn.preview
  for spec in "home-empty:-tab home" "home-connected:-demo -connected -tab home" "home-offices:-demo -tab home" "speed:-demo -tab speed" "diagnostics:-demo -tab diag"; do
    name=${spec%%:*}; args=${spec#*:}
    xcrun simctl terminate "$udid" "$id" 2>/dev/null || true
    # shellcheck disable=SC2086
    xcrun simctl launch "$udid" "$id" $args
    sleep 4
    xcrun simctl io "$udid" screenshot "$OUT/$2-$name.png"
    echo "screenshot $2-$name"
  done
  xcrun simctl shutdown "$udid" || true
}
shoot iphone iphone
shoot ipad ipad
