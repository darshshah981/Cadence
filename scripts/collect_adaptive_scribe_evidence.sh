#!/usr/bin/env bash
set -euo pipefail

ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
MODE="collect"
TEAM_ID="${TEAM_ID:-P3MT7UXJ5N}"
EXPECTED_COMMIT=""
DMG_PATH="$ROOT_DIR/Build/Release/Cadence.dmg"
OUTPUT_DIR="$ROOT_DIR/Build/AdaptiveScribeEvidence"
EVIDENCE_ARTIFACTS=()

usage() {
  cat >&2 <<EOF
Usage:
  scripts/collect_adaptive_scribe_evidence.sh --check
  scripts/collect_adaptive_scribe_evidence.sh [--verify] --commit <sha> [--dmg <path>] [--output <dir>] [--artifact <label>=<path>]...

Collection is release-only. It refuses a dirty tree, a commit mismatch, a missing
Release DMG, or a Debug-labelled artifact. --check validates the collector and
versioned synthetic corpus without claiming release evidence. Use --verify
to recheck an existing snapshot against the same inputs without rewriting it.
EOF
}

while [[ $# -gt 0 ]]; do
  case "$1" in
    --check)
      MODE="check"
      shift
      ;;
    --verify)
      MODE="verify"
      shift
      ;;
    --commit)
      EXPECTED_COMMIT="${2:-}"
      shift 2
      ;;
    --dmg)
      DMG_PATH="${2:-}"
      shift 2
      ;;
    --output)
      OUTPUT_DIR="${2:-}"
      shift 2
      ;;
    --artifact)
      ARTIFACT="${2:-}"
      LABEL="${ARTIFACT%%=*}"
      PATH_VALUE="${ARTIFACT#*=}"
      if [[ "$ARTIFACT" != *=* || ! "$LABEL" =~ ^[A-Za-z0-9._-]+$ || -z "$PATH_VALUE" ]]; then
        echo "--artifact must use a safe label=path value." >&2
        exit 2
      fi
      EVIDENCE_ARTIFACTS+=("$LABEL=$PATH_VALUE")
      shift 2
      ;;
    -h|--help)
      usage
      exit 0
      ;;
    *)
      echo "Unknown argument: $1" >&2
      usage
      exit 2
      ;;
  esac
done

CORPUS="$ROOT_DIR/CadenceTests/Fixtures/AdaptiveScribe/quality-corpus.json"
CORPUS_MANIFEST="$ROOT_DIR/CadenceTests/Fixtures/AdaptiveScribe/manifest.json"
python3 -m json.tool "$CORPUS" >/dev/null
python3 -m json.tool "$CORPUS_MANIFEST" >/dev/null

if [[ "$MODE" == "check" ]]; then
  bash -n "$ROOT_DIR/scripts/verify_scribe_privacy_canaries.sh"
  bash -n "$ROOT_DIR/scripts/collect_adaptive_scribe_evidence.sh"
  bash -n "$ROOT_DIR/scripts/verify_live_scribe_providers.sh"
  bash -n "$ROOT_DIR/scripts/verify_scribe_real_apps.sh"
  bash -n "$ROOT_DIR/scripts/package_release.sh"
  bash -n "$ROOT_DIR/scripts/verify_release_identity.sh"
  bash -n "$ROOT_DIR/scripts/verify_distribution_signature.sh"
  PYTHONPATH="$ROOT_DIR/scripts" python3 -B -c 'import cadence_evidence_snapshot'
  # A disposable bundle exercises the read-only check. No signing,
  # installation, app launch, mounted image or credential is involved.
  python3 - "$ROOT_DIR/scripts/verify_release_identity.sh" <<'PYTHON'
import pathlib, plistlib, subprocess, sys, tempfile

