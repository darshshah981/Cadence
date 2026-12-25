#!/bin/bash
# Opt-in synthetic raw-audio recovery checks. Never exhaust the host disk.
set -euo pipefail
[[ "$#" == 1 && "$1" == --run ]] || { echo "Usage: durability.sh --run" >&2; exit 2; }
umask 077
cd "$(dirname "$0")/../.."
derived="${CADENCE_INTEGRATION_DERIVED_DATA:?Set the directory containing a current Debug build}"
products="$derived/Build/Products/Debug"
app="$products/Cadence Debug.app"
work="$(mktemp -d "${TMPDIR:-/tmp}/cadence-durable-XXXXXXXX")"
touch "$work/.disposable"
volume="$work/full"
mkdir "$volume"
cleanup() {
    if [[ "$(stat -f %d "$volume")" != "$(stat -f %d "$work")" ]]; then
        hdiutil detach "$volume" -quiet || { echo "Cannot detach temporary disk. Preserved working folder." >&2; return 1; }
    fi
    [[ -f "$work/.disposable" && "$(stat -f %d "$volume")" == "$(stat -f %d "$work")" ]] || return 1
    rm -rf -- "$work"
}
trap cleanup EXIT
xcrun swiftc -parse-as-library -swift-version 5 \
  -I "$products" -F "$products/PackageFrameworks" \
  -Xcc "-fmodule-map-file=$derived/Build/Intermediates.noindex/GeneratedModuleMaps/yyjson.modulemap" \
  -Xlinker -rpath -Xlinker "$app/Contents/MacOS" \
  -Xlinker -rpath -Xlinker "$products/PackageFrameworks" \
  tools/MeetingTimingProbe/Durability.swift \
  "$app/Contents/MacOS/Cadence Debug.debug.dylib" -o "$work/durable"
run_probe() {
    /usr/bin/sandbox-exec -p '(version 1)(allow default)(deny network-outbound (remote ip "*:*"))' \
        "$work/durable" "$1" "$work"
}
status=0
run_probe crash || status=$?
[[ "$status" == 72 ]]
run_probe inspect-crash
run_probe interrupt
run_probe inspect-interrupt
hdiutil create -size 32m -volname CadenceDisposable -fs HFS+ "$work/capacity.dmg"
hdiutil attach -nobrowse -noautoopen -mountpoint "$volume" "$work/capacity.dmg"
[[ "$(stat -f %d "$volume")" != "$(stat -f %d "$work")" ]]
touch "$volume/.disposable-volume"
run_probe full
run_probe inspect-full
echo "durability=passed"
