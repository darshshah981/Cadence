#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/../.."
derived="${CADENCE_INTEGRATION_DERIVED_DATA:?Set to the DerivedData directory for a current macOS Debug build}"
products="$derived/Build/Products/Debug"
library="$products/Cadence Debug.app/Contents/MacOS/Cadence Debug.debug.dylib"
if [[ ! -f "$library" ]] || [[ -n "$(find Cadence -name '*.swift' -newer "$library" -print -quit)" ]]; then
  echo "Build the current Cadence Debug target first." >&2
  exit 2
fi
output="$(mktemp -d "${TMPDIR:-/tmp}/cadence-memory-probe.XXXXXX")"
trap 'rm -f "$output/probe"; rmdir "$output"' EXIT
xcrun swiftc -parse-as-library -swift-version 5 \
  -I "$products" -F "$products/PackageFrameworks" \
  -Xcc "-fmodule-map-file=$derived/Build/Intermediates.noindex/GeneratedModuleMaps/yyjson.modulemap" \
  -Xlinker -rpath -Xlinker "$products/Cadence Debug.app/Contents/MacOS" \
  -Xlinker -rpath -Xlinker "$products/PackageFrameworks" \
  tools/ComposeDocumentMemoryProbe/main.swift \
  "$library" -o "$output/probe"
if [[ "${1:-}" == "--mlx-writing" ]]; then
  "${MLX_PYTHON:-python3}" -I tools/ComposeDocumentMemoryProbe/compare_mlx.py "$output/probe" "${2:?Pass a local MLX model directory}" "${@:3}"
else
  "$output/probe" "$@"
fi
