#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/../.."
work="$(mktemp -d "${TMPDIR:-/tmp}/cadence-preprocess.XXXXXX")"
trap 'rm -f "$work/Baseline.swift" "$work/probe"; rmdir "$work"' EXIT
source=Cadence/Services/TranscriptionAudioPreprocessor.swift
git show "357efacdfa2ebc26f4bfca79217b6b8e7664e17f:$source" |
    sed 's/enum TranscriptionAudioPreprocessor/enum Baseline/' > "$work/Baseline.swift"
xcrun swiftc -O -whole-module-optimization -parse-as-library "$work/Baseline.swift" "$source" \
    tools/DictationPauseProbe/PreprocessProbe.swift -o "$work/probe"
"$work/probe"
