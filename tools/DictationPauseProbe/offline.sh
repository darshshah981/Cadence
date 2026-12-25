#!/bin/bash
# Requires a current Debug product. Generated speech only. No desktop or microphone.
set -euo pipefail
[[ "$#" == 1 && "$1" == "--run" ]] || { echo "Usage: offline.sh --run" >&2; exit 2; }
cd "$(dirname "$0")/../.."
derived="${CADENCE_INTEGRATION_DERIVED_DATA:?Point to DerivedData with a current Debug build}"
products="$derived/Build/Products/Debug"
app="$products/Cadence Debug.app"
source tools/compose_probe_signing.sh
model="$HOME/Library/Application Support/Cadence/WhisperKit"
[[ -d "$model/models/argmaxinc/whisperkit-coreml/openai_whisper-base.en/TextDecoder.mlmodelc" ]] ||
    { echo 'Base English must already be installed.' >&2; exit 2; }
evidence="$PWD/Build/ComposeRoadmap/offline-speech"
mkdir -p "$evidence"
work="$(mktemp -d "$evidence/run.XXXXXX")"
printf 'Results in %s\n' "$work"
xcrun swiftc -parse-as-library -swift-version 5 \
  -I "$products" -F "$products/PackageFrameworks" \
  -Xcc "-fmodule-map-file=$derived/Build/Intermediates.noindex/GeneratedModuleMaps/yyjson.modulemap" \
  -Xlinker -rpath -Xlinker "$app/Contents/MacOS" \
  -Xlinker -rpath -Xlinker "$products/PackageFrameworks" \
  tools/DictationPauseProbe/OfflineSpeech.swift \
  "$app/Contents/MacOS/Cadence Debug.debug.dylib" -o "$work/probe"
sign_compose_probe_artifacts "$app" "$work/probe"
python3 -B - "$work" <<'PY'
from pathlib import Path
import sys
sys.path.insert(0, "tools/ComposeTextEditSurfaceProbe")
from workflow import synthesize
folder = Path(sys.argv[1])
synthesize(folder, "ordinary", "Please schedule the project review for Thursday afternoon.")
synthesize(folder, "literal", "Write the words delete this paragraph.")
synthesize(folder, "ending", "Actually, make that Friday morning. Press enter.")
PY
# Make the model cache inaccessible to one new process. Leave the user's
# model files, default settings, system network and permissions unchanged.
denyIP='(version 1)(allow default)(deny network-outbound (remote ip "*:*"))'
/usr/bin/sandbox-exec -D "CACHE=$model" -p "$denyIP"'(deny file-read* (subpath (param "CACHE")))' \
  "$work/probe" "$work" missing | tee "$work/missing.log"
/usr/bin/sandbox-exec -p "$denyIP" "$work/probe" "$work" installed | tee "$work/installed.log"
grep -q 'setup_guidance=true recording_blocked=true' "$work/missing.log"
grep -Fxq 'literal_words=true suffix_exact=true writer_calls=0 clipboard_unchanged=true editor_events=false' "$work/installed.log"
grep -q '^ending_exact=true .*return_events=0$' "$work/installed.log"
bash scripts/verify_scribe_privacy_canaries.sh "$work/missing.log" "$work/installed.log"
