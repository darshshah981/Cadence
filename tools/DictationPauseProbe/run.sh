#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/../.."
derived="${CADENCE_INTEGRATION_DERIVED_DATA:?Set to a current Debug build DerivedData directory}"
products="$derived/Build/Products/Debug"
work="$(mktemp -d "${TMPDIR:-/tmp}/cadence-pause.XXXXXX")"
model="$HOME/Library/Application Support/Cadence/WhisperKit/models/argmaxinc/whisperkit-coreml/openai_whisper-base.en"
[[ -d "$model/TextDecoder.mlmodelc" ]] || { echo "Install the Base English model in Cadence first." >&2; exit 2; }
source=tools/DictationPauseProbe/main.swift
tail="Actually, make that Friday morning."
phrase="Please schedule the project review for Thursday afternoon."
case "${2:-short}" in
  long) phrase="Before we invite the whole team, I would like to review the budget with Maya and confirm the launch date. The updated schedule should leave enough time for accessibility testing. $phrase" ;;
  conditions)
    source=tools/DictationPauseProbe/Conditions.swift
    phrase="Please schedule the project review for Thursday"
    tail="Actually Friday, after the budget meeting."
    ;;
  vocabulary)
    source=tools/DictationPauseProbe/VocabularyProbe.swift
    phrase="Please ask Neela to check the Swift UI update by Friday."
    tail="Please ask Nina to check the schedule by Thursday."
    ;;
  repeat-tail|detect-repeat-tail) tail="Thursday afternoon. Actually, make that Friday morning." ;;
  short|compose|cold|tail|detect-tail) ;;
  *) echo "Choose short, long, compose, tail, repeat-tail, detect-tail, detect-repeat-tail, conditions, vocabulary or cold." >&2; exit 2 ;;
esac
say -o "$work/start.wav" --data-format=LEI16@16000 "$phrase"
say -o "$work/end.wav" --data-format=LEI16@16000 "$tail"
python3 - "$work" <<'PY'
from pathlib import Path
import sys, wave
for name in ['start','end']:
    path=Path(sys.argv[1])/(name+'.wav')
    with wave.open(str(path)) as audio:
        assert audio.getnchannels()==1 and audio.getsampwidth()==2 and audio.getframerate()==16000
        path.with_suffix('.pcm').write_bytes(audio.readframes(audio.getnframes()))
PY
xcrun swiftc -parse-as-library -swift-version 5 \
  -I "$products" -F "$products/PackageFrameworks" \
  -Xcc "-fmodule-map-file=$derived/Build/Intermediates.noindex/GeneratedModuleMaps/yyjson.modulemap" \
  -Xlinker -rpath -Xlinker "$products/Cadence Debug.app/Contents/MacOS" \
  -Xlinker -rpath -Xlinker "$products/PackageFrameworks" \
  "$source" \
  "$products/Cadence Debug.app/Contents/MacOS/Cadence Debug.debug.dylib" -o "$work/probe"
if [[ "${2:-short}" == conditions ]]; then
  /usr/bin/sandbox-exec -p '(version 1)(allow default)(deny network-outbound (remote ip "*:*"))' \
    "$work/probe" "$work" "${1:-6}" conditions
elif [[ "${2:-short}" == vocabulary ]]; then
  "$work/probe" "$work" "$model"
elif [[ "${2:-short}" == cold ]]; then
  for mode in cold overlap; do
    "$work/probe" "$work" 1 "$mode" | tee "$work/$mode.log"
  done
  diff <(grep '^synthetic=' "$work/cold.log") <(grep '^synthetic=' "$work/overlap.log")
else
  "$work/probe" "$work" "${1:-100}" "${2:-short}"
fi
