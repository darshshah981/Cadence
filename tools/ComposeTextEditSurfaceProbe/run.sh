#!/bin/bash
# Current-source TextEdit identity and insertion proof using a synthetic file.
set -euo pipefail

case "${1:-}" in
  --check) [[ $# -eq 1 ]] || exit 2 ;;
  --run|--words|--guarded|--windows|--focus|--preview|--workflow|--workflow-voice|--workflow-refine|--workflow-timeout)
    if [[ $# -ne 2 || "${2:-}" != "--allow-desktop-focus" ]]; then
      echo 'Stopped before build. This opens synthetic TextEdit documents, takes focus and sends keystrokes. Use --check for a background build. Only add --allow-desktop-focus with explicit permission for this run.' >&2
      exit 2
    fi
    ;;
  *) echo 'Usage: run.sh --check | (--run|--words|--guarded|--windows|--focus|--preview|--workflow|--workflow-voice|--workflow-refine|--workflow-timeout) --allow-desktop-focus' >&2; exit 2 ;;
esac
mode="$1"
root="$(cd "$(dirname "$0")/../.." && pwd)"
cd "$root"
source "$root/tools/compose_probe_signing.sh"
evidence="$root/Build/ComposeRoadmap/U17-textedit-surface"
derived="${CADENCE_INTEGRATION_DERIVED_DATA:-$root/.derived-data-contracts}"
products="$derived/Build/Products/Debug"
library="$products/Cadence Debug.app/Contents/MacOS/Cadence Debug.debug.dylib"
binary="$evidence/compose-textedit-probe"
mkdir -p "$evidence"

xcodegen generate > "$evidence/xcodegen.log" 2>&1
xcodebuild build -project Cadence.xcodeproj -scheme Cadence -configuration Debug \
  -destination 'platform=macOS' -derivedDataPath "$derived" "${probe_build_settings[@]}" \
  > "$evidence/build.log" 2>&1
xcrun swiftc -parse-as-library -swift-version 5 \
  -I "$products" -F "$products/PackageFrameworks" \
  -Xcc "-fmodule-map-file=$derived/Build/Intermediates.noindex/GeneratedModuleMaps/yyjson.modulemap" \
  -Xlinker -rpath -Xlinker "$products/Cadence Debug.app/Contents/MacOS" \
  -Xlinker -rpath -Xlinker "$products/PackageFrameworks" \
  tools/ComposeTextEditSurfaceProbe/main.swift tools/ComposeTextEditSurfaceProbe/Workflow.swift \
  tools/ComposeTextEditSurfaceProbe/WindowPressure.swift \
  "$library" -o "$binary"
sign_compose_probe_artifacts "$products/Cadence Debug.app" "$binary"

if [[ "$mode" == "--check" ]]; then
  echo 'TextEdit production-service probe compiled; no app launched.'
  exit 0
fi

fixture_dir="$(mktemp -d /tmp/cadence-compose-textedit.XXXXXX)"
# TextEdit can reopen recently closed documents across new processes. Retire
# only this successful invocation's two known document paths. On failure keep the
# files available for diagnosis or for an editor that could not be closed.
retire_successful_fixture() {
  local status=$?
  if [[ "$status" -ne 0 ]]; then return "$status"; fi
python3 -B - "$fixture_dir" "$mode" <<'PYTHON'
from pathlib import Path
import os, re, sys
folder = Path(sys.argv[1])
if (folder.parent != Path("/tmp") or not re.fullmatch(r"cadence-compose-textedit\.[A-Za-z0-9]{6}", folder.name)
        or folder.is_symlink() or folder.stat().st_uid != os.getuid()
        or folder.stat().st_mode & 0o777 != 0o700):
    raise SystemExit("Unexpected document fixture directory")
folder = folder.resolve()
original, sibling = folder / "Synthetic.txt", folder / "Second" / "Synthetic.txt"
header = b"SYNTHETIC TextEdit document for Cadence insertion verification.\n"
if sys.argv[2] == "--preview":
    header += "First café 🪴. Review renderItems and pending_id. Keep this note.\n".encode()
for item in (original, sibling):
    if item.is_symlink() or item.resolve() != item or item.stat().st_uid != os.getuid():
        raise SystemExit("Unexpected document fixture identity")
if (not original.read_bytes().startswith(header) or sibling.read_bytes() != header
        or (sys.argv[2] == "--preview" and original.read_bytes() != header)):
    raise SystemExit("Preserved changed fixture after readback")
original.unlink()
sibling.unlink()
PYTHON
}
trap retire_successful_fixture EXIT
run_dir="$(mktemp -d "$evidence/run.XXXXXX")"
report_path="$run_dir/report.json"
printf '%s\n' 'SYNTHETIC TextEdit document for Cadence insertion verification.' \
  > "$fixture_dir/Synthetic.txt"
mkdir "$fixture_dir/Second"
if [[ "$mode" == "--preview" ]]; then
  printf '%s\n' 'First café 🪴. Review renderItems and pending_id. Keep this note.' >> "$fixture_dir/Synthetic.txt"
fi
cp "$fixture_dir/Synthetic.txt" "$fixture_dir/Second/Synthetic.txt"
if [[ "$mode" == "--preview" ]]; then
  CADENCE_ALLOW_TEXTEDIT_FOCUS=1 "$binary" "$fixture_dir/Synthetic.txt" --preview | tee "$run_dir/preview.log"
  grep -Fxq 'status=passed selection=true nearby=true filename=true code=true app=true drift_refused=true revoked=true unchanged=true' "$run_dir/preview.log"
  "$root/scripts/verify_scribe_privacy_canaries.sh" "$run_dir"
  exit 0
fi
if [[ "$mode" == "--focus" ]]; then
  CADENCE_ALLOW_TEXTEDIT_FOCUS=1 "$binary" "$fixture_dir/Synthetic.txt" --focus | tee "$run_dir/focus.log"
  grep -Fxq 'status=passed owned_windows=2 review_focus=true relaunch_isolated=true' "$run_dir/focus.log"
  "$root/scripts/verify_scribe_privacy_canaries.sh" "$run_dir"
  exit 0
fi
if [[ "$mode" == "--windows" ]]; then
  CADENCE_ALLOW_TEXTEDIT_FOCUS=1 "$binary" "$fixture_dir/Synthetic.txt" --windows | tee "$run_dir/windows.log"
  grep -Fxq 'status=passed owned_windows=17 overflow_refused=true relaunch_isolated=true' "$run_dir/windows.log"
  "$root/scripts/verify_scribe_privacy_canaries.sh" "$run_dir"
  exit 0
fi
if [[ "$mode" == --workflow* ]]; then
  route="${mode#--workflow-}"
  if [[ "$mode" == "--workflow" ]]; then route=menu; fi
  CADENCE_ALLOW_TEXTEDIT_FOCUS=1 python3 -B tools/ComposeTextEditSurfaceProbe/workflow.py \
    "$binary" "$fixture_dir" "$route" | tee "$run_dir/workflow.log"
  grep -Fxq "status=passed processes=3 route=$route" "$run_dir/workflow.log"
  "$root/scripts/verify_scribe_privacy_canaries.sh" "$run_dir"
  exit 0
fi
if [[ "$mode" == "--guarded" ]]; then
  CADENCE_ALLOW_TEXTEDIT_FOCUS=1 "$binary" "$fixture_dir/Synthetic.txt" --guarded | tee "$run_dir/guarded.log"
  grep -Fxq 'status=passed prefix_utf16=16 replacement_prefix_utf16=16 replay_refused=true unsent_exact=true unicode_exact=true caret=true sibling_unchanged=true' "$run_dir/guarded.log"
  "$root/scripts/verify_scribe_privacy_canaries.sh" "$run_dir"
  exit 0
fi
if [[ "$mode" == "--words" ]]; then
  model="$HOME/Library/Application Support/Cadence/WhisperKit/models/argmaxinc/whisperkit-coreml/openai_whisper-base.en"
  [[ -d "$model/TextDecoder.mlmodelc" ]] || { echo "Install Base English in Cadence first." >&2; exit 2; }
  say -o "$fixture_dir/speech.wav" --data-format=LEI16@16000 \
    "Please schedule the project review for Thursday afternoon. Actually, make that Friday morning."
  python3 - "$fixture_dir" <<'PYTHON'
from pathlib import Path
import sys, wave
root = Path(sys.argv[1])
with wave.open(str(root / "speech.wav")) as audio:
    assert audio.getnchannels() == 1 and audio.getsampwidth() == 2 and audio.getframerate() == 16000
    (root / "speech.pcm").write_bytes(audio.readframes(audio.getnframes()))
PYTHON
  # Restrict only this child, leaving the Mac and other apps connected.
  CADENCE_ALLOW_TEXTEDIT_FOCUS=1 /usr/bin/sandbox-exec -p '(version 1)(allow default)(deny network-outbound (remote ip "*:*"))' \
    "$binary" "$fixture_dir/Synthetic.txt" --words | tee "$run_dir/words.log"
  grep -Fxq 'status=passed transcription=true provider_calls=0 automatic_insertion=false exact_readback=true sibling_unchanged=true' "$run_dir/words.log"
  "$root/scripts/verify_scribe_privacy_canaries.sh" "$run_dir"
  exit 0
fi
set +e
probe_output="$(CADENCE_ALLOW_TEXTEDIT_FOCUS=1 "$binary" "$fixture_dir/Synthetic.txt" 2>/dev/null)"
probe_status=$?
set -e

python3 - "$report_path" "$probe_output" "$probe_status" \
  "$library" "$binary" "${CADENCE_PROBE_DEVELOPMENT_SIGNING:-0}" <<'PY'
import hashlib
import json
from pathlib import Path
import subprocess
import sys

report_path, output, exit_status, library, binary, signing = sys.argv[1:]
success = output == "status=passed identity=true insertion=true exact_readback=true selection=true exact_replacement=true recovery=true dictionary_capture=true" and exit_status == "0"
allowed_failures = {
    "guardedStop", "blockedDesktop", "accessibilityDenied", "invalidFixture", "wrongApplication",
    "noFocusedEditor", "cannotSetCaret", "identityRejected", "insertionRejected",
    "selectedCaptureRejected", "selectedReplacementRejected",
    "firstBinding", "secondBinding", "returnBinding", "missingFact",
    "noFocusedTarget", "unsupportedSelection", "targetChanged", "selectionChanged",
    "captureCleared", "insertionUnconfirmed", "platform", "documentSwitch", "heldDraft", "wrongDocument", "recoveryFailed",
    "insertionReadbackMismatch", "replacementReadbackMismatch", "replacementCaretMismatch",
}
fields = dict(part.split("=", 1) for part in output.split() if "=" in part)
observed_failure = fields.get("reason", "") if fields.get("status") == "failed" else ""
failure = observed_failure if observed_failure in allowed_failures else "unknown"
status = "passed" if success else "blocked_desktop" if failure == "blockedDesktop" else "failed"
readback = fields.get("readback", "none")
if readback not in {"none", "complete", "changedAfterSettle", "unchanged", "partialPrefix", "extraSuffix", "differentText", "missingAXValue"}:
    readback = "unknown"
def bounded_offset(key):
    value = fields.get(key, "")
    return int(value) if value.isascii() and value.isdigit() and len(value) <= 5 and int(value) <= 32768 else None
stage = fields.get("stage")
if stage not in {"launch", "insertion", "replacement"}:
    stage = None
def sha(path):
    return hashlib.sha256(Path(path).read_bytes()).hexdigest()
def command(*args):
    return subprocess.check_output(args, text=True).strip()
report = {
    "schemaVersion": 1,
    "syntheticOnly": True,
    "verifiedDevelopmentSignature": signing == "1",
    "status": status,
    "failureReason": "none" if success else failure,
    "readbackDiagnostic": readback,
    "stageAtFailure": None if success else stage,
    "postedUTF16": bounded_offset("posted"),
    "observedPrefixUTF16": bounded_offset("observed"),
    "identityVerified": success,
    "dictionarySelectionVerified": success,
    "scopedRecoveryVerified": success,
    "exactInsertionObserved": success,
    "selectedTextVerified": success,
    "exactReplacementObserved": success,
    "macOSVersion": command("sw_vers", "-productVersion"),
    "textEditVersion": command("plutil", "-extract", "CFBundleShortVersionString", "raw", "-o", "-", "/System/Applications/TextEdit.app/Contents/Info.plist"),
    "textEditBuild": command("plutil", "-extract", "CFBundleVersion", "raw", "-o", "-", "/System/Applications/TextEdit.app/Contents/Info.plist"),
    "gitHead": command("git", "rev-parse", "HEAD"),
    "workingTreeDirty": bool(command("git", "status", "--porcelain")),
    "adapterSourceSHA256": sha("Cadence/Services/ScribeTextEditDocumentIdentityAdapter.swift"),
    "probeSourceSHA256": sha("tools/ComposeTextEditSurfaceProbe/main.swift"),
    "workflowSourceSHA256": sha("tools/ComposeTextEditSurfaceProbe/Workflow.swift"),
    "windowProbeSourceSHA256": sha("tools/ComposeTextEditSurfaceProbe/WindowPressure.swift"),
    "cadenceDebugLibrarySHA256": sha(library),
    "probeExecutableSHA256": sha(binary),
    "limitations": [
        "Development probe linked to the Debug module. Release acceptance remains separate.",
        "Two synthetic documents, an ephemeral key and a fixed draft. No microphone or writing model.",
    ],
}
Path(report_path).write_text(json.dumps(report, indent=2, sort_keys=True) + "\n")
print(f"TextEdit synthetic identity/insertion: {report['status']} ({report['failureReason']})")
PY

"$root/scripts/verify_scribe_privacy_canaries.sh" "$evidence"
echo "Evidence: $report_path"
# The signed probe status and its complete expected output were checked
# together when writing the report. Do not maintain a second success string.
python3 -B - "$report_path" <<'PY'
import json, pathlib, sys
sys.exit(0 if json.loads(pathlib.Path(sys.argv[1]).read_text())["status"] == "passed" else 1)
PY
