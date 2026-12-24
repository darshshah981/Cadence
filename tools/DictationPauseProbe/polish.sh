#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/../.."
work="$(mktemp -d "${TMPDIR:-/tmp}/cadence-polish.XXXXXX")"
trap 'rm -f "$work/Baseline.swift" "$work/Current.swift" "$work/probe"; rmdir "$work"' EXIT
source=Cadence/Models/DictationModels.swift
git show "f1d7ce4f486fb156c66b1350724c37a98aec0ede:$source" |
    sed -n '/^struct AppAwareTextPolisher {/,/^}/p' |
    sed 's/struct AppAwareTextPolisher/struct Baseline/' > "$work/Baseline.swift"
{
    echo 'import AppKit'
    sed -n '/^struct DictationTargetApplication:/,/^struct AudioCaptureSessionMetrics:/{ /^struct AudioCaptureSessionMetrics:/!p; }' "$source"
    sed -n '/^enum SpokenLiteralSpans {/,/^}/p' Cadence/Services/ShortcutExpansionService.swift
} > "$work/Current.swift"
sed -i '' '1i\
import Foundation
' "$work/Baseline.swift"
xcrun swiftc -O -whole-module-optimization -parse-as-library "$work/Baseline.swift" "$work/Current.swift" \
    tools/DictationPauseProbe/PolishProbe.swift -o "$work/probe"
"$work/probe"
