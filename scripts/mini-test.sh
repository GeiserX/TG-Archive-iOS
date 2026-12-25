#!/usr/bin/env bash
# Builds and tests this checkout on a Mac with Xcode over ssh, so the editing machine never runs xcodebuild.
# It copies the checkout to the build Mac, generates the project, runs the tests on a simulator, and fails
# unless the result bundle counts at least MIN_TESTS tests and none failed, the same gates as CI.
#   scripts/mini-test.sh
# Env:
#   MINI_DEVICE         iphone (default): the unit and UI tests on an iPhone, as CI's first pass;
#                       ipad-11: the UI tests on an 11-inch iPad, as CI's iPad pass;
#                       ipad-13: the store screenshots on a 13-inch iPad, in .../build/screenshots-ipad
#   MINI_HOST           ssh destination of the build Mac (required, for example a host alias from ~/.ssh/config)
#   MINI_ROOT           scratch folder on it (default tg-archive-ios-build, relative to the remote home)
#   MINI_LANE           subfolder for this checkout (default: the checkout's folder name); the sources go to
#                       $MINI_ROOT/$MINI_LANE/src, the results to .../build and the full log to .../test.log
#   MIN_TESTS           lowest acceptable totalTestCount (default: the device's floor in .github/workflows/ci.yml,
#                       MIN_TESTS_IPHONE or MIN_TESTS_IPAD; 1 for ipad-13)
#   TGARCHIVE_DEMO_URL  demo server address handed to the test run (the UI tests read it)
set -euo pipefail

cd "$(dirname "$0")/.."
MINI_HOST=${MINI_HOST:?set MINI_HOST to the ssh destination of the build Mac}
MINI_ROOT=${MINI_ROOT:-tg-archive-ios-build}
MINI_LANE=${MINI_LANE:-$(basename "$PWD")}
MINI_DEVICE=${MINI_DEVICE:-iphone}
# The same tests as each CI pass: the iPad layout tests only on an iPad, the iPhone sign-in rotation tests only on
# an iPhone, the store screenshots apart.
case "$MINI_DEVICE" in
    iphone) floor_name=MIN_TESTS_IPHONE; selection="-skip-testing:TGArchiveUITests/SplitLayoutTests" ;;
    ipad-11) floor_name=MIN_TESTS_IPAD
             selection="-only-testing:TGArchiveUITests -skip-testing:TGArchiveUITests/StoreScreenshotTests"
             selection+=" -skip-testing:TGArchiveUITests/SignInRotationTests" ;;
    ipad-13) floor_name=""; selection="-only-testing:TGArchiveUITests/StoreScreenshotTests" ;;
    *) echo "MINI_DEVICE must be iphone, ipad-11 or ipad-13" >&2; exit 2 ;;
esac
if [[ -z "${MIN_TESTS:-}" ]]; then
    if [[ -z "$floor_name" ]]; then
        MIN_TESTS=1
    else
        MIN_TESTS=$(sed -n "s/^ *$floor_name: *\([0-9][0-9]*\).*/\1/p" .github/workflows/ci.yml)
        [[ -n "$MIN_TESTS" ]] || { echo "could not read $floor_name from ci.yml; set MIN_TESTS" >&2; exit 2; }
    fi
fi
LANE_DIR="$MINI_ROOT/$MINI_LANE"

ssh "$MINI_HOST" "mkdir -p $(printf '%q' "$LANE_DIR/src")"
rsync -a --delete --exclude .git --exclude build --exclude '*.xcodeproj' --exclude demo-data --exclude demo-src ./ "$MINI_HOST:$LANE_DIR/src/"

