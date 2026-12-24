#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/../.."
work="$(mktemp -d "${TMPDIR:-/tmp}/cadence-shortcuts.XXXXXX")"
trap 'rm -f "$work/Baseline.swift" "$work/probe"; rmdir "$work"' EXIT
source=Cadence/Services/ShortcutExpansionService.swift
git show "dcfc1041d7dd80125a460af613ff9c15049d51ab:$source" |
    sed -n '/^enum ShortcutExpansionService/,$p' |
    sed '1i\
import Foundation
s/enum ShortcutExpansionService/enum Baseline/' > "$work/Baseline.swift"
xcrun swiftc -O -whole-module-optimization -parse-as-library "$work/Baseline.swift" "$source" \
    Cadence/Models/PersonalizationModels.swift tools/DictationPauseProbe/ShortcutProbe.swift -o "$work/probe"
"$work/probe"
