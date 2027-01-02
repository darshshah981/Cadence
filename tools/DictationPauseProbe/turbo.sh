#!/bin/bash
# Usage is explicit. Only the pinned OpenSLR test-clean/test-other archives are accepted.
set -euo pipefail
umask 077
ulimit -c 0
if [[ $# != 5 || "$1" != --run || ! "$2" =~ ^(direct|replay|long|stream)$ || ! "$3" =~ ^(development|holdout|fresh)$ ]]; then
    echo "Usage: turbo.sh --run direct|replay|long|stream development|holdout|fresh test-clean.tar.gz test-other.tar.gz" >&2
    exit 2
fi
mode="$2"
cohort="$3"
clean="$(cd "$(dirname "$4")" && pwd)/$(basename "$4")"
other="$(cd "$(dirname "$5")" && pwd)/$(basename "$5")"
cd "$(dirname "$0")/../.."
derived="${CADENCE_INTEGRATION_DERIVED_DATA:?Point to DerivedData with a current Debug build}"
products="$derived/Build/Products/Debug"
app="$products/Cadence Debug.app"
work="$(mktemp -d "${TMPDIR:-/tmp}/cadence-turbo.XXXXXX")"
trap 'rm -rf "$work"' EXIT
cp "$app/Contents/Resources/CurrentSpeechVocabulary.txt" "$work/"
mkdir "$work/reference"
ln -s "$HOME/Library/Application Support/Cadence/WhisperKit/models" "$work/reference/models"
python=python3
if command -v python3.11 >/dev/null; then python=python3.11; fi
"$python" -I -c 'import sys; sys.exit(0 if sys.version_info >= (3, 11) else 1)' || {
    echo "Python 3.11 or later is required." >&2
    exit 2
}
"$python" -I -B tools/DictationPauseProbe/prepare-turbo.py "$work" "$cohort" "$clean" "$other"
source tools/compose_probe_signing.sh
xcrun swiftc -O -DDEBUG -parse-as-library -swift-version 5 \
    -I "$products" -F "$products/PackageFrameworks" \
    -Xcc "-fmodule-map-file=$derived/Build/Intermediates.noindex/GeneratedModuleMaps/yyjson.modulemap" \
    -Xlinker -rpath -Xlinker "$app/Contents/MacOS" \
    -Xlinker -rpath -Xlinker "$products/PackageFrameworks" \
    tools/DictationPauseProbe/Turbo.swift "$app/Contents/MacOS/Cadence Debug.debug.dylib" -o "$work/probe"
sign_compose_probe_artifacts "$app" "$work/probe"
/usr/bin/sandbox-exec -p '(version 1)(allow default)(deny network-outbound (remote ip "*:*"))' \
    "$work/probe" "$work" "$mode"
