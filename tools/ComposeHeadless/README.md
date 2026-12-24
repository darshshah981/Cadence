# Compose service tests without desktop interaction

Use this runner while the Mac is in use. It links Swift Testing to the Debug library and compiles an explicit list of service suites. Editors, event delivery, speech and providers use test doubles. No hosted app, editor windows, microphone, clipboard writes or real keystrokes are needed. Keep UI and real editor suites out of this list.

From a generated Cadence checkout on macOS with Xcode, run

```sh
export CADENCE_INTEGRATION_DERIVED_DATA="$PWD/.derived-data-contracts"
nice -n 15 xcodebuild build -jobs 2 -project Cadence.xcodeproj -scheme Cadence \
  -configuration Debug -destination 'platform=macOS' \
  -derivedDataPath "$CADENCE_INTEGRATION_DERIVED_DATA" CODE_SIGNING_ALLOWED=NO
nice -n 15 bash tools/ComposeHeadless/run.sh --no-parallel
```

Use the same checkout and derived data for both steps. The script rejects missing libraries, newer Swift sources, test failures and empty runs. A timestamp check alone cannot detect all branch or build-setting changes. Rebuild after switching branches. The entry point uses Xcode's Swift Testing package runner and may need updating when Xcode changes.

## What the replacement tests establish

A reproduced failure left three of five expected UTF-16 units in the simulated editor. The old coordinator discarded the reviewed draft. With the change, an opted-in TextEdit selection rewrite waits for a collapsed caret at the expected end, checking authorization on each observation. An uncertain result preserves the draft for copying and prevents automatic or manual reposting. The check reads range metadata only. It cannot detect a different string of identical length. Ordinary dictation and unsupported apps gain no new read access.

A real TextEdit trial previously returned only a prefix once and succeeded on retry. The updated desktop probe compares the caret signal against independent exact synthetic text readback. It requires a dedicated interactive session and explicit permission to take focus. It has only been type-checked since the recovery change. Earlier native and web integration checks passed 13 of 18 cases in the most recent run, with two harness interventions, one value mismatch, an unexpected foreground app and a changed host identity. Those failures remain unresolved.

If the caret check causes spurious recovery, revert the commit adding this check and its probe together. Keep the separate foreground checks. No persistent format changes or data migrations are involved.
