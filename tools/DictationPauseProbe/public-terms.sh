#!/bin/bash
# Ronan McGovern, Trelis Research, AI-Terms public split (CC BY 4.0).
# Earnings25 by Denglin Jiang et al., Bloomberg. See README.md.
# Accept only the pinned public data. Do not open the microphone, load
# personal settings, contact a transcription service or log any speech.
set -euo pipefail
umask 077
usage() {
  echo "Usage: public-terms.sh --run [--turbo] AI_TERMS.parquet [EARNINGS_06.parquet EARNINGS_19.parquet]" >&2
  exit 2
}
[[ "${1:-}" == "--run" ]] || usage
shift
model=()
if [[ "${1:-}" == "--turbo" ]]; then
  model=(--turbo)
  shift
fi
[[ "$#" == 1 || "$#" == 3 ]] || usage
datasets=()
for file in "$@"; do
  [[ -f "$file" ]] || { echo "Missing public input." >&2; exit 2; }
  datasets+=("$(cd "$(dirname "$file")" && pwd)/$(basename "$file")")
done
cd "$(dirname "$0")/../.."
derived="${CADENCE_INTEGRATION_DERIVED_DATA:?Point to DerivedData with a current Debug build}"
products="$derived/Build/Products/Debug"
app="$products/Cadence Debug.app"
source tools/compose_probe_signing.sh
work="$(mktemp -d "${TMPDIR:-/tmp}/cadence-public-terms.XXXXXX")"
trap 'rm -rf "$work"' EXIT
# A standalone probe can resolve Bundle(for:) to its own directory. Use only
# the exact public resource that shipped in the Debug app.
cp "$app/Contents/Resources/CurrentSpeechVocabulary.txt" "$work/"
python3 -I -B tools/DictationPauseProbe/prepare-public-terms.py "$work" "${datasets[@]}"
xcrun swiftc -O -DDEBUG -parse-as-library -swift-version 5 \
  -I "$products" -F "$products/PackageFrameworks" \
  -Xcc "-fmodule-map-file=$derived/Build/Intermediates.noindex/GeneratedModuleMaps/yyjson.modulemap" \
  -Xlinker -rpath -Xlinker "$app/Contents/MacOS" \
  -Xlinker -rpath -Xlinker "$products/PackageFrameworks" \
  tools/DictationPauseProbe/PublicTerms.swift \
  "$app/Contents/MacOS/Cadence Debug.debug.dylib" -o "$work/probe"
sign_compose_probe_artifacts "$app" "$work/probe"
ulimit -c 0
/usr/bin/sandbox-exec -p '(version 1)(allow default)(deny network-outbound (remote ip "*:*"))' \
  "$work/probe" "$work" ${model[@]+"${model[@]}"}
