#!/bin/bash
# Local-only replay of the synthetic request first documented at b82a80d.
set -euo pipefail
[[ $# == 1 && "$1" == --run ]] || { echo 'Usage: compare_pilot.sh --run' >&2; exit 2; }
cd "$(dirname "$0")/../.."
: "${CADENCE_PILOT_BASELINE_DERIVED_DATA:?Use a separate clean Debug build of b82a80dc}"
: "${CADENCE_INTEGRATION_DERIVED_DATA:?Use a clean Debug build of the current checkout}"
git diff --quiet HEAD -- Cadence Cadence.xcodeproj project.yml
evidence="$PWD/Build/ComposeRoadmap/pilot-comparison"
mkdir -p "$evidence"
work="$(mktemp -d "$evidence/run.XXXXXX")"
printf 'Synthetic comparison in %s\n' "$work"
compile_pilot() {
  local tag="$1" derived="$2" expected="$3" actual
  shift 3
  local products="$derived/Build/Products/Debug"
  local app="$products/Cadence Debug.app"
  actual="$(plutil -extract CadenceSourceCommit raw -o - "$app/Contents/Info.plist")"
  [[ "$actual" == "$expected" ]] || { echo "Unexpected $tag revision." >&2; exit 2; }
  printf '%s %s\n' "$tag" "$actual" | tee -a "$work/revisions.txt"
  xcrun swiftc -parse-as-library -swift-version 5 "$@" \
    -I "$products" -F "$products/PackageFrameworks" \
    -Xcc "-fmodule-map-file=$derived/Build/Intermediates.noindex/GeneratedModuleMaps/yyjson.modulemap" \
    -Xlinker -rpath -Xlinker "$app/Contents/MacOS" \
    -Xlinker -rpath -Xlinker "$products/PackageFrameworks" \
    tools/ComposeDocumentMemoryProbe/PilotComparison.swift \
    "$app/Contents/MacOS/Cadence Debug.debug.dylib" -o "$work/$tag"
}
compile_pilot baseline "$CADENCE_PILOT_BASELINE_DERIVED_DATA" b82a80dc04e98153fefad3fe818725f79042beb8 -D HISTORICAL
compile_pilot current "$CADENCE_INTEGRATION_DERIVED_DATA" "$(git rev-parse HEAD)"
python3 -B - "$work" <<'PY'
import json
from pathlib import Path
import subprocess
import sys
work = Path(sys.argv[1])
order = [("baseline", "first"), ("baseline", "retry"), ("current", "first"), ("current", "retry")]
records = []
for tag, arm in order + list(reversed(order)):
    result = subprocess.run(["/usr/bin/sandbox-exec", "-p", '(version 1)(allow default)(deny network-outbound (remote ip "*:*"))',
                             str(work / tag), arm], text=True, stdout=subprocess.PIPE, timeout=90, check=True)
    receipts = [json.loads(line[6:]) for line in result.stdout.splitlines() if line.startswith("PILOT ")]
    if len(receipts) != 1 or receipts[0].get("arm") != arm:
        raise SystemExit("Missing or ambiguous synthetic result.")
    record = dict(receipts[0], version=tag)
    records.append(record)
    with (work / "results.jsonl").open("a") as evidence:
        evidence.write(json.dumps(record, ensure_ascii=False, sort_keys=True) + "\n")
    print(tag, arm, record["path"], record["result"], flush=True)
for tag, arm in order:
    pair = [r for r in records if (r["version"], r["arm"]) == (tag, arm)]
    if len(pair) != 2 or any(pair[0][k] != pair[1][k] for k in ("system", "user", "path")):
        raise SystemExit("Repeated arm did not compile identical input.")
    expected_path = "prepared" if (tag, arm) == ("current", "first") else "generated"
    if any(r["path"] != expected_path for r in pair):
        raise SystemExit("Unexpected provider path.")
    if tag == "current" and any(r["result"] != "accepted" for r in pair):
        raise SystemExit("Current local path needs review.")
    if any(r["result"] not in {"accepted", "rejected", "requestDeclined"} for r in pair):
        raise SystemExit("Provider failure is not a writing-quality result.")
for tag in ("baseline", "current"):
    first, retry = (next(r for r in records if r["version"] == tag and r["arm"] == arm)
                    for arm in ("first", "retry"))
    if first["user"] == retry["user"]:
        raise SystemExit("The repair did not change the request.")
for record in records:
    if record["version"] != "current":
        continue
    if record["includesDiscardedDay"] != "false" or record["includesSourceFact"] != str(record["arm"] == "first").lower():
        raise SystemExit("The source or discarded correction crossed a request boundary.")
    text = record["review"].casefold()
    if not all(word in text for word in ("nila", "pilot", "tentativ", "friday")) or any(
        word in text for word in ("thursday", "launch", "confirm", "approv", "guarantee", "promise")
    ):
        raise SystemExit("Check the corrected day, role and tentative status.")
print("Eight results captured. Inspect the synthetic drafts for meaning and commitments.")
PY
bash scripts/verify_scribe_privacy_canaries.sh "$work/results.jsonl"
