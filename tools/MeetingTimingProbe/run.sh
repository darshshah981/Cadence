#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/../.."
derived="$CADENCE_INTEGRATION_DERIVED_DATA"
products="$derived/Build/Products/Debug"
macos="$products/Cadence Debug.app/Contents/MacOS"
lib="$macos/Cadence Debug.debug.dylib"
if [[ "$#" == 1 && ( "$1" == "--search" || "$1" == "--recovery" || "$1" == "--markdown" ) ]]; then
  source=Search
  if [[ "$1" == "--recovery" ]]; then source=Recovery; fi
  if [[ "$1" == "--markdown" ]]; then source=Markdown; fi
  [[ -f "$lib" && -z "$(find Cadence -name '*.swift' -newer "$lib" -print -quit)" ]] ||
    { echo "Current Debug build required." >&2; exit 2; }
  work="$(mktemp -d "${TMPDIR:-/tmp}/cadence-meeting-probe.XXXXXX")"
  trap 'rm -rf "$work"' EXIT
  xcrun swiftc -parse-as-library -swift-version 5 -I "$products" -F "$products/PackageFrameworks" \
    -Xcc "-fmodule-map-file=$derived/Build/Intermediates.noindex/GeneratedModuleMaps/yyjson.modulemap" \
    -Xlinker -rpath -Xlinker "$macos" -Xlinker -rpath -Xlinker "$products/PackageFrameworks" \
    "tools/MeetingTimingProbe/$source.swift" "$lib" -o "$work/probe"
  if [[ "$source" == Markdown ]]; then
    "$work/probe" "$work"
    node tools/MeetingTimingProbe/check-markdown.mjs "$work"
  else
    "$work/probe"
  fi
  exit 0
fi
[[ "$#" == 0 ]] || { echo "Usage: run.sh [--search|--recovery|--markdown]" >&2; exit 2; }
model="$HOME/Library/Application Support/Cadence/WhisperKit/models/argmaxinc/whisperkit-coreml/openai_whisper-base.en"
[[ -d "$model/TextDecoder.mlmodelc" && -f "$lib" && -z "$(find Cadence -name '*.swift' -newer "$lib" -print -quit)" ]] ||
  { echo "Current Debug build and cached Base English model required." >&2; exit 2; }
python3 - "$derived" "$products" "$macos" "$lib" <<'PY'
from pathlib import Path
from tempfile import TemporaryDirectory
import subprocess, sys, wave
derived, products, macos, lib = sys.argv[1:]
lines = [
    "We agreed to visit the orchard next Thursday afternoon.",
    "The budget is still under review and has not been approved.",
    "Please ask the museum about tickets for the school trip.",
    "The team plans to meet by the river after lunch.",
    "The garden will be closed for repairs next week.",
    "We need to return these books to the library on Monday.",
    "The bridge inspection is scheduled for Friday morning.",
    "We might have to postpone the winter festival until January."
]
with TemporaryDirectory(prefix='cadence-meeting-timing-') as work:
    root = Path(work)
    for i, line in enumerate(lines):
        path = root / f'{i}.wav'
        subprocess.run(['/usr/bin/say', '-v', 'Samantha', '-o', str(path), '--data-format=LEI16@16000', line], check=True)
        with wave.open(str(path)) as audio:
            assert audio.getnchannels()==1 and audio.getsampwidth()==2 and audio.getframerate()==16000
            path.with_suffix('.pcm').write_bytes(audio.readframes(audio.getnframes()))
    binary = str(root/'probe')
    subprocess.run(['xcrun','swiftc','-parse-as-library','-swift-version','5','-I',products,
        '-F',products+'/PackageFrameworks','-Xcc','-fmodule-map-file='+derived+'/Build/Intermediates.noindex/GeneratedModuleMaps/yyjson.modulemap',
        '-Xlinker','-rpath','-Xlinker',macos,'-Xlinker','-rpath','-Xlinker',products+'/PackageFrameworks',
        'tools/MeetingTimingProbe/main.swift',lib,'-o',binary],check=True)
    result = subprocess.run(['/usr/bin/sandbox-exec','-p','(version 1)(allow default)(deny network-outbound (remote ip "*:*"))',
                             binary, work])
    sys.exit(result.returncode)
PY
