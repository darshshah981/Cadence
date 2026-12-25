#!/bin/bash
# Requires a Debug build and installed model fixtures. All mutations are in a private clone.
set -euo pipefail
umask 077
cd "$(dirname "$0")/../.."
derived="${CADENCE_INTEGRATION_DERIVED_DATA:?Set the directory containing a current Debug build}"
products="$derived/Build/Products/Debug"
app="$products/Cadence Debug.app"
cache="$HOME/Library/Application Support/Cadence/WhisperKit"
[[ -d "$cache/models/openai/whisper-base.en" ]] || { echo "Missing cached tokenizers" >&2; exit 2; }
work="$(mktemp -d "${TMPDIR:-/tmp}/cadence-speech-cache.XXXXXX")"
trap 'rm -rf -- "$work"' EXIT
touch "$work/.cadence-disposable-model-probe"
mkdir -p "$work/home" "$work/temporary" "$work/cache/models/argmaxinc/whisperkit-coreml"
# Clone only the four tokenizer filesets and the two Core ML fixtures.
cp -cR "$cache/models/openai" "$work/cache/models/"
for name in tiny.en base.en; do
  cp -cR "$cache/models/argmaxinc/whisperkit-coreml/openai_whisper-$name" "$work/cache/models/argmaxinc/whisperkit-coreml/"
done
xcrun swiftc -parse-as-library -swift-version 5 \
  -I "$products" -F "$products/PackageFrameworks" \
  -Xcc "-fmodule-map-file=$derived/Build/Intermediates.noindex/GeneratedModuleMaps/yyjson.modulemap" \
  -Xlinker -rpath -Xlinker "$app/Contents/MacOS" \
  -Xlinker -rpath -Xlinker "$products/PackageFrameworks" \
  tools/DictationPauseProbe/ModelBoundaries.swift \
  "$app/Contents/MacOS/Cadence Debug.debug.dylib" -o "$work/boundaries"
# Fail closed even if an SDK uses a session outside the observer. No personal
# credential is needed to observe the explicit public model metadata request.
env -i PATH=/usr/bin:/bin:/usr/sbin:/sbin HOME="$work/home" TMPDIR="$work/temporary/" \
  HF_HOME="$work/home" HF_HUB_DISABLE_IMPLICIT_TOKEN=1 \
  /usr/bin/sandbox-exec -D CACHE="$cache" -D REALHOME="$HOME" \
  -p '(version 1)(allow default)(deny network-outbound (remote ip "*:*"))(deny file-read* file-write* (subpath (param "CACHE")) (subpath (string-append (param "REALHOME") "/.cache/huggingface")) (subpath (string-append (param "REALHOME") "/.huggingface")))' \
  "$work/boundaries" "$work"
