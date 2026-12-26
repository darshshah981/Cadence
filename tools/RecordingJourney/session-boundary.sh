#!/bin/bash
# Observe one explicitly arranged sleep. This script never sleeps the machine.
set -euo pipefail
umask 077
[[ $# == 1 && ( $1 == --rehearse || $1 == --observe ) ]] || {
    echo "Usage: session-boundary.sh --rehearse | --observe" >&2
    exit 2
}
cd "$(dirname "$0")/../.."
derived="${CADENCE_INTEGRATION_DERIVED_DATA:?Set to a current Debug build-for-testing directory}"
products="$derived/Build/Products/Debug"
runs=("$derived/Build/Products"/Cadence_macosx*.xctestrun)
[[ ${#runs[@]} == 1 && -f "${runs[0]}" ]] || { echo "Build Cadence for testing first." >&2; exit 2; }
token=$(uuidgen)
folder="/private/tmp/cadence-sleep-$token"
mkdir -m 700 "$folder"
cleanup() {
    rm -f -- "$folder/disposable" "$folder/armed" "$folder/audio" "$folder/runner"
    rmdir -- "$folder" || true
}
trap cleanup EXIT
printf '%s' "$token" > "$folder/disposable"
system_profiler SPAudioDataType -json | python3 -c '
import sys, json
items = [d for group in json.load(sys.stdin)["SPAudioDataType"] for d in group.get("_items", [])]
for kind in ("input", "output"):
    devices = [d for d in items if d.get(f"coreaudio_default_audio_{kind}_device") == "spaudio_yes"]
    if len(devices) != 1 or devices[0].get("coreaudio_device_transport") != "coreaudio_device_type_builtin":
        raise SystemExit("Both default audio devices must be built in.")
'
app="$products/Cadence Debug.app"
xcrun swiftc -parse-as-library -swift-version 5 -I "$products" -F "$products/PackageFrameworks" \
    -Xcc "-fmodule-map-file=$derived/Build/Intermediates.noindex/GeneratedModuleMaps/yyjson.modulemap" \
    -Xlinker -rpath -Xlinker "$app/Contents/MacOS" -Xlinker -rpath -Xlinker "$products/PackageFrameworks" \
    tools/RecordingJourney/SessionAudio.swift CadenceTests/DictationFixtureServices.swift \
    "$app/Contents/MacOS/Cadence Debug.debug.dylib" -o "$folder/runner"
unset TEST_RUNNER_CADENCE_CHECK_PHYSICAL_SLEEP CADENCE_CHECK_PHYSICAL_SLEEP
export TEST_RUNNER_CADENCE_CHECK_BUILTIN_PLAYBACK=1
if [[ $1 == --observe ]]; then export TEST_RUNNER_CADENCE_CHECK_PHYSICAL_SLEEP="$token"; fi
run_audio() {
    /usr/bin/sandbox-exec -p '(version 1)(allow default)(deny network-outbound (remote ip "*:*"))' \
        "$folder/runner" "$@"
}
# An empty selector must not pass a live check. Require both result markers.
run_checks() {
    /usr/bin/xcodebuild test-without-building -xctestrun "${runs[0]}" \
        -destination 'platform=macOS,arch=arm64' -only-testing:CadenceTests/DesktopSessionBoundaryTests \
        -parallel-testing-enabled NO -test-timeouts-enabled YES \
        -default-test-execution-time-allowance 300 -maximum-test-execution-time-allowance 360 \
        2>&1 | awk -v physical="$1" '
        /Cadence citation rendered through an audio engine/ { clip=1; print }
        /Cadence observed willSleep then didWake/ { cycle=1; print }
        /Test expiryAcrossSessionBoundary\(\) passed/ { passed=1; print }
        /recorded an issue|TEST EXECUTE FAILED/ { print }
        END { exit !(clip && passed && (physical != "--observe" || cycle)) }'
}
if [[ $1 == --rehearse ]]; then
    run_checks "$1"
    run_audio --rehearse
    exit
fi
run_checks "$1" &
native=$!
for ((i=0; i<300; i++)); do
    [[ ! -f "$folder/armed" ]] || break
    kill -0 "$native" 2>/dev/null || { wait "$native"; exit 2; }
    sleep 0.1
done
[[ -f "$folder/armed" ]] || { echo "No native marker. Keep the Mac awake." >&2; exit 3; }
run_audio --observe "$token" &
audio=$!
for ((i=0; i<60; i++)); do
    [[ ! -f "$folder/audio" ]] || break
    kill -0 "$audio" 2>/dev/null || break
    sleep 0.05
done
if [[ -f "$folder/audio" ]] && kill -0 "$audio" && kill -0 "$native"; then
    echo "Both checks are ready. Sleep the Mac now, then wake and unlock after 20–30 seconds."
else
    echo "Audio did not arm. Keep the Mac awake." >&2
fi
code=0
wait "$audio" || code=1
wait "$native" || code=1
exit "$code"
