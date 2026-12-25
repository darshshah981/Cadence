#!/bin/bash
# The window belongs solely to this offline probe. No display capture.
set -euo pipefail
[[ "$#" == 1 && "$1" == "--run" ]] || { echo 'Usage: run.sh --run' >&2; exit 2; }
cd "$(dirname "$0")/../.."
derived="${CADENCE_INTEGRATION_DERIVED_DATA:?Use a matching testable Debug build}"
products="$derived/Build/Products/Debug"
app="$products/Cadence Debug.app"
umask 077
work="$(mktemp -d "/private/tmp/cadence-screen.XXXXXXXX")"
probe="$work/ScreenBoundaryProbe.app"
mkdir -p "$probe/Contents/MacOS"
echo "Results in $work"
xcrun swiftc -parse-as-library -swift-version 5 -target "$(uname -m)-apple-macos14.2" \
  -I "$products" -F "$products/PackageFrameworks" \
  -Xcc "-fmodule-map-file=$derived/Build/Intermediates.noindex/GeneratedModuleMaps/yyjson.modulemap" \
  -Xlinker -rpath -Xlinker "$app/Contents/MacOS" \
  -Xlinker -rpath -Xlinker "$products/PackageFrameworks" \
  tools/ScreenBoundaryProbe/main.swift "$app/Contents/MacOS/Cadence Debug.debug.dylib" \
  -o "$probe/Contents/MacOS/ScreenBoundaryProbe"
cat > "$probe/Contents/Info.plist" <<'PLIST'
<?xml version="1.0" encoding="UTF-8"?>
<plist version="1.0"><dict>
  <key>CFBundleIdentifier</key><string>com.example.Cadence.ScreenBoundaryProbe</string>
  <key>CFBundleExecutable</key><string>ScreenBoundaryProbe</string>
  <key>CFBundleName</key><string>ScreenBoundaryProbe</string>
  <key>CFBundlePackageType</key><string>APPL</string>
  <key>LSUIElement</key><true/>
</dict></plist>
PLIST
/usr/bin/codesign --force --sign - --timestamp=none "$probe"
trap 'touch "$work/done"' EXIT
/usr/bin/open -n -g "$probe" --args --window
for step in {1..60}; do [[ -s "$work/owner" ]] && break; sleep .1; done
[[ -s "$work/owner" && ! -L "$work/owner" ]]
sleep .3
NSUnbufferedIO=YES /usr/bin/sandbox-exec -p '(version 1)(allow default)(deny network-outbound (remote ip "*:*"))' \
  "$probe/Contents/MacOS/ScreenBoundaryProbe" --capture | tee "$work/summary.log"
grep -Fxq 'screen_boundary=pass' "$work/summary.log"
bash scripts/verify_scribe_privacy_canaries.sh "$work/summary.log"
