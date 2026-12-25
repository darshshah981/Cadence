#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/../.."
derived="${CADENCE_INTEGRATION_DERIVED_DATA:?Set to a current Debug build DerivedData directory}"
products="$derived/Build/Products/Debug"
library="$products/Cadence Debug.app/Contents/MacOS/Cadence Debug.debug.dylib"
[[ -f "$library" && -z "$(find Cadence -name '*.swift' -newer "$library" -print -quit)" ]] || exit 2
work="$(mktemp -d "${TMPDIR:-/tmp}/cadence-queue.XXXXXX")"
trap 'rm -f "$work/Old.swift" "$work/probe"; rmdir "$work"' EXIT
{
    echo 'import Foundation'
    echo '@testable import Cadence'
    git show 1a3bf4279da63543442566ba98c50f76ba228546:Cadence/Services/AudioCaptureService.swift |
        sed -n '/^protocol SpeechInterruptionObserving:/,/^}/p; /^private final class SpeechInterruption:/,$p' | sed 's/SpeechAudioStream/OldStream/g'
} > "$work/Old.swift"
xcrun swiftc -parse-as-library -swift-version 5 -I "$products" -F "$products/PackageFrameworks" \
  -Xcc "-fmodule-map-file=$derived/Build/Intermediates.noindex/GeneratedModuleMaps/yyjson.modulemap" \
  -Xlinker -rpath -Xlinker "$(dirname "$library")" -Xlinker -rpath -Xlinker "$products/PackageFrameworks" \
  "$work/Old.swift" tools/DictationPauseProbe/QueueProbe.swift "$library" -o "$work/probe"
"$work/probe"
