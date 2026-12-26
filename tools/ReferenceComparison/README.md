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

## Trial protocol

The primary endpoint here is a component measurement. It starts immediately before the speech engine finalizes an already-buffered clip. It ends when a private AppKit text view has consumed the resulting Unicode events and its exact UTF-8 bytes have been checked against the cleaned transcript. The previous build emits one scalar at a time. The candidate takes the bounded delivery path for a conventional editable text role. The receiver sees only key events, checks matching key-down and key-up payloads and checks each continuation boundary. It never posts to a real keyboard stream. A normalized comparison against the scripted words is a separate outcome.

Use one fresh worker per build. Deny outgoing IP connections, deny access to the original model store, stage only the frozen assets in separate homes, and verify the loaded library path and PCM hashes. Record model preparation and the first ordinary completion separately. Prime the other two clips once. Measure the two resident workers sequentially. Each of 50 shuffled blocks contains the three clips in both orders. That gives 100 pairs per clip and 50 first turns for each build on each clip. Keep every failure, refusal and mismatch. Report successful durations by clip as median and nearest-rank p95. Estimate 95% percentile intervals for both and for paired changes by resampling whole blocks 5,000 times with a fixed seed. Interpret them as variation on these three recordings only.

Capture process CPU, peak physical footprint, attributed energy and disk counters. Keep a 15-second idle interval on either side of the warm series. No network meter or system-wide power meter is involved. No live microphone, key press, screen frame, field discovery, clipboard, History write, real frontmost target or human correction is included. This does not certify an end-to-end latency or reliability target. A setup pilot uses only two pairs per clip and one-second idle windows. It must stay out of measured results.

```zsh
bash "$tool/build.sh" "$root" "$root/workers"
python3 -B "$tool/measure.py" "$root" "$root/environment.json" "$root/workers" "$root/pilot" --pilot
python3 -B "$tool/measure.py" "$root" "$root/environment.json" "$root/workers" "$root/study"
```

The runner requires an isolated root under `/private/tmp` on APFS. The clip generator uses the installed Samantha voice at 155 words per minute and writes mono 16 kHz signed 16-bit PCM to scratch. No playback is requested.

## Reading results

Run `python3 -B "$tool/summarize.py" "$root/study" "$root/report"` after the workers exit. A pilot, missing seal, changed input, missing row, reordered pair, skipped control or shortened idle interval stops the report. The two files in the new directory contain no speech or transcript. Keep the raw study private. Recomputing the summaries from that study is deterministic.

See [timing and resource observations](../../docs/cadence-speech-comparison.md), [all warm timings](../../docs/evidence/speech-b58474b6-timings.csv) and the [aggregate results](../../docs/evidence/speech-b58474b6-summary.json).

## Release through independent editor readback

`release.py` is a separate measurement for one testable arm64 Debug product. It requires the existing Base English model and tokenizer, the matching voice and a new output directory. The default preflight synthesizes the three pinned clips, checks their exact digests and recognizes them without opening an editor. The child has an isolated home and no outbound IP access.

```sh
python3 -B tools/ReferenceComparison/release.py "$CADENCE_INTEGRATION_DERIVED_DATA" \
  "$PWD/Build/CadenceEvidence/readback-preflight"
```

Only in an approved foreground session with no TextEdit process open, a quiet desktop and Accessibility access, use a **new** output directory and append both `--measure --allow-desktop-focus`. This opens a disposable local document and types synthetic text. It will abandon a run if ownership or content changes. Do not run it alongside another foreground check. An interrupted document is deliberately left for inspection. Never discard a window on the basis of its title.

There are three separate local recognition trials, a wait for the optimized engine, three editor priming entries and 100 seeded blocks of three clips. The driver delivers buffered PCM in a compressed schedule. The real coordinator receives a release callback and the real insertion service posts Unicode events to TextEdit. The clock stops after a separate Accessibility read of the entire exact UTF-8 document and target verification. Every insert shares the same growing document. No microphone, physical key timing, general clipboard, active model rewrite or human correction is measured. The short and long results stay separate.

