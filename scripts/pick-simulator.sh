#!/usr/bin/env bash
# Prints the UDID of an available simulator on the newest installed iOS runtime.
#   scripts/pick-simulator.sh [iphone|ipad-11|ipad-13]
#     iphone    an iPhone (the default)
#     ipad-11   an 11-inch iPad Air: the narrowest iPad that shows the list beside the chat in portrait
#     ipad-13   a 13-inch iPad Pro, whose screenshots are the iPad set App Store Connect asks for
set -euo pipefail
case "${1:-iphone}" in
    iphone) prefix="iPhone" ;;
    ipad-11) prefix="iPad Air 11-inch" ;;
    ipad-13) prefix="iPad Pro 13-inch" ;;
    *) echo "usage: $0 [iphone|ipad-11|ipad-13]" >&2; exit 2 ;;
esac
xcrun simctl list devices available --json | python3 -c '
import json, sys
prefix = sys.argv[1]
devices = json.load(sys.stdin)["devices"]
def version(runtime):
    return [int(p) for p in runtime.split("iOS-")[1].split("-")]
for runtime in sorted((r for r in devices if ".iOS-" in r), key=version, reverse=True):
    found = [d for d in devices[runtime] if d["name"].startswith(prefix)]
    # Any iPhone will do, as before; of several iPads of one size, the newest chip.
    if prefix != "iPhone":
        found.sort(key=lambda d: d["name"], reverse=True)
    if found:
        print(found[0]["udid"])
        sys.exit(0)
sys.exit(f"no {prefix} simulator available")
' "$prefix"
