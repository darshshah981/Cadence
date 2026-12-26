#!/usr/bin/env bash
set -euo pipefail

ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
PROJECT_PATH="$ROOT_DIR/Cadence.xcodeproj"
SCHEME="${SCHEME:-Cadence}"
CONFIGURATION="${CONFIGURATION:-Release}"
TEAM_ID="${TEAM_ID:-P3MT7UXJ5N}"
NOTARY_PROFILE="${NOTARY_PROFILE:-cadence-notary}"
BUILD_DIR="${BUILD_DIR:-$ROOT_DIR/Build/Release}"
ARCHIVE_PATH="${ARCHIVE_PATH:-$BUILD_DIR/Cadence.xcarchive}"
EXPORT_PATH="${EXPORT_PATH:-$BUILD_DIR/Export}"
EXPORT_OPTIONS_PLIST="$BUILD_DIR/ExportOptions.plist"
DMG_STAGING_DIR="$BUILD_DIR/DMG"
FINAL_DMG="$BUILD_DIR/Cadence.dmg"
SKIP_NOTARIZATION=0
SENSITIVE_XCCONFIG=""

cleanup_sensitive_xcconfig() {
  if [[ -n "$SENSITIVE_XCCONFIG" && -f "$SENSITIVE_XCCONFIG" ]]; then
    rm -f "$SENSITIVE_XCCONFIG"
  fi
}

trap cleanup_sensitive_xcconfig EXIT

run_xcodebuild_redacted() {
  local status
  set +e
  xcodebuild "$@" 2>&1 | sed -E \
    -e 's/(GOOGLE_OAUTH_CLIENT_ID = ).*/\1[redacted]/' \
    -e 's/(GOOGLE_OAUTH_CLIENT_SECRET = ).*/\1[redacted]/'
  status="${PIPESTATUS[0]}"
  set -e
  return "$status"
}

load_optional_env_file() {
  local path="$1"
  if [[ -f "$path" ]]; then
    set -a
    # shellcheck source=/dev/null
    . "$path"
    set +a
  fi
}

load_optional_env_file "$HOME/.cadence/google-oauth.env"
load_optional_env_file "$ROOT_DIR/local/google-oauth.env"

GOOGLE_OAUTH_REDIRECT_SCHEME="${GOOGLE_OAUTH_REDIRECT_SCHEME:-com.darshshah.Cadence}"

usage() {
  cat <<EOF
Usage: scripts/package_release.sh [--skip-notarization]

Builds a Developer ID signed Cadence.app, creates a DMG, optionally submits it
to Apple for notarization, staples the notarization ticket, validates Gatekeeper
acceptance, and creates Build/Release/Cadence.dmg for distribution.
With --skip-notarization, the image remains in a private Candidate.* folder
under the name Cadence-pending.dmg. Never distribute that image.

This script packages the Release app only. It must never be used to distribute
Cadence Debug.app.

Before running with notarization enabled, store credentials once:
  xcrun notarytool store-credentials "$NOTARY_PROFILE" --team-id "$TEAM_ID"

Environment overrides:
  TEAM_ID=$TEAM_ID
  NOTARY_PROFILE=$NOTARY_PROFILE
  BUILD_DIR=$BUILD_DIR
EOF
}

while [[ $# -gt 0 ]]; do
  case "$1" in
    --skip-notarization)
      SKIP_NOTARIZATION=1
      shift
      ;;
    -h|--help)
      usage
      exit 0
      ;;
    *)
      echo "Unknown argument: $1" >&2
      usage >&2
      exit 2
      ;;
  esac
done

require_developer_id_certificate() {
  if [[ ! "$TEAM_ID" =~ ^[A-Z0-9]{10}$ ]]; then
    echo "Invalid release team identifier." >&2
    exit 1
  fi
  # Use the same valid identity for the app export and the disk image.
  # Match the team suffix as well as the certificate class. Don't log names.
  DEVELOPER_ID="$(security find-identity -p codesigning -v | awk -v team="$TEAM_ID" '
    /"Developer ID Application: / && index($0, "(" team ")\"") && length($2) == 40 && $2 ~ /^[0-9a-fA-F]+$/ {
      if (!found) { print $2; found = 1 }
    }')"
  if [[ -z "$DEVELOPER_ID" ]]; then
    cat >&2 <<EOF
