#!/bin/bash
# Disposable setup and private Keychain checks, followed by loopback redirects.
set -euo pipefail
[[ "$#" == 1 && "$1" == "--run" ]] || { echo 'Usage: run.sh --run' >&2; exit 2; }
cd "$(dirname "$0")/../.."
derived="${CADENCE_INTEGRATION_DERIVED_DATA:?Use an existing current Debug build}"
products="$derived/Build/Products/Debug"
app="$products/Cadence Debug.app"
source tools/compose_probe_signing.sh
umask 077
root="$PWD/Build/ComposeRoadmap/provider-verification"
mkdir -p "$root"
work="$(mktemp -d "$root/run.XXXXXX")"
echo "Results in $work"
xcrun swiftc -parse-as-library -swift-version 5 \
  -I "$products" -F "$products/PackageFrameworks" \
  -Xcc "-fmodule-map-file=$derived/Build/Intermediates.noindex/GeneratedModuleMaps/yyjson.modulemap" \
  -Xlinker -rpath -Xlinker "$app/Contents/MacOS" \
  -Xlinker -rpath -Xlinker "$products/PackageFrameworks" \
  tools/ProviderVerificationProbe/main.swift \
  "$app/Contents/MacOS/Cadence Debug.debug.dylib" -o "$work/provider-probe"
sign_compose_probe_artifacts "$app" "$work/provider-probe"
python3 -B tools/ProviderVerificationProbe/redirect.py "$work/provider-probe" | tee "$work/redirect.log"
cat "$work/lifecycle.log"
grep -Fxq 'temporary_keychain_removed=true' "$work/lifecycle.log"
for f in settings.plist application-data.json diagnostics/events.json diagnostics/export.json lifecycle.log redirect.log; do
    [[ -s "$work/$f" && ! -L "$work/$f" ]]
done
bash scripts/verify_scribe_privacy_canaries.sh \
  "$work/settings.plist" "$work/application-data.json" "$work/diagnostics" "$work/lifecycle.log" "$work/redirect.log"
