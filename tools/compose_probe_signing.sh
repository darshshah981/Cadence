#!/bin/bash
# Sourced by the isolated desktop probes. Default runs need no development
# identity. Opt-in runs use the same certificate as the built Debug app, even
# when the login keychain has more than one Apple Development identity.
case "${CADENCE_PROBE_DEVELOPMENT_SIGNING:-0}" in
  0) probe_build_settings=(CODE_SIGNING_ALLOWED=NO) ;;
  1)
    probe_build_settings=(CODE_SIGNING_ALLOWED=YES CODE_SIGNING_REQUIRED=YES CODE_SIGN_IDENTITY="Apple Development")
    if [[ -z "$(git status --porcelain)" ]]; then
      probe_build_settings+=("CADENCE_SOURCE_COMMIT=$(git rev-parse HEAD)")
    fi
    ;;
  *) echo 'CADENCE_PROBE_DEVELOPMENT_SIGNING must be 0 or 1.' >&2; exit 2 ;;
esac

sign_compose_probe_artifacts() (
  if [[ "${CADENCE_PROBE_DEVELOPMENT_SIGNING:-0}" != 1 ]]; then return 0; fi
  local app="$1" certificates identity target
  shift
  [[ "$app" == */"Cadence Debug.app" && -d "$app" && ! -L "$app" ]] || exit 2
  /usr/bin/codesign --verify --deep --strict "$app"
  /usr/bin/codesign --display --verbose=4 "$app" 2>&1 | grep '^Authority=Apple Development:' >/dev/null
  certificates="$(mktemp -d "${TMPDIR:-/tmp}/cadence-probe-certificate.XXXXXX")"
  trap '/usr/bin/find "$certificates" -maxdepth 1 -type f -name "leaf*" -delete; rmdir "$certificates"' EXIT
  /usr/bin/codesign --display --extract-certificates="$certificates/leaf" "$app" 2>/dev/null
  identity="$(/usr/bin/openssl x509 -inform DER -in "$certificates/leaf0" -noout -fingerprint -sha1 |
    awk -F= '{ gsub(/:/, "", $2); print $2 }')"
  [[ "$identity" =~ ^[0-9A-Fa-f]{40}$ ]] || exit 1
  for target in "$@"; do
    [[ -e "$target" && ! -L "$target" ]] || exit 2
    /usr/bin/codesign --force --timestamp=none --sign "$identity" "$target"
    /usr/bin/codesign --verify --deep --strict "$target"
    /usr/bin/codesign --display --extract-certificates="$certificates/leafPeer" "$target" 2>/dev/null
    cmp -s "$certificates/leaf0" "$certificates/leafPeer0" || exit 1
    rm -f "$certificates"/leafPeer[0-9]*
  done
  printf 'Verified Apple Development certificate on the Debug app and %d probe artifacts.\n' "$#"
)
