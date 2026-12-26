# Reproducing the local speech comparison

This is an arm64 Debug experiment. The private Developer ID release has different source and build settings. The comparison never installs or launches either copy of the application.

## Prepare the two products

Use a private directory on the Mac with the English base model and its tokenizer already installed. Set `repo` to a clean local Cadence checkout, `cached` to an existing SwiftPM package directory with the exact locked packages, and `root` to a fresh scratch directory. Each checkout and its DerivedData and package cache stay separate. This example uses zsh and the Xcode command line tools.

```zsh
set -euo pipefail
umask 077
baseline=1a60cbe43180fe105c84e932e1d430a5fb27d4d3
candidate=b58474b6e742e9d41a048123640eaf1740fe694b
for slot in baseline candidate; do
  pin=$baseline
  if [[ "$slot" = candidate ]]; then pin=$candidate; fi
  pair="$root/reference-$slot"
  mkdir "$pair"
  git clone --no-checkout "$repo" "$pair/Cadence"
  git -C "$pair/Cadence" checkout --detach "$pin"
  cp -cR "$cached" "$pair/packages"
  (
    cd "$pair/Cadence"
    common=(-project Cadence.xcodeproj -scheme Cadence -configuration Debug
      -destination "platform=macOS,arch=arm64" -derivedDataPath "$pair/derived"
      -clonedSourcePackagesDirPath "$pair/packages" -disableAutomaticPackageResolution
      -skipPackageUpdates -jobs 3 COMPILER_INDEX_STORE_ENABLE=NO
      CODE_SIGNING_ALLOWED=NO ONLY_ACTIVE_ARCH=YES CADENCE_SOURCE_COMMIT="$pin")
    xcodebuild build "${common[@]}"
    xcodebuild -showBuildSettings "${common[@]}" -json > "$pair/settings.json"
  )
done
tool="$repo/tools/ReferenceComparison"
python3 -B "$tool/freeze.py" "$root" "$candidate" "$root/environment.json"
python3 -B "$tool/freeze.py" "$root" "$candidate" "$root/environment.json" --verify
```

The first call creates a new record exclusively. The second reconstructs it and requires byte equality. A rebuild in a new directory can have different binary digests. Keep the original record and compare each replication against its own initial record.

The record binds the clean checkout and embedded commit, both binaries, selected build options, all installed package revisions and the lockfile. It records the OS, hardware class, Swift toolchain and default built-in audio routes without device identifiers. The asset digest covers the sorted triples of relative filename, byte length and SHA-256 encoded as compact ASCII JSON. The tokenizer inventory includes only the three JSON inputs. Download metadata is excluded.

The [original record](../../docs/evidence/reference-b58474b6.json) describes the reference condition. A default route check does not exercise a microphone or speaker. Run the verification again after measurements and discard a comparison if the environment changed.
