#!/usr/bin/env bash
# Verify the complete signed object against the expected Developer ID team.
# A valid ad hoc, development or unrelated Developer ID signature is insufficient.
set -euo pipefail

if [[ $# != 3 || ! "$3" =~ ^[A-Z0-9]{10}$ ]]; then
  echo "Usage: verify_distribution_signature.sh app|image <path> <team-id>" >&2
  exit 2
fi
kind="$1"
object="$2"
team="$3"
if [[ -L "$object" ]]; then
  echo "Refusing a linked distribution artifact." >&2
  exit 1
fi
case "$kind" in
  app)
    [[ -d "$object" && "${object##*/}" == Cadence.app ]] || exit 1
    identifier="com.darshshah.Cadence"
    ;;
  image)
    [[ -f "$object" && -s "$object" && "$object" == *.dmg ]] || exit 1
    identifier="com.darshshah.Cadence.dmg"
    ;;
  *) exit 2 ;;
esac

# The intermediate and leaf extensions are the Developer ID Application
# branch of the designated requirement emitted by Apple's signing tools.
requirement="anchor apple generic and identifier \"$identifier\" and certificate 1[field.1.2.840.113635.100.6.2.6] exists and certificate leaf[field.1.2.840.113635.100.6.1.13] exists and certificate leaf[subject.OU] = \"$team\""
if [[ "$kind" == app ]]; then
  codesign --verify --deep --strict --all-architectures -R="$requirement" "$object"
else
  codesign --verify --strict --all-architectures -R="$requirement" "$object"
fi
