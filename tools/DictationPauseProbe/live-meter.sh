#!/bin/bash
# Existing microphone permission only. Real input is never saved or transcribed.
set -euo pipefail
[[ "$#" == 1 && ( "$1" == --run || "$1" == --gestures ) ]] || {
  echo "Usage: live-meter.sh --run | --gestures" >&2; exit 2
}
umask 077
cd "$(dirname "$0")/../.."
derived="${CADENCE_INTEGRATION_DERIVED_DATA:?Set the directory containing a current Debug build}"
products="$derived/Build/Products/Debug"
app="$products/Cadence Debug.app"
work="$(mktemp -d "${TMPDIR:-/tmp}/cadence-live-meter-XXXXXXXX")"
trap 'rm -rf -- "$work"' EXIT
xcrun swiftc -parse-as-library -swift-version 5 \
  -I "$products" -F "$products/PackageFrameworks" \
  -Xcc "-fmodule-map-file=$derived/Build/Intermediates.noindex/GeneratedModuleMaps/yyjson.modulemap" \
  -Xlinker -rpath -Xlinker "$app/Contents/MacOS" \
  -Xlinker -rpath -Xlinker "$products/PackageFrameworks" \
  tools/DictationPauseProbe/LiveMeter.swift CadenceTests/DictationFixtureServices.swift \
  "$app/Contents/MacOS/Cadence Debug.debug.dylib" -o "$work/live-meter"
args=(--run)
if [[ "$1" == --gestures ]]; then
  python3 -B - "$work" <<'PY'
from pathlib import Path
import sys
sys.path.insert(0, "tools/ComposeTextEditSurfaceProbe")
from workflow import synthesize
synthesize(Path(sys.argv[1]), "gesture", "Please schedule the project review for Thursday afternoon.")
PY
  args=(--gestures "$work/gesture.pcm")
fi
/usr/bin/sandbox-exec -p '(version 1)(allow default)(deny network-outbound (remote ip "*:*"))' \
  "$work/live-meter" "${args[@]}"
