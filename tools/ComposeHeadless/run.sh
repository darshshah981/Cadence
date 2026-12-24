#!/bin/bash
# Run only the reviewed, injected service suites against an already-built
# Debug library. No app launch, editor host, real event posting or UI tests.
set -euo pipefail
cd "$(dirname "$0")/../.."
derived_data="${CADENCE_INTEGRATION_DERIVED_DATA:-$PWD/.derived-data-contracts}"
products="$derived_data/Build/Products/Debug"
app_macos="$products/Cadence Debug.app/Contents/MacOS"
generated_maps="$derived_data/Build/Intermediates.noindex/GeneratedModuleMaps/yyjson.modulemap"
testing_frameworks="$(xcrun --show-sdk-platform-path)/Developer/Library/Frameworks"
swiftc_path="$(xcrun --find swiftc)"
toolchain_usr="$(cd "$(dirname "$swiftc_path")/.." && pwd)"
testing_plugin="$toolchain_usr/lib/swift/host/plugins/testing/libTestingMacros.dylib"
library="$app_macos/Cadence Debug.debug.dylib"
if [[ ! -f "$library" ]] || [[ -n "$(find Cadence -name '*.swift' -newer "$library" -print -quit)" ]]; then
  echo 'Build the current Cadence Debug target first with xcodebuild build and the same derived data directory.' >&2
  exit 2
fi
work="$(mktemp -d "${TMPDIR:-/tmp}/cadence-headless.XXXXXX")"
trap 'rm -f "$work/runner" "$work/results.log"; rmdir "$work"' EXIT
if [[ "${1:-}" == "--draft-only" ]]; then
  suites=(CadenceTests/ScribeDraftRefinementPolicyTests.swift)
  shift
elif [[ "${1:-}" == "--memory-only" ]]; then
  suites=(CadenceTests/ScribePersistentMemoryDomainStoreTests.swift CadenceTests/ScribePersistentMemoryStoreTests.swift)
  shift
elif [[ "${1:-}" == "--meeting-only" ]]; then
  suites=(CadenceTests/MeetingFollowUpTests.swift)
  shift
elif [[ "${1:-}" == "--delivery-only" ]]; then
  suites=(CadenceTests/DictationCoordinatorTests.swift CadenceTests/ScribeContextServiceTests.swift CadenceTests/TextInsertionCapabilityTests.swift)
  shift
elif [[ "${1:-}" == "--dictation-only" ]]; then
  suites=(CadenceTests/DictationCoordinatorTests.swift CadenceTests/TextInsertionCapabilityTests.swift CadenceTests/ShortcutFeedbackTests.swift)
  shift
else
  suites=(
    CadenceTests/MeetingFollowUpTests.swift
    CadenceTests/ScribeDraftRefinementPolicyTests.swift
    CadenceTests/DictationCoordinatorTests.swift
    CadenceTests/TextInsertionCapabilityTests.swift
    CadenceTests/ShortcutFeedbackTests.swift
    CadenceTests/ScribeContextServiceTests.swift
    CadenceTests/ComposeSelectedTextContextTests.swift
    CadenceTests/ScribeCoordinatorTests.swift
    CadenceTests/ScribePersistentMemoryDomainStoreTests.swift
    CadenceTests/ScribePersistentMemoryStoreTests.swift
    CadenceTests/FixedOriginScribeProviderTests.swift
    CadenceTests/ScribeProviderConnectionManagerTests.swift
    CadenceTests/U5TestFixtures.swift
  )
fi
xcrun swiftc -parse-as-library -swift-version 5 \
  -I "$products" -F "$products/PackageFrameworks" -F "$testing_frameworks" \
  -load-plugin-library "$testing_plugin" \
  -Xcc "-fmodule-map-file=$generated_maps" \
  -Xlinker -rpath -Xlinker "$app_macos" \
  -Xlinker -rpath -Xlinker "$products/PackageFrameworks" \
  -Xlinker -rpath -Xlinker "$testing_frameworks" \
  tools/ComposeHeadless/main.swift \
  "${suites[@]}" \
  "$library" -o "$work/runner"
"$work/runner" "$@" 2>&1 | tee "$work/results.log"
grep -Eq 'Test run with [1-9][0-9]* tests? .*passed' "$work/results.log"
