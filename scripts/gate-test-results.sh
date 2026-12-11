#!/usr/bin/env bash
# Gates a CI test pass on its result bundles and names every test that passed only on its retry.
#   scripts/gate-test-results.sh <floor> <result.xcresult>...
# Fails unless the bundles together count at least <floor> tests, with none failed and none skipped: a run
# that executes no tests also ends in TEST SUCCEEDED, and with the demo running nothing may skip.
# The UI passes run with one retry per failing test (-retry-tests-on-failure -test-iterations 2). A test that
# fails both runs still fails here. A test that needed its retry is listed on stdout, as a warning
# annotation, and in $GITHUB_STEP_SUMMARY when that is set, so a flaky test is never silent.
set -euo pipefail
floor=${1:?usage: $0 <floor> <result.xcresult>...}
shift
[[ $# -gt 0 ]] || { echo "usage: $0 <floor> <result.xcresult>..." >&2; exit 2; }

python3 -I - "$floor" "$@" <<'PY'
import json, os, subprocess, sys

floor, bundles = int(sys.argv[1]), sys.argv[2:]

def results(kind, bundle):
    out = subprocess.run(["xcrun", "xcresulttool", "get", "test-results", kind, "--path", bundle, "--compact"],
                         check=True, capture_output=True, text=True).stdout
    return json.loads(out)

def retried(node, found):
    runs = [c for c in node.get("children", []) if c.get("nodeType") == "Repetition"]
    if node.get("nodeType") == "Test Case" and len(runs) > 1:
        first = runs[0]
        why = next((c.get("name", "") for c in first.get("children", []) if c.get("nodeType") == "Failure Message"), "")
        found.append((node.get("nodeIdentifier") or node.get("name", "?"), node.get("result", "?"),
                      why.splitlines()[0] if why else ""))
    for child in node.get("children", []):
        if child.get("nodeType") != "Repetition":
            retried(child, found)

total = failed = skipped = 0
flaky, missing = [], []
for bundle in bundles:
    if not os.path.isdir(bundle):
        missing.append(bundle)
        continue
    s = results("summary", bundle)
    total += s.get("totalTestCount", 0)
    failed += s.get("failedTests", 0)
    skipped += s.get("skippedTests", 0)
    for node in results("tests", bundle).get("testNodes", []):
        retried(node, flaky)

for bundle in missing:
    print(f"no result bundle at {bundle}: its test step did not run")
print(f"totalTestCount={total} failedTests={failed} skippedTests={skipped} (floor {floor})")
lines = [f"- `{name}`: {result} after a retry. First run: {why or 'no message'}" for name, result, why in flaky]
print(f"{len(flaky)} test(s) needed a retry")
for line, (name, result, why) in zip(lines, flaky):
    print(line)
    print(f"::warning title=Retried test::{name} {result.lower()} after a retry. First run: {why}")
summary = os.environ.get("GITHUB_STEP_SUMMARY")
if summary:
    with open(summary, "a", encoding="utf-8") as f:
        f.write(f"### {os.environ.get('GITHUB_JOB', 'Tests')}: {total} tests, {failed} failed, "
                f"{skipped} skipped, {len(flaky)} retried\n\n")
        f.write("\n".join(lines) + "\n\n" if lines else "No test needed a retry.\n\n")
sys.exit(0 if total >= floor and failed == 0 and skipped == 0 and not missing else 1)
PY