with tempfile.TemporaryDirectory() as work:
    app = pathlib.Path(work) / "Cadence.app"
    binary = app / "Contents/MacOS/Cadence"
    binary.parent.mkdir(parents=True)
    binary.touch(mode=0o700)
    plist = app / "Contents/Info.plist"
    expected = "a" * 40
    metadata = dict(CFBundleDisplayName="Cadence", CFBundleIdentifier="com.darshshah.Cadence",
                    CFBundleExecutable="Cadence", CFBundlePackageType="APPL")
    for commit in (None, "unknown", "b" * 40, expected):
        if commit is not None:
            metadata["CadenceSourceCommit"] = commit
        original = plistlib.dumps(metadata, fmt=plistlib.FMT_BINARY)
        plist.write_bytes(original)
        result = subprocess.run([sys.argv[1], str(app), expected], capture_output=True, text=True)
        if plist.read_bytes() != original or result.returncode != (0 if commit == expected else 1):
            raise SystemExit("Release identity check changed its input or misclassified the fixture")
        if commit == expected and result.stdout.strip() != expected:
            raise SystemExit("Release identity check did not return the verified commit")
    for payload, acceptable in ((b"\0--enable-scribe\0", True), (b"\0--scribe-fixture\0", False)):
        binary.write_bytes(payload)
        result = subprocess.run([sys.argv[1], str(app), expected], capture_output=True, text=True)
        if (result.returncode == 0) != acceptable or binary.read_bytes() != payload or plist.read_bytes() != original:
            raise SystemExit("Release fixture hook check misclassified or modified the executable")
PYTHON
  "$ROOT_DIR/scripts/verify_live_scribe_providers.sh" --check
  "$ROOT_DIR/scripts/verify_scribe_real_apps.sh" --check
  echo "Adaptive Scribe evidence tooling check passed. No release gate was marked complete."
  exit 0
fi

if [[ -z "$EXPECTED_COMMIT" ]]; then
  echo "--commit is required for evidence collection." >&2
  exit 2
fi

cd "$ROOT_DIR"
CURRENT_COMMIT="$(git rev-parse HEAD)"
EXPECTED_FULL="$(git rev-parse --verify --end-of-options "$EXPECTED_COMMIT^{commit}")"
if [[ "$CURRENT_COMMIT" != "$EXPECTED_FULL" ]]; then
  echo "Commit mismatch: HEAD=$CURRENT_COMMIT expected=$EXPECTED_FULL" >&2
  exit 1
fi
SOURCE_STATUS="$(git status --porcelain --untracked-files=all --ignore-submodules=none)"
if [[ -n "$SOURCE_STATUS" ]]; then
  echo "Refusing evidence collection from a dirty worktree." >&2
  exit 1
fi
if [[ ! -f "$DMG_PATH" || -L "$DMG_PATH" || ! -s "$DMG_PATH" ]]; then
  echo "Release DMG not found: $DMG_PATH" >&2
  exit 1
fi
if [[ "$(basename "$DMG_PATH")" != "Cadence.dmg" ]]; then
  echo "Refusing a noncanonical or Debug-labelled DMG: $DMG_PATH" >&2
  exit 1
fi
DMG_SHA="$(shasum -a 256 < "$DMG_PATH" | awk '{print $1}')"
"$ROOT_DIR/scripts/verify_distribution_signature.sh" image "$DMG_PATH" "$TEAM_ID"
xcrun stapler validate "$DMG_PATH"
spctl -a -vv -t open --context context:primary-signature "$DMG_PATH"
if ! hdiutil verify "$DMG_PATH" >/dev/null; then
  echo "Refusing an invalid DMG: $DMG_PATH" >&2
  exit 1
fi

MOUNT_DIR="$(mktemp -d "${TMPDIR:-/tmp}/cadence-evidence.XXXXXX")"
cleanup_mount() {
  hdiutil detach "$MOUNT_DIR" >/dev/null 2>&1 || true
  rmdir "$MOUNT_DIR" 2>/dev/null || true
}
trap cleanup_mount EXIT
if ! hdiutil attach "$DMG_PATH" -readonly -nobrowse -mountpoint "$MOUNT_DIR" >/dev/null; then
  echo "Could not mount release DMG for identity verification." >&2
  exit 1
fi
APP_PATH="$MOUNT_DIR/Cadence.app"
EMBEDDED_COMMIT="$("$ROOT_DIR/scripts/verify_release_identity.sh" "$APP_PATH" "$CURRENT_COMMIT")"
"$ROOT_DIR/scripts/verify_distribution_signature.sh" app "$APP_PATH" "$TEAM_ID"
spctl -a -vv -t execute "$APP_PATH"
APP_SHA="$(shasum -a 256 < "$APP_PATH/Contents/MacOS/Cadence" | awk '{print $1}')"
INFO_SHA="$(shasum -a 256 < "$APP_PATH/Contents/Info.plist" | awk '{print $1}')"
hdiutil detach "$MOUNT_DIR" >/dev/null
rmdir "$MOUNT_DIR"
trap - EXIT

