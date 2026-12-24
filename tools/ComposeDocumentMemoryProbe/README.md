# Local document memory comparison

Build the current Debug module from the repository root on a Mac with Xcode.
Use a separate DerivedData directory so an old binary cannot supply the result.

```sh
export CADENCE_INTEGRATION_DERIVED_DATA="$(mktemp -d /tmp/cadence-memory-build.XXXXXX)"
xcodebuild build -project Cadence.xcodeproj -scheme Cadence -configuration Debug \
  -destination 'platform=macOS' -derivedDataPath "$CADENCE_INTEGRATION_DERIVED_DATA" \
  CODE_SIGNING_ALLOWED=NO
bash tools/ComposeDocumentMemoryProbe/run.sh
bash tools/ComposeDocumentMemoryProbe/run.sh --generate
```

The first command after the build warms each path once, alternates order over
100 paired rounds, checks identical compiler output and prints median and p95
milliseconds. It times request compilation only. It excludes document lookup,
encrypted reads, microphone, transcription, model inference, UI and insertion.

The optional generation step uses Apple Intelligence on the Mac. It prints
two synthetic drafts and individual inference times. It exercises the actual
provider and direct-draft checks, with a fixed synthetic fact supplied to the
compiler. Both requests must be generated. A nonzero exit signals an error or
a missed sample check. Read the output for meaning, completeness and tone.
A one-word response can contain the correct day and still be a poor update.
This exposed sample cannot establish general writing quality.

For the store and action path, run the ScribeCoordinatorTests and
ScribeConversationActionScopeTests suites. For physical editor behavior, use
[the TextEdit probe](../ComposeTextEditSurfaceProbe/README.md). Neither
substitutes for the signed-app verification below.

## Signed-app verification

Use a disposable macOS account and synthetic files. Record the exact build,
signing identity, permissions, OS and Apple Intelligence availability. Leave
the installed daily-use app alone.

1. Create two saved TextEdit files named Update.txt in different folders.
   Enable only the saved-memory preview, confirm local retention for TextEdit,
   and separately allow local draft use. Choose Apple Intelligence.
2. In A say “Cadence, remember for later that the client is Nila and the pilot
   is tentative.” Confirm the exact proposal. Request the short update from
   the [development prompt](../../docs/research/wispr-flow/README.md).
   Inspect the source. Check that only Friday remains and no launch is promised.
3. Say “Shorter.” Undo and compare bytes. Insert once into A and inspect both
   files and history. In a second run, switch to B during generation. Confirm
   neither document changes without a deliberate insertion. Try a new request
   in B. It must have no source from A. Say “Cadence, recover my draft” in B
   and verify that no draft or facts appear. Within two minutes, return to A,
   repeat the recovery command and check the original draft and provenance.
   Shorten it, undo, insert once, then check that recovery cannot repeat.
4. Return to A and correct the full fact using “Cadence, correct saved memory
   the client is Nila and the pilot is tentative should be the client is Neela
   and the pilot is tentative.” Confirm, quit, reopen and inspect. Forget the
   saved facts for A, confirm, reopen and inspect again.
5. Repeat with a duplicate, renamed file, Save As, unsaved window, switched
   selection, disabled local use and revoked Accessibility. Record uncertainty
   and failures separately. No guessed identity, clipboard overwrite, automatic
   send, or second paste after an uncertain result is acceptable.

## Observed development run

On macOS 26.6.2 arm64 with Xcode 27.3, the exposed example initially returned
the speaker’s correction and writing instruction verbatim without context. With
the fact, it added an unsupported follow-up promise and a placeholder signature.
After the correction checks and signature handling, one Apple Intelligence run
produced the following reviewed text with the fact.

> Hi Nila,
>
> I wanted to give you an update on the pilot. It is tentatively scheduled for Friday.

The no-fact control produced only “Friday.” It avoided leaking the client and
project, but was too terse to be useful. Generation took 11.60 seconds without
the fact and 7.71 seconds with it. These single samples ran in fixed order and
cannot establish a speedup. Warm compilation alone measured 0.491 ms median
and 0.619 ms p95 without the fact, and 0.197 ms median and 0.273 ms p95 with
the fact. The paths have different parsing work. These measurements say nothing
about microphone-to-insertion latency.