`plan.json` records the input hashes. `results.ndjson` is appended after each attempt. A successful `summary.json` requires all 303 editor readbacks and verified cleanup. Keep aborts and missed deadlines. For diagnosis, `score(records, allow_incomplete_cleanup=True)` accepts only a final settle or cleanup refusal after every readback, retaining the terminal record and `closedByRunner: false`. The 95% intervals resample the same block indices for each clip 5,000 times. Document growth can create time trends, so read the quarter medians too.

The foreground check declines launch if a system prompt or another accessory owns focus. After a cold launch it accepts only TextEdit's verified process, one window and the exact fixture URL. It can ask the app to activate once after one second of continuous inactivity while the previous regular app still owns focus. An intervening owner, physical input, ambiguous document or timeout ends the run before delivery. The offline preflight exercises none of these foreground transitions.

## Human comparisons

These are two separate, exposed studies. A participant and an observer are needed. No timing, trust or acceptance row is inferred from model output or from a successful editor event. Use consented participants, disposable local destinations and a separate private directory per participant. No real message is sent. Set the exact candidate source revision first.

```sh
candidate="$(git rev-parse HEAD)"
python3 -B tools/ReferenceComparison/human.py prepare dictation "$candidate" "$PWD/Build/human-dictation"
python3 -B tools/ReferenceComparison/human.py prepare editing "$candidate" "$PWD/Build/human-editing"
```

Save each printed digest before starting. The plan binds the candidate, source file, reference word counts, random seed and order. The two rounds give every task both arms. The first arm is balanced within each family where its size permits. Keep the same device, local model, destination, user, settings and prompt across each pair. Warm each app with a separate practice task. Switch only on the planned boundary. Read from the synthetic source identified by the row's case ID. Do not show the example answer. Keep identifying and device details outside the score sheet.

- **Dictation.** The 24 [quality tasks](../../CadenceTests/Fixtures/AdaptiveScribe/quality-corpus.json) pair the reference build at `1a60cbe4` with the candidate. Speak the same script, preserve the requested meaning and verify the final text in the disposable destination. Start the observer's clock at the physical trigger. Stop when the participant judges the delivered text ready to use, including review, repairs, retries and any necessary recovery.
- **Editing.** Use the eight [reviewed drafts](../../CadenceTests/Fixtures/AdaptiveScribe/refinement-following.json) on the same candidate. Restore the exact initial draft for each attempt. Show the requested change and start the clock. In the manual arm edit the text directly. In the versions arm use voice revision and the available comparison, restore and undo controls. Allow any manual fixes needed to reach a usable draft. Stop after the participant verifies the final text. Count corrective edits beyond the requested transformation. Record trust immediately after each attempt.

Fill only the supplied cells in `observations.csv`. Keep an attempt even when it fails. Use `usable`, `failed` or `abandoned`. Measure total elapsed, review and recovery in whole milliseconds. Review and recovery are disjoint parts of total elapsed time. For incomplete tasks stop at failure or abandonment and record the time already spent. Before starting, agree how to count edits. One contiguous fix of one error counts once, regardless of keystrokes. Assign each fix once to recognition, drafting or delivery. Record retries separately, trust from 1 (would not rely on it) to 5 (would rely on it), and any critical meaning, privacy or destination failure as 1. A critical outcome cannot be usable. Do not enter message content, participant names or observations in free text.

```sh
python3 -B tools/ReferenceComparison/human.py score "$PWD/Build/human-dictation" "$DICTATION_PLAN_SHA256"
python3 -B tools/ReferenceComparison/human.py score "$PWD/Build/human-editing" "$EDITING_PLAN_SHA256"
```

The scorer rejects missing or duplicated attempts, changed task IDs and reordered rows. Each arm uses the same denominator of whitespace-separated words in the intended source speech or original draft. Corrections on unsuccessful tasks count. Unfinished attempts rank beyond every completed time, so failing quickly cannot improve time to usable text. A median reaching an unfinished rank is undefined. The report also gives the completed-only median and the total time spent. Losing a usable pair or introducing critical errors prevents a positive target result. A zero baseline correction count cannot support a reduction ratio.

Report both arms, errors, attempts and missing outcomes. Review the editing time, correction burden, trust and safety together before deciding whether version controls help. Small, repeated synthetic studies cannot establish general quality. New participants need separate schedules. A changed candidate needs a new plan.
