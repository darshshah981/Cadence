#!/usr/bin/env bash
# Read-only identity check for local builds, signed exports and mounted DMGs.
# Signature verification, notarization and Gatekeeper are separate checks.
set -euo pipefail

if [[ $# -ne 2 || ! "$2" =~ ^[0-9a-f]{40}$ ]]; then
  echo "Usage: verify_release_identity.sh /path/to/Cadence.app <full-git-commit>" >&2
  exit 2
fi
app="$1"
expected="$2"
plist="$app/Contents/Info.plist"
binary="$app/Contents/MacOS/Cadence"

if [[ "${app##*/}" != Cadence.app || ! -d "$app" || -L "$app" || ! -f "$plist" || -L "$plist" ||
      ! -f "$binary" || ! -x "$binary" || -L "$binary" ]]; then
  echo "Missing or invalid Cadence Release bundle, Info.plist or executable." >&2
  exit 1
fi

require_string() {
  local key="$1" wanted="$2" actual
  if ! actual="$(/usr/bin/plutil -extract "$key" raw -expect string -o - "$plist")" ||
      [[ "$actual" != "$wanted" ]]; then
    echo "Release identity mismatch for $key. Rebuild from the expected source without modifying the app." >&2
    exit 1
  fi
}

require_string CFBundleDisplayName Cadence
require_string CFBundleIdentifier com.darshshah.Cadence
require_string CFBundleExecutable Cadence
require_string CFBundlePackageType APPL
require_string CadenceSourceCommit "$expected"
printf '%s\n' "$expected"
