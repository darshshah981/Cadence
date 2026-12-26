#!/usr/bin/env bash
# This command only compiles stand-alone helpers. Both reject an unapproved desktop run.
set -euo pipefail
if [[ $# != 2 ]]; then
  echo 'Usage: bash tools/StableEditorProbe/build.sh <testable Debug DerivedData> <new private directory>' >&2
  exit 2
fi
umask 077
derived="$(cd "$1" && pwd -P)"
mkdir -m 700 "$2"
out="$(cd "$2" && pwd -P)"
cd "$(dirname "$0")/../.."
source tools/compose_probe_signing.sh
products="$derived/Build/Products/Debug"
app="$products/Cadence Debug.app"
library="$app/Contents/MacOS/Cadence Debug.debug.dylib"
test -f "$library"
common=(
  -parse-as-library -swift-version 5 -D CADENCE_STABLE_EDITOR_STUDY
  -I "$products" -F "$products/PackageFrameworks"
  -Xcc "-fmodule-map-file=$derived/Build/Intermediates.noindex/GeneratedModuleMaps/yyjson.modulemap"
  -Xlinker -rpath -Xlinker "$app/Contents/MacOS"
  -Xlinker -rpath -Xlinker "$products/PackageFrameworks"
  tools/StableEditorProbe/Study.swift "$library"
)
xcrun swiftc "${common[@]}" -D TEXTEDIT_STUDY tools/ComposeTextEditSurfaceProbe/{main,Workflow,WindowPressure}.swift -o "$out/native"
xcrun swiftc "${common[@]}" tools/NeutralBrowserProbe/main.swift -o "$out/browser"
sign_compose_probe_artifacts "$app" "$out/native" "$out/browser"
echo 'Compiled both isolated editor clients. No desktop checks have run.'
