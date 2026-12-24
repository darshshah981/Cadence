#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/../.."
derived="${CADENCE_INTEGRATION_DERIVED_DATA:?Set to the DerivedData directory for a current macOS Debug build}"
products="$derived/Build/Products/Debug"
output="$(mktemp -d "${TMPDIR:-/tmp}/cadence-memory-probe.XXXXXX")"
xcrun swiftc -parse-as-library -swift-version 5 \
  -I "$products" -F "$products/PackageFrameworks" \
  -Xcc "-fmodule-map-file=$derived/Build/Intermediates.noindex/GeneratedModuleMaps/yyjson.modulemap" \
  -Xlinker -rpath -Xlinker "$products/Cadence Debug.app/Contents/MacOS" \
  -Xlinker -rpath -Xlinker "$products/PackageFrameworks" \
  tools/ComposeDocumentMemoryProbe/main.swift \
  "$products/Cadence Debug.app/Contents/MacOS/Cadence Debug.debug.dylib" -o "$output/probe"
"$output/probe" "$@"