CORPUS_SHA="$(shasum -a 256 < "$CORPUS" | awk '{print $1}')"
GENERATED_AT="$(date -u +%Y-%m-%dT%H:%M:00Z)"
if [[ "$MODE" == collect ]]; then
  mkdir -p "$OUTPUT_DIR"
fi
[[ -d "$OUTPUT_DIR" && ! -L "$OUTPUT_DIR" ]] || { echo "Invalid evidence output." >&2; exit 1; }
MANIFEST_PATH="$OUTPUT_DIR/manifest.json"
# macOS ships Bash 3.2. An unset array under nounset must expand to no words.
python3 -B - "$MODE" "$MANIFEST_PATH" "$CURRENT_COMMIT" "$DMG_PATH" "$DMG_SHA" \
  "$CORPUS" "$CORPUS_SHA" "$GENERATED_AT" "$EMBEDDED_COMMIT" "$APP_SHA" "$INFO_SHA" "$TEAM_ID" \
  ${EVIDENCE_ARTIFACTS[@]+"${EVIDENCE_ARTIFACTS[@]}"} <<'PY'
import subprocess
import sys

sys.path.insert(0, "scripts")
from cadence_evidence_snapshot import digest_file, require, seal

(mode, path, commit, dmg, dmg_sha, corpus, corpus_sha, generated_at, embedded_commit,
 app_sha, info_sha, team_id, *specs) = sys.argv[1:]
manifest = {
    "schemaVersion": 2,
    "generatedAtMinuteUTC": generated_at,
    "commit": commit,
    "embeddedSourceCommit": embedded_commit,
    "releaseDMGSHA256": dmg_sha,
    "qualityCorpusSHA256": corpus_sha,
    "schemaRevision": "2",
    "corpusRevision": "2",
    "policyRevision": "2026-07-12",
    "gateRevision": "1",
    "signedCodeIdentity": {"teamID": team_id, "executableSHA256": app_sha, "infoPlistSHA256": info_sha},
    "sourceReviewDates": {
        "deepSeekWireProfile": "2026-07-10",
        "deepSeekPrivacyPolicy": "2026-07-10",
        "openAIDirectPrivacyPolicy": "2026-07-12",
        "openRouterPrivacyPolicy": "2026-07-12",
        "claudeRecognitionContract": "2026-07-10",
    },
    "artifactKind": "Release",
    "gates": {
        "deterministicPRGates": "NOT_RECORDED",
        "signedCandidateGate": "NOT_RUN",
        "liveOpenAIDirectGate": "NOT_RUN",
        "liveOpenRouterGate": "NOT_RUN",
        "liveDeepSeekGate": "NOT_RUN",
        "realAppGate": "NOT_RUN",
        "accessibilityGate": "NOT_RUN",
        "privacyGate": "NOT_RUN",
        "fiveWorkdayDogfoodGate": "NOT_RUN",
    },
    "finalDecision": "NOT_RUN",
}

def scan(paths):
    subprocess.run(["scripts/verify_scribe_privacy_canaries.sh", *paths], check=True)


def validate():
    require(digest_file(dmg)[0] == dmg_sha, "Disk image changed during verification.")
    require(digest_file(corpus)[0] == corpus_sha, "Quality corpus changed during verification.")
    head = subprocess.check_output(["git", "rev-parse", "HEAD"], text=True).strip()
    status = subprocess.check_output(["git", "status", "--porcelain", "--untracked-files=all",
                                      "--ignore-submodules=none"])
    require(head == commit == embedded_commit and not status, "Source changed during collection.")


try:
    digest = seal(path, manifest, specs, verify=mode == "verify", scan=scan, validate=validate)
except (OSError, subprocess.CalledProcessError) as error:
    raise SystemExit("Unable to seal or verify evidence. No release gate has been passed.") from None
print("Manifest SHA-256:", digest)
PY
if [[ "$MODE" == verify ]]; then
  echo "Verified unchanged manifest, source, image, app and evidence."
else
  echo "Created write-once manifest: $MANIFEST_PATH"
fi
echo "All live, signed, accessibility, real-app, privacy, and dogfood gates remain NOT_RUN."
