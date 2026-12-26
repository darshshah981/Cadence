#!/bin/bash
# Compile two external probes. Do not re-sign or edit the frozen applications.
set -euo pipefail
umask 077
[[ $# == 2 ]] || { echo 'Usage: build.sh scratch-root output-directory' >&2; exit 2; }
root="$1"
output="$2"
tool="$(cd "$(dirname "$0")" && pwd -P)"
mkdir "$output"
for side in baseline candidate; do
  derived="$root/reference-$side/derived"
  products="$derived/Build/Products/Debug"
  macos="$products/Cadence Debug.app/Contents/MacOS"
  define="REFERENCE_BASELINE"
  if [[ "$side" == candidate ]]; then define="REFERENCE_CANDIDATE"; fi
  xcrun swiftc -parse-as-library -swift-version 5 -D "$define" \
    -import-objc-header "$tool/Usage.h" -I "$products" -F "$products/PackageFrameworks" \
    -Xcc "-fmodule-map-file=$derived/Build/Intermediates.noindex/GeneratedModuleMaps/yyjson.modulemap" \
    -Xlinker -rpath -Xlinker "$macos" -Xlinker -rpath -Xlinker "$products/PackageFrameworks" \
    "$tool/Runner.swift" "$macos/Cadence Debug.debug.dylib" -o "$output/$side"
done
