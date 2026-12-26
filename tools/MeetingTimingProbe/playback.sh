#!/bin/bash
# Low-level synthetic tones on the built-in speakers only. Never change system output or volume.
set -euo pipefail
[[ "$#" == 1 && "$1" == --play-synthetic-tones ]] || { echo "Usage: playback.sh --play-synthetic-tones" >&2; exit 2; }
umask 077
cd "$(dirname "$0")/../.."
derived="${CADENCE_INTEGRATION_DERIVED_DATA:?Set the directory containing a current Debug build}"
products="$derived/Build/Products/Debug"
app="$products/Cadence Debug.app"
work="$(mktemp -d "${TMPDIR:-/tmp}/cadence-playback-XXXXXXXX")"
trap 'rm -f "$work/probe"; rmdir "$work"' EXIT
xcrun swiftc -parse-as-library -swift-version 5 \
  -I "$products" -F "$products/PackageFrameworks" \
  -Xcc "-fmodule-map-file=$derived/Build/Intermediates.noindex/GeneratedModuleMaps/yyjson.modulemap" \
  -Xlinker -rpath -Xlinker "$app/Contents/MacOS" -Xlinker -rpath -Xlinker "$products/PackageFrameworks" \
  tools/MeetingTimingProbe/Playback.swift "$app/Contents/MacOS/Cadence Debug.debug.dylib" -o "$work/probe"
system_profiler SPAudioDataType -json | python3 -c '
import json, sys
devices = [d for group in json.load(sys.stdin)["SPAudioDataType"] for d in group.get("_items", [])
           if d.get("coreaudio_default_audio_output_device") == "spaudio_yes"]
if len(devices) != 1 or devices[0].get("coreaudio_device_transport") != "coreaudio_device_type_builtin":
    raise SystemExit("A built-in default output is required. No playback started.")
print("default_output=built_in")
'
/usr/bin/sandbox-exec -p '(version 1)(allow default)(deny network-outbound (remote ip "*:*"))' \
    "$work/probe" --play-synthetic-tones