# shellcheck disable=SC2029 # the arguments are quoted here on purpose and expanded by the remote shell
ssh "$MINI_HOST" "bash -s -- $(printf '%q ' "$LANE_DIR" "$MIN_TESTS" "${TGARCHIVE_DEMO_URL:-}" "$MINI_DEVICE" "$selection")" <<'REMOTE'
# Wrapped in a function so bash reads the whole script before running it: a command that reads stdin
# would otherwise swallow the rest of the script.
main() {
set -euo pipefail
lane_dir=$(cd "$1" && pwd)
min_tests=$2 demo_url=$3 device=$4
read -r -a selection <<<"$5"
cd "$lane_dir/src"
xcodegen generate --quiet
udid=$(scripts/pick-simulator.sh "$device")
rm -rf "$lane_dir/build/results.xcresult" "$lane_dir/build/results-live.xcresult"
mkdir -p "$lane_dir/build"
shot_dir=""
if [[ "$device" == ipad-13 ]]; then
    shot_dir="$lane_dir/build/screenshots-ipad"
    rm -rf "$shot_dir"
    mkdir -p "$shot_dir"
fi
echo "testing on $device simulator $udid, at least $min_tests tests"

# xcodebuild hands TEST_RUNNER_<NAME> to the test process as <NAME>.
run_tests() {
    local bundle=$1
    shift
    TEST_RUNNER_TGARCHIVE_DEMO_URL="$demo_url" TEST_RUNNER_TGARCHIVE_SCREENSHOT_DIR="$shot_dir" xcodebuild test \
        -project TGArchive.xcodeproj -scheme TGArchive \
        -destination "platform=iOS Simulator,id=$udid" "$@" \
        -derivedDataPath "$lane_dir/build/dd" -resultBundlePath "$bundle" \
        -parallel-testing-enabled NO >>"$lane_dir/test.log" 2>&1
}
: >"$lane_dir/test.log"
bundles=("$lane_dir/build/results.xcresult")
live_status=0
set +e
# The unit tests that talk to the demo go first and alone, as in CI.
if [[ "$device" == iphone ]]; then
    bundles+=("$lane_dir/build/results-live.xcresult")
    only=() skip=()
    for suite in LiveServerTests LiveMediaTests LivePlaybackTests; do
        only+=("-only-testing:TGArchiveTests/$suite")
        skip+=("-skip-testing:TGArchiveTests/$suite")
    done
    run_tests "$lane_dir/build/results-live.xcresult" "${only[@]}"
    live_status=$?
    selection+=("${skip[@]}")
fi
run_tests "$lane_dir/build/results.xcresult" "${selection[@]}"
build_status=$?
set -e
[[ $build_status -ne 0 ]] || build_status=$live_status

grep -a -E "error:|Test Case .* failed|✘" "$lane_dir/test.log" | head -n 40 || true
# The XCTest summary lines are indented with a tab, so match leading whitespace.
grep -a -E "^[[:space:]]*Executed [0-9]+ tests?|Test run with [0-9]+ tests?|\*\* TEST (SUCCEEDED|FAILED)" "$lane_dir/test.log" || true

for bundle in "${bundles[@]}"; do
    if [[ ! -d "$bundle" ]]; then
        echo "no result bundle at $bundle: the build failed before any test ran (full log: $lane_dir/test.log)" >&2
        exit 1
    fi
done
if [[ "$device" == ipad-13 ]]; then
    scripts/check-ipad-store-screenshots.sh "$lane_dir/build/results.xcresult" "$shot_dir" "$min_tests"
    exit "$build_status"
fi
for bundle in "${bundles[@]}"; do
    xcrun xcresulttool get test-results summary --path "$bundle" --compact
    echo
done | python3 -c '
import json, sys
text, total, failed, floor = sys.stdin.read().strip(), 0, 0, int(sys.argv[1])
while text:
    s, end = json.JSONDecoder().raw_decode(text)
    total, failed, text = total + s.get("totalTestCount", 0), failed + s.get("failedTests", 0), text[end:].strip()
print(f"totalTestCount={total} failedTests={failed} (floor {floor})")
sys.exit(0 if total >= floor and failed == 0 else 1)
' "$min_tests"
exit "$build_status"
}
main "$@"
REMOTE
