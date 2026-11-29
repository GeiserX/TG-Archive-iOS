#!/usr/bin/env bash
# Tests the picker with recorded simctl runtime identifier shapes, without booting simulators.
set -euo pipefail
picker=${1:-$(dirname "$0")/pick-simulator.sh}
scratch=$(mktemp -d)
trap 'rm -rf "$scratch"' EXIT
cat >"$scratch/xcrun" <<'SH'
#!/usr/bin/env bash
[[ "$*" == "simctl list devices available --json" ]] || exit 2
cat <<'JSON'
{"devices": {
  "com.apple.CoreSimulator.SimRuntime.iOS-27-2-iPhone19-4": [
    {"name": "iPhone Duo", "udid": "duo"}
  ],
  "com.apple.CoreSimulator.SimRuntime.iOS-27-2": [
    {"name": "iPhone 17 Pro Max", "udid": "pro-max-17"},
    {"name": "iPhone 18 Pro Max", "udid": "pro-max-18"},
    {"name": "iPad Air 11-inch (M4)", "udid": "air-11"}
  ],
  "com.apple.CoreSimulator.SimRuntime.iOS-27-1-9": [
    {"name": "iPad Air 11-inch (M5)", "udid": "old-runtime"}
  ],
  "com.apple.CoreSimulator.SimRuntime.iOS-26-10": [
    {"name": "iPhone 16 Pro Max", "udid": "old-phone"}
  ],
  "com.apple.CoreSimulator.SimRuntime.watchOS-27-2": [
    {"name": "Apple Watch", "udid": "watch"}
  ]
}}
JSON
SH
chmod +x "$scratch/xcrun"
export PATH="$scratch:$PATH"

expect_device() {
    local actual
    actual=$(bash "$picker" "$1")
    [[ "$actual" == "$2" ]] || { echo "$1: expected $2, got $actual" >&2; exit 1; }
}

expect_device iphone duo
expect_device iphone-pro-max pro-max-18
expect_device ipad-11 air-11
if bash "$picker" ipad-13 >"$scratch/missing" 2>&1; then
    echo "picked an iPad Pro 13-inch without one in the fixture" >&2
    exit 1
fi
grep -Fxq 'no iPad Pro 13-inch simulator available' "$scratch/missing"
