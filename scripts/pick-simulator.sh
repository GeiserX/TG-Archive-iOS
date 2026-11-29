#!/usr/bin/env bash
# Prints the UDID of an available simulator on the newest installed iOS runtime.
#   scripts/pick-simulator.sh [iphone|iphone-pro-max|ipad-11|ipad-13]
#     iphone    an iPhone (the default)
#     iphone-pro-max  the newest iPhone Pro Max for the 6.9-inch store screenshots
#     ipad-11   an 11-inch iPad Air: the narrowest iPad that shows the list beside the chat in portrait
#     ipad-13   a 13-inch iPad Pro, whose screenshots are the iPad set App Store Connect asks for
set -euo pipefail
suffix=""
case "${1:-iphone}" in
    iphone) prefix="iPhone" ;;
    iphone-pro-max) prefix="iPhone"; suffix="Pro Max" ;;
    ipad-11) prefix="iPad Air 11-inch" ;;
    ipad-13) prefix="iPad Pro 13-inch" ;;
    *) echo "usage: $0 [iphone|iphone-pro-max|ipad-11|ipad-13]" >&2; exit 2 ;;
esac
xcrun simctl list devices available --json | python3 -c '
import itertools, json, sys
prefix, suffix = sys.argv[1:]
devices = json.load(sys.stdin)["devices"]
def version(runtime):
    parts = runtime.partition(".iOS-")[2].split("-")
    return tuple(map(int, itertools.takewhile(str.isdecimal, parts)))
for runtime in sorted((r for r in devices if ".iOS-" in r), key=version, reverse=True):
    found = [d for d in devices[runtime] if d["name"].startswith(prefix) and d["name"].endswith(suffix)]
    # The default accepts any iPhone. For a specific size, prefer the newest model.
    if prefix != "iPhone" or suffix:
        found.sort(key=lambda d: d["name"], reverse=True)
    if found:
        print(found[0]["udid"])
        sys.exit(0)
kind = " ".join(filter(None, (prefix, suffix)))
sys.exit(f"no {kind} simulator available")
' "$prefix" "$suffix"