Missing a valid Developer ID Application signing certificate for the configured team.

Create or install one in Xcode:
  Xcode > Settings > Accounts > Manage Certificates > + > Developer ID Application

Then rerun:
  scripts/package_release.sh
EOF
    exit 1
  fi
}

require_notary_profile() {
  if [[ "$SKIP_NOTARIZATION" == "1" ]]; then
    return
  fi

  if ! xcrun notarytool history --keychain-profile "$NOTARY_PROFILE" >/dev/null 2>&1; then
    cat >&2 <<EOF
Missing or invalid notarytool keychain profile: $NOTARY_PROFILE

Store credentials once:
  xcrun notarytool store-credentials "$NOTARY_PROFILE" --team-id "$TEAM_ID"

Then rerun:
  scripts/package_release.sh
EOF
    exit 1
  fi
}

if [[ "$CONFIGURATION" != Release ]]; then
  echo "Refusing to package a debug build or other non-Release configuration." >&2
  exit 1
fi

require_developer_id_certificate
require_notary_profile

if [[ -z "${GOOGLE_OAUTH_CLIENT_ID:-}" ]]; then
  cat >&2 <<EOF
Missing GOOGLE_OAUTH_CLIENT_ID for the Release build.

Create the ignored local/google-oauth.env or ~/.cadence/google-oauth.env, then
rerun so the packaged Cadence app retains Google sign-in.
EOF
  exit 1
fi

cd "$ROOT_DIR"
require_unchanged_source() {
  local status current
  status="$(git status --porcelain --untracked-files=all --ignore-submodules=none)" || return 1
  current="$(git rev-parse --verify HEAD)" || return 1
  if [[ -n "$status" || "$current" != "$CADENCE_SOURCE_COMMIT" ]]; then
    echo "Release source changed or contains uncommitted files. Packaging stopped." >&2
    exit 1
  fi
}

