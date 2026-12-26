# Cadence rollback rehearsal

**Do not point the earlier build at upgraded data.** Its schema-1 meeting reader writes every note back during load. A successful decode can silently drop fields. An older History save can also drop a delivery warning and the point where typing stopped. Neither operation is safe on the upgraded originals.

This probe compares the source revision of the installed version, `aed7e29a`, with signed-candidate source `1cd237d7`. It runs only on two locally built Debug copies. No installed app, real meeting, microphone, login item, account, Keychain or user preferences domain is used. The app UI never opens.

## Reproduce on an Apple silicon Mac

Use two clean local checkouts at the exact revisions in [rehearse.py](rehearse.py). Build each in its own DerivedData directory from its committed project and package lockfile. In each checkout choose a different empty path for `DERIVED` and run the following command.

```sh
xcodebuild build -project Cadence.xcodeproj -scheme Cadence -configuration Debug \
  -destination 'platform=macOS,arch=arm64' -derivedDataPath "$DERIVED" \
  CODE_SIGNING_ALLOWED=NO ONLY_ACTIVE_ARCH=YES COMPILER_INDEX_STORE_ENABLE=NO \
  CADENCE_SOURCE_COMMIT="$(git rev-parse HEAD)"
```

The candidate can also use the signed Debug build from its UI build-for-testing step. Use only trusted local builds. The driver checks their bundle IDs and revision stamps, copies the apps into a temporary directory, and compiles a matching reader for each. Each helper checks the path of the library it loaded using [Apple’s dynamic loader interface](https://developer.apple.com/library/archive/documentation/System/Conceptual/ManPages_iPhoneOS/man3/dyld.3.html). Run the driver from this checkout with the preceding and candidate DerivedData paths in that order.

```sh
python3 -B tools/StorageRollbackProbe/rehearse.py "$EARLIER_DERIVED" "$CANDIDATE_DERIVED"
```

## Interpret the result

The earlier writer creates a one-second silent recording, a note with a retained live draft, raw and composed History entries, and formal writing preferences. The candidate adds citation windows, a recording-gap marker and a partial-delivery warning with a Unicode suffix. Each client checks the feature overrides in disposable defaults. The probe compares file digests, restores each complete bundle and its corresponding snapshot, then removes its own working directory.

- `isolated_restore=PASS` requires both restored versions to read their corresponding snapshots with identical data bytes.
- `direct_read=FAIL` or `direct_resave=FAIL` means the older client lost information on a separate disposable copy. Exit 2 blocks this downgrade, even if the separate restores passed. Exit 1 means the probe could not establish the result.
- An exit of 0 would cover the tested fixture only. There is no conclusion about real secrets, account state, startup migration, the installed app, permissions or a full device restore.

For a rollback, first disable the affected feature in the compatible build. Preserve the app and its matching data together before any version change. Keep later drafts and recordings separately. If a previous build is necessary, use it only with its own verified pre-upgrade snapshot in isolation. If that snapshot does not exist, stop and retain the compatible build. Never reset the preferences domain or Keychain to make a downgrade work.

## Low disk, interruption and corruption

Use a testable Debug build whose Info.plist embeds the full source commit. Run this on macOS from the repository root.

```sh
python3 -B tools/StorageRollbackProbe/faults.py "$DERIVED_DATA" "$SOURCE_COMMIT"
```

The driver builds a temporary client against the specified Debug library and checks its loaded path. It mounts a new 64 MiB HFS+ disk image without opening Finder. Both the client and driver refuse an oversized volume. The padding file stays on a different device from the temporary parent and has an independent 64 MiB cap. The command uses disposable notes and synthetic text. Never point the client at a person's library.

1. A disposable writer exits with status 77 between protecting a completed first save and moving it into place. A new process must restore it exactly once.
2. With less than 768 KiB free, two 2 MiB writes must fail specifically for lack of space. Both previously committed notes must retain their exact digests. No incomplete note may become available for recovery.
3. After freeing the padding, both writes must reopen correctly. Deleting one note must preserve the other.
4. A truncated note must survive byte-for-byte in quarantine. A schema-0 note must migrate, a future schema must stay untouched and both results must hold across another load.

The driver detaches the image and removes its private working directory. It stops on a detach failure and never forces an eject. This isolates filesystem failure behavior. It does not model interruption of the entire computer or APFS hardware failure.

## Abrupt exit after accepted audio

Use a local Debug build with a full source revision in its Info.plist. The test compiles a test-only client against its library. The installed application remains closed. The client accepts only a new marked fixture under the private temporary directory. Audio comes from deterministic sample values and never opens a device.

```sh
python3 -B tools/StorageRollbackProbe/interrupted_recording.py "$DERIVED" "$FULL_REVISION"
```

For each of three lengths, a writer keeps the recorder alive and calls `_exit(77)` immediately after the last acknowledged append. A separate process recovers the saved note. It checks every sample, the failed-finalization state, ownership and a second reload. The driver checks that exactly one CAF exists and that recovery preserves its digest. Any writer status other than 77, mismatch, timeout or unobserved length fails the run. This tests abrupt process exit on a live filesystem. It does not simulate an unpowered disk or the interval before a callback reaches the recorder.
