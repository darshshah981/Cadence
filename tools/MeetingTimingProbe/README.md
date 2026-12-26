# Meeting quote timing on synthetic speech

With a current Cadence Debug build and the cached Base English model, set
`CADENCE_INTEGRATION_DERIVED_DATA` to the build directory as described in
[the background test guide](../ComposeHeadless/README.md). Run once with

```sh
nice -n 18 bash tools/MeetingTimingProbe/run.sh
```

The script renders eight English sentences to temporary files with the
macOS Samantha voice. It creates a 16 kHz mono CAF using the production
recorder, transcribes through the meeting final pass, saves and reloads
the note in memory, and checks both the printed citation and the exact
frame range available to the player. It does not start playback, open a
window, read personal recordings, or use a microphone. Outbound IP traffic
is denied for the probe process. The script removes its temporary directory
after completion.

## Measured result

On macOS 26.6.2, Apple silicon, unsigned Debug build, WhisperKit 0.18.0,
Base English, one generated recording yielded three windows. All eight
anchor words appeared in a unique passage. All eight cited ranges and
playback frame selections covered the corresponding generated speech,
including the first and last samples above the amplitude threshold of 0.01.

| Generated speech in seconds, rounded out | Cited seconds, rounded out | Covered |
| --- | --- | --- |
| 4–7, 13–16, 22–25 | 3–28 | 3 of 3 |
| 31–34, 40–43 | 27–46 | 2 of 2 |
| 49–52, 58–61, 67–71 | 45–71 | 3 of 3 |

With only the full block available, all eight citations would span 71
seconds. The median displayed range across the eight passages was 25
seconds. The final replay took 1,601 ms in this single run. The duration
includes model setup and transcription. This is a coverage check on one
synthetic fixture. The anchors share three windows and are correlated.
No latency distribution, human listening result or claim about noisy
multi-speaker speech follows from this observation.

The check fails on a missing or ambiguous anchor, an uncovered phrase,
or a median range at least half the recording duration. It does not grade
the rest of the transcript. A separate, explicitly supervised test is still
needed for audible playback and output-device changes.

## Long-note search

Run `CADENCE_INTEGRATION_DERIVED_DATA=/path/to/DerivedData bash tools/MeetingTimingProbe/run.sh --search` against a current Debug library. This arm uses no recording, speech model, real note or editor. It builds 1,500 synthetic note lines and a final three-line conditional decision. Nine passes check exact source lines and the selected segment for subject, amount and date queries. The timer reports collection, each query and Markdown formatting separately. The timings exclude view rendering and disk access. Compare like configurations on the same machine.

### Recording ownership

Run `bash tools/MeetingTimingProbe/run.sh --recovery` on macOS with a current Debug build. It uses only generated sample values in a private temporary directory. It denies access to that directory, creates conflicting claims and replacements, and exercises the real macOS Trash with one synthetic CAF. Restoration uses only the resulting URL supplied by Foundation. The probe never searches Trash or accesses a normal Cadence library. A failure to restore or to verify the bytes fails the check.

### Literal Markdown exports

Run `bash tools/MeetingTimingProbe/run.sh --markdown` with a current Debug build, Node.js and a local copy of Marked. If Node cannot resolve `marked` from this directory, set `CADENCE_MARKED_MODULE` to the installed ESM entry file. The check uses Foundation and Marked offline, inspects each result as data, tests a uniquely named pasteboard and times nine format-and-write operations for each long export. It never opens the rendered HTML, loads remote images or uses the general clipboard.

## Interrupted and full-volume capture

Set `CADENCE_INTEGRATION_DERIVED_DATA` to a current Debug build. On macOS, `bash tools/MeetingTimingProbe/durability.sh --run` writes generated 16 kHz samples and verifies each recording in a separate process. The first writer exits without closing the CAF. The second seals the take on interruption. The third fills a 32 MiB temporary HFS+ disk image mounted without a Finder window. Both shell and Swift verify a separate device before the capacity check. The writer enforces a maximum volume size, a bounded loop and a disposable marker.

Each reader discovers the unreferenced file, compares every acknowledged sample, checks the retained file identity through a fresh store and removes only the generated orphan. A failed append may have physically written part of the final block. Those frames must never inflate the acknowledged count or permit uninterrupted finalization. The wrapper detaches the image and removes its temporary directory. This covers process death and a full filesystem. Physical power loss and device route changes have separate checks.

## Playing only the cited portion

With the same Debug build setting, run `bash tools/MeetingTimingProbe/playback.sh --play-synthetic-tones` only when brief low-level speaker output is appropriate. The script requires the built-in output. It leaves volume and routing alone. It creates a four-second disposable recording and selects each of the two middle passages. Only the player's own mixer is inspected. There is no microphone or system-mix capture.

The probe checks tone identity in 20 ms render windows, bounds, replacement, manual stop, removal and loss of read access. It posts one configuration-change notification to the observed engine and then replays it after replacement. This covers callback handling. A hardware route change and a physical sleep cycle require separate observations.

## Two recorded voices, overlap and noise

Build Cadence Debug, cache Base English and its tokenizer in Cadence, and install
`ffmpeg`. Supply the Xcode derived data directory, the pinned
`argmax-oss-swift` checkout, and a new report path.

```sh
python3 -B tools/MeetingTimingProbe/mixed.py "$CADENCE_INTEGRATION_DERIVED_DATA" \
    "$PACKAGES/checkouts/argmax-oss-swift" /private/tmp/cadence-timing-report.json
```

This reads only the two hash-pinned WhisperKit test recordings and local
model files. It generates seven fixed excerpts in three sequences with
identical cuts. One leaves pauses, one overlaps four changes of voice by
1.25 seconds each and the last adds deterministic noise at 12 dB relative
to full-track RMS. The child uses a temporary model clone and a private
audio store, with outbound IP and access to real Cadence support data denied.
There is no microphone, playback, clipboard, app activation or model download.

The recorded reference spans the first through last sample of each whole
excerpt above the fixed threshold after scaling. A single matching passage
must contain that entire span in the player's exact range and its outward
rounded citation. Missing or repeated matches are unresolved. They remain
in the report even when other checks succeed. A zero exit means a coherent
measurement was collected. Inspect the individual coverage flags before
drawing conclusions. No transcript, clip or speaker identity is published.

The token choices are exposed development material. These spliced voices
exercise saved audio and passage lookup without measuring natural turn taking,
speaker identification or the time it takes a listener to find a phrase.
See the [paired results](../../docs/cadence-local-followup.md#narrower-meeting-citations)
for the three mixes and the repeat of the eight synthetic sentences.
