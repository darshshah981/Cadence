#!/usr/bin/env bash
# Opt in explicitly. A missing browser or an unobserved field is a failure.
set -euo pipefail
if [[ $# != 1 || ( "$1" != --chrome && "$1" != --chrome-beta ) ]]; then
  echo "Usage: run.sh --chrome | --chrome-beta" >&2
  exit 2
fi
cd "$(dirname "$0")/../.."
derived="${CADENCE_INTEGRATION_DERIVED_DATA:?Use a matching testable Debug build}"
products="$derived/Build/Products/Debug"
app="$products/Cadence Debug.app"
umask 077
work="$(mktemp -d "/private/tmp/cadence-neutral.XXXXXXXX")"
trap 'unlink "$work/neutral" 2>/dev/null || true; rmdir "$work" 2>/dev/null || true' EXIT
xcrun swiftc -parse-as-library -swift-version 5 -target "$(uname -m)-apple-macos14.2" \
  -I "$products" -F "$products/PackageFrameworks" \
  -Xcc "-fmodule-map-file=$derived/Build/Intermediates.noindex/GeneratedModuleMaps/yyjson.modulemap" \
  -Xlinker -rpath -Xlinker "$app/Contents/MacOS" \
  -Xlinker -rpath -Xlinker "$products/PackageFrameworks" \
  tools/NeutralBrowserProbe/main.swift "$app/Contents/MacOS/Cadence Debug.debug.dylib" \
  -o "$work/neutral"
NSUnbufferedIO=YES "$work/neutral" "$1"