CADENCE_SOURCE_COMMIT="$(git rev-parse HEAD)"
if [[ -z "$CADENCE_SOURCE_COMMIT" || ${#CADENCE_SOURCE_COMMIT} -ne 40 ]]; then
  echo "Could not resolve a full source commit SHA for packaging." >&2
  exit 1
fi
require_unchanged_source
echo "Packaging clean source commit: $CADENCE_SOURCE_COMMIT"

# Never recursively erase a caller-supplied folder. Preserve previous
# standard outputs together and leave unrelated files in place.
mkdir -p "$BUILD_DIR"
outputs=("$ARCHIVE_PATH" "$EXPORT_PATH" "$EXPORT_OPTIONS_PLIST" "$DMG_STAGING_DIR" "$FINAL_DMG")
if [[ "$BUILD_DIR" != "$ROOT_DIR/Build/Release" || -L "$BUILD_DIR" || -L "$ROOT_DIR/Build" ||
      "$ARCHIVE_PATH" != "$BUILD_DIR/Cadence.xcarchive" || "$EXPORT_PATH" != "$BUILD_DIR/Export" ]]; then
  for output in "${outputs[@]}"; do
    if [[ -e "$output" || -L "$output" ]]; then
      echo "Choose unused custom output paths. Existing output preserved." >&2
      exit 1
    fi
  done
fi
previous=""
for output in "${outputs[@]}"; do
  if [[ -e "$output" || -L "$output" ]]; then
    if [[ -z "$previous" ]]; then
      previous="$(mktemp -d "$BUILD_DIR/Previous.XXXXXXXX")"
      echo "Preserving previous packaging outputs in $previous"
    fi
    mv "$output" "$previous/"
  fi
done
mkdir -p "$EXPORT_PATH"

SENSITIVE_XCCONFIG="$(mktemp "${TMPDIR:-/tmp}/cadence-release.XXXXXX")"
chmod 600 "$SENSITIVE_XCCONFIG"
{
  printf 'CADENCE_SOURCE_COMMIT = %s\n' "$CADENCE_SOURCE_COMMIT"
  printf 'GOOGLE_OAUTH_CLIENT_ID = %s\n' "$GOOGLE_OAUTH_CLIENT_ID"
  printf 'GOOGLE_OAUTH_CLIENT_SECRET = %s\n' "${GOOGLE_OAUTH_CLIENT_SECRET:-}"
  printf 'GOOGLE_OAUTH_REDIRECT_SCHEME = %s\n' "$GOOGLE_OAUTH_REDIRECT_SCHEME"
} > "$SENSITIVE_XCCONFIG"

cat > "$EXPORT_OPTIONS_PLIST" <<EOF
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "https://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
  <key>method</key>
  <string>developer-id</string>
  <key>signingStyle</key>
  <string>manual</string>
  <key>signingCertificate</key>
  <string>$DEVELOPER_ID</string>
  <key>teamID</key>
  <string>$TEAM_ID</string>
  <key>stripSwiftSymbols</key>
  <true/>
</dict>
</plist>
EOF

echo "Archiving $SCHEME ($CONFIGURATION)..."
run_xcodebuild_redacted archive \
  -project "$PROJECT_PATH" \
  -scheme "$SCHEME" \
  -configuration "$CONFIGURATION" \
  -destination "generic/platform=macOS" \
  -archivePath "$ARCHIVE_PATH" \
  -xcconfig "$SENSITIVE_XCCONFIG"

require_unchanged_source
# Check substitution before export. Never patch a signed bundle to match HEAD.
"$ROOT_DIR/scripts/verify_release_identity.sh" \
  "$ARCHIVE_PATH/Products/Applications/Cadence.app" "$CADENCE_SOURCE_COMMIT" >/dev/null

echo "Exporting Developer ID app..."
xcodebuild -exportArchive \
  -archivePath "$ARCHIVE_PATH" \
  -exportPath "$EXPORT_PATH" \
  -exportOptionsPlist "$EXPORT_OPTIONS_PLIST"

APP_PATH="$EXPORT_PATH/Cadence.app"
"$ROOT_DIR/scripts/verify_release_identity.sh" "$APP_PATH" "$CADENCE_SOURCE_COMMIT" >/dev/null
EMBEDDED_GOOGLE_OAUTH_CLIENT_ID="$(
  /usr/libexec/PlistBuddy -c 'Print :CadenceGoogleOAuthClientID' "$APP_PATH/Contents/Info.plist" 2>/dev/null || true
)"

if [[ -z "$EMBEDDED_GOOGLE_OAUTH_CLIENT_ID" ]]; then
  echo "Exported Release app is missing CadenceGoogleOAuthClientID." >&2
  exit 1
fi

echo "Verifying code signature..."
"$ROOT_DIR/scripts/verify_distribution_signature.sh" app "$APP_PATH" "$TEAM_ID"

require_unchanged_source
mkdir "$DMG_STAGING_DIR"
ditto "$APP_PATH" "$DMG_STAGING_DIR/Cadence.app"
ln -s /Applications "$DMG_STAGING_DIR/Applications"

# The evidence collector and release operator both use Cadence.dmg.
# Keep that path absent until all release gates have accepted this image.
CANDIDATE_DIR="$(mktemp -d "$BUILD_DIR/Candidate.XXXXXXXX")"
CANDIDATE_DMG="$CANDIDATE_DIR/Cadence-pending.dmg"
echo "Creating candidate DMG at $CANDIDATE_DMG"
hdiutil create \
  -volname "Cadence" \
  -srcfolder "$DMG_STAGING_DIR" \
  -format UDZO \
  "$CANDIDATE_DMG"

require_unchanged_source
echo "Signing candidate disk image..."
codesign --sign "$DEVELOPER_ID" --timestamp --identifier com.darshshah.Cadence.dmg "$CANDIDATE_DMG"
"$ROOT_DIR/scripts/verify_distribution_signature.sh" image "$CANDIDATE_DMG" "$TEAM_ID"
require_unchanged_source
if [[ "$SKIP_NOTARIZATION" == "1" ]]; then
  echo "Local inspection only. This image is not approved for distribution."
  OUTPUT_DMG="$CANDIDATE_DMG"
else
  echo "Submitting to Apple notarization service..."
  # A completed request can report Invalid or In Progress even if the
  # client exited successfully. Require a terminal acceptance and its ID.
  receipt="$(xcrun notarytool submit "$CANDIDATE_DMG" \
    --keychain-profile "$NOTARY_PROFILE" \
    --wait --output-format json)"
  status="$(printf '%s\n' "$receipt" | /usr/bin/plutil -extract status raw -expect string -o - -)"
  submission="$(printf '%s\n' "$receipt" | /usr/bin/plutil -extract id raw -expect string -o - -)"
  if [[ "$status" != Accepted || ! "$submission" =~ ^[[:xdigit:]]{8}-[[:xdigit:]]{4}-[[:xdigit:]]{4}-[[:xdigit:]]{4}-[[:xdigit:]]{12}$ ]]; then
    echo "No accepted notarization receipt. Candidate retained at $CANDIDATE_DMG" >&2
    exit 1
  fi
  echo "Accepted notarization submission $submission"

  echo "Stapling notarization ticket..."
  xcrun stapler staple "$CANDIDATE_DMG"
  if [[ ! -f "$CANDIDATE_DMG" || -L "$CANDIDATE_DMG" || ! -s "$CANDIDATE_DMG" ]]; then
    echo "Invalid stapled image. No release produced." >&2
    exit 1
  fi
  stapled_digest="$(shasum -a 256 < "$CANDIDATE_DMG" | awk '{print $1}')"
  xcrun stapler validate "$CANDIDATE_DMG"

  echo "Validating Gatekeeper acceptance..."
  "$ROOT_DIR/scripts/verify_distribution_signature.sh" image "$CANDIDATE_DMG" "$TEAM_ID"
  spctl -a -vv -t open --context context:primary-signature "$CANDIDATE_DMG"
  require_unchanged_source
  # link(2) accepts an exact, absent destination. It cannot move the
  # candidate into a racing directory, follow a symlink or overwrite a file.
  python3 - "$CANDIDATE_DMG" "$FINAL_DMG" "$stapled_digest" <<'PY'
import hashlib
import os
import stat
import sys

candidate, destination, expected = sys.argv[1:]
try:
    with open(candidate, "rb", opener=lambda path, flags: os.open(path, flags | os.O_NOFOLLOW | os.O_NONBLOCK)) as image:
        original = os.fstat(image.fileno())
        if not stat.S_ISREG(original.st_mode) or original.st_size == 0:
            raise SystemExit("Invalid candidate. No release produced.")
        digest = hashlib.sha256()
        for block in iter(lambda: image.read(1024 * 1024), b""):
            digest.update(block)
        if digest.hexdigest() != expected or not os.path.samestat(original, os.lstat(candidate)):
            raise SystemExit("Image changed during validation. No release produced.")
        os.link(candidate, destination, follow_symlinks=False)
    os.unlink(candidate)
except OSError as error:
    raise SystemExit(f"Cannot promote accepted image ({error.strerror}). Inspect {candidate}.")
PY
  rmdir "$CANDIDATE_DIR" || true
  OUTPUT_DMG="$FINAL_DMG"
fi

echo "Source commit: $CADENCE_SOURCE_COMMIT"
shasum -a 256 "$OUTPUT_DMG"
echo "Done:"
echo "  App: $APP_PATH"
echo "  DMG: $OUTPUT_DMG"
