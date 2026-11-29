#!/usr/bin/env bash
# Check the 13-inch iPad screenshot test result and the files it wrote.
set -euo pipefail

result=${1:?pass the xcresult bundle}
directory=${2:?pass the screenshot directory}
floor=${3:-1}

xcrun xcresulttool get test-results summary --path "$result" --compact | python3 -c '
import json, sys

summary = json.load(sys.stdin)
passed = summary.get("passedTests", 0)
failed = summary.get("failedTests", 0)
skipped = summary.get("skippedTests", 0)
floor = max(1, int(sys.argv[1]))
print(f"passedTests={passed} failedTests={failed} skippedTests={skipped} (floor {floor})")
sys.exit(0 if passed >= floor and failed == skipped == 0 else 1)
' "$floor"

shopt -s nullglob
shots=("$directory"/*.png)
echo "${#shots[@]} iPad store screenshots in $directory"
[[ ${#shots[@]} -eq 5 ]] || { echo "expected 5 iPad store screenshots" >&2; exit 1; }
for shot in "${shots[@]}"; do
    properties=$(sips -g format -g pixelWidth -g pixelHeight "$shot" | awk '
        $1 == "format:" { format = $2 }
        $1 == "pixelWidth:" { width = $2 }
        $1 == "pixelHeight:" { height = $2 }
        END { print format, width, height }
    ')
    echo "$shot: $properties"
    [[ "$properties" == "png 2064 2752" ]] || { echo "$shot must be a 2064 x 2752 PNG" >&2; exit 1; }
done
