# Dictation during pauses

With a warm local WhisperKit model, enable **Transcribe during pauses** in Settings. For Large v3 Turbo, choose **During pauses → Show previews**. Dictate “Please schedule the project review for Thursday afternoon.” Pause for a second, then release. Repeat and say “Actually, make that Friday morning” before releasing. The final transcription must retain the correction. Disable the switch or choose **Wait until I finish** to restore one pass at release.

## Large v3 Turbo and Base English

The **During pauses** menu for Turbo offers **Wait until I finish**, **Prepare quietly** and **Show previews**. With Trim silence on, the last two options let both shortcuts start local work during a pause in the first 30 seconds. Only **Show previews** can show unfinished words. With **Prepare quietly**, longer turns can also make up to six early predictions on complete WhisperKit windows. Up to two of those can refresh sections after a change in gain. The final pass still splits the entire recording and accepts only byte-identical window inputs. A changed ending or a failed early prediction receives normal final recognition. No provider request starts from an early prediction.

[Turbo.swift](Turbo.swift) compares warmed recognition with **Accurate** decoding on three paths. Base uses the installed Base English setup. Stock Turbo uses the original model, disables recognition hints and waits for release. Tuned Turbo uses the installed Turbo setup, recognition hints and quiet preparation. The `ready` lines report which optional caches loaded. Set `CADENCE_REQUIRE_TILED_TURBO=1` to fail the comparison if the tuned encoder did not load. Dictation and Compose alternate by clip and share the prepared model within each path. A change of model identity stops the run. The probe reads no app preferences or history, uses no microphone or clipboard, opens no editor and denies outbound network connections during inference.

Download the original `test-clean.tar.gz` and `test-other.tar.gz` from [OpenSLR 12](https://www.openslr.org/12/). Use Python 3.11 or later, FFmpeg, a current Debug build and both local models. The [preparer](prepare-turbo.py) checks both archives by SHA-256 before decoding excerpts. The caller supplies the archives. The script removes its temporary PCM and reference files on exit.

```sh
export CADENCE_INTEGRATION_DERIVED_DATA=/path/to/DerivedData
bash tools/DictationPauseProbe/turbo.sh --run direct development /path/to/test-clean.tar.gz /path/to/test-other.tar.gz
bash tools/DictationPauseProbe/turbo.sh --run replay holdout /path/to/test-clean.tar.gz /path/to/test-other.tar.gz
bash tools/DictationPauseProbe/turbo.sh --run long development /path/to/test-clean.tar.gz /path/to/test-other.tar.gz
bash tools/DictationPauseProbe/turbo.sh --run stream fresh /path/to/test-clean.tar.gz /path/to/test-other.tar.gz
```

**Direct** delivers the full clip immediately. **Replay** paces the original last 1.8 seconds in 20 ms callbacks with no extra silence or delay after the final sample. **Stream** paces every sample in 20 ms callbacks, including mid-sentence pauses. All three measure from release to the final local transcript. Warmup, text formatting, insertion and Compose writing time are excluded. First-time Core ML preparation can take several minutes. The first clip warms both routes before scoring. The probe reports word edits, first-word errors, empty results, byte differences, medians and 95th percentiles. It also records the median time saved on matched clips and how many became faster or had more or fewer word errors. A higher edit count on any clip, or a higher first-word error or empty count in any group, fails the comparison. Punctuation changes can still affect byte equality.

**Long** joins whole public clips into four longer instructions. Both paths use the same tuned model and identical samples. The waiting control receives the audio in one batch. Quiet preparation gets the first 29 seconds in one batch and the remainder in paced 20 ms callbacks. The comparison requires identical final UTF-8 text, at least one observed window reuse, and no reuse by the waiting control. The `refreshes` count shows how often earlier work was repeated when the volume adjustment changed. A late change in normalization can still rule out reuse on a particular turn.

**Data credit.** Vassil Panayotov, Guoguo Chen, Daniel Povey and Sanjeev Khudanpur, *LibriSpeech*, [CC BY 4.0](https://creativecommons.org/licenses/by/4.0/). The probe selects utterances by stable hashes in four word-count bands, converts the FLAC recordings to mono 16 kHz floating-point PCM, and normalizes case and punctuation for scoring. The development group contains 93 clips from 24 speakers. The holdout contains 190 clips from the other 49. The `fresh` group contains 24 additional utterances from 24 of those 49 speakers. It takes the second eligible utterance in a rotating word-count band for each speaker, with no repeated clips from either earlier group. Read English speech cannot establish accuracy for a particular voice, microphone or environment.

### Optional Turbo encoder on Apple silicon

The [local builder](turbo-encoder.py) splits the 1,500 query rows in each of the 32 attention layers into batches. Each row still attends to all 1,500 keys and values. The encoder runs in eight consecutive groups of four layers so it can stop an obsolete prediction between groups. A finished turn always runs all eight. The groups share the installed encoder weights via links and preserve the original weight offsets. The decoder, tokenizer and other model files still load from the original folder. Cadence never invokes the builder. On the first warmup, Core ML may need several minutes to specialize the graph. The installed original remains available during that time.

Use the exact WhisperKit download and a disposable Python 3.11 environment with coremltools 9.0. The builder checks both the input and the resulting graph against pinned hashes. Compiler versions can change these files. A mismatch stops preparation. No existing cache is overwritten.

```sh
scratch="$(mktemp -d)"
python3.11 -m venv "$scratch/env"
"$scratch/env/bin/python" -m pip install coremltools==9.0
"$scratch/env/bin/python" -I tools/DictationPauseProbe/turbo-encoder.py --stage "$scratch/candidate"
```

Use `--install` in place of `--stage "$scratch/candidate"` to create the cache for the next warmup. To revert, move only `Optimizations/large-v3-turbo-q256-s8-v1` out of the Cadence WhisperKit folder and restart Cadence. Cached graphs are optional. The app checks the downloaded encoder, the local graph, the shared weight file and every link in the background. If verification or loading fails, it uses the original Turbo model.

## Public AI-Terms comparison

The optional [public speech probe](PublicTerms.swift) compares **Built-in vocabulary** off and on using the same prepared Base English model. Add `--turbo` immediately after `--run` to compare Large v3 Turbo on alternating Dictation and Compose turns. Both routes must borrow the exact same prepared model for the entire run. It calls the production speech engine and prose formatter with a fresh configuration. It alternates the order and reports case-sensitive whole-term matches, capped at the reference count in each clip, before and after formatting. It never opens the microphone or an editor, reads saved dictation, calls a writing provider or prints a transcript.

The input is Ronan McGovern's [AI-Terms public split, Trelis Research (2026)](https://huggingface.co/datasets/Trelis/ai-terms-public), used under [CC BY 4.0](https://creativecommons.org/licenses/by/4.0/). One speaker reads twelve AI-news passages containing 64 annotated mentions. The probe decodes them to mono 16 kHz PCM in a private temporary folder. This local exact-match measure differs from the benchmark's character error metric. It gives no estimate of accuracy across accents.

Start with a recent Debug build and the installed Base English model. The wrapper requires Python 3.11 or later with PyArrow, plus FFmpeg. It accepts only the published file at the pinned revision. The initial package and dataset downloads require a connection. The speech comparison itself runs with outbound IP connections denied.

```sh
scratch="$(mktemp -d)"
python3.11 -m venv "$scratch/env"
"$scratch/env/bin/python" -m pip install pyarrow
curl --fail --location --output "$scratch/test.parquet" \
  'https://huggingface.co/datasets/Trelis/ai-terms-public/resolve/915efc056342fe4566e07b88b909b17acb9bb479/data/test-00000-of-00001.parquet'
PATH="$scratch/env/bin:$PATH" CADENCE_INTEGRATION_DERIVED_DATA=/path/to/DerivedData \
  bash tools/DictationPauseProbe/public-terms.sh --run "$scratch/test.parquet"
```

For an Apple Development signed app, also set `CADENCE_PROBE_DEVELOPMENT_SIGNING=1`. The two settings must use the same model identity. An empty dictionary, unsupported input, missing model or incomplete warmup fails the run. Discard the scratch environment and public download when finished. Do not use private recordings as replacements.

### Optional company and product names

For a broader check, the same command accepts two additional files from [Earnings25](https://huggingface.co/datasets/florencejiang/earnings25). The two shards have many references to technology brands. The selection is intentionally enriched for those names. Scores cannot be generalized to ordinary dictation or to the entire benchmark.

```sh
base='https://huggingface.co/datasets/florencejiang/earnings25/resolve/b4864bf8f0cd1e3b153e502d45bb29cd46993f21/full'
curl --fail --location --output "$scratch/earnings6.parquet" "$base/test-00006-of-00024.parquet"
curl --fail --location --output "$scratch/earnings19.parquet" "$base/test-00019-of-00024.parquet"
PATH="$scratch/env/bin:$PATH" CADENCE_INTEGRATION_DERIVED_DATA=/path/to/DerivedData \
  bash tools/DictationPauseProbe/public-terms.sh --run "$scratch/test.parquet" \
  "$scratch/earnings6.parquet" "$scratch/earnings19.parquet"
```

The downloads total about 812 MiB for the two additional files. [Fixture preparation](prepare-public-terms.py) verifies the file hashes, groups adjacent same-speaker phrases into short excerpts and adds 175 ms of audio at each available edge. It selects complete phrases using a fixed inventory of 95 brand, product and related technical spellings. The 669 resulting excerpts contain 820 reference mentions. Neither the reference labels nor the name inventory used for scoring are passed to the recognizer. The count uses the longest non-overlapping match from each clip’s labels, so a single “Apple Watch” cannot also satisfy a separate “Apple” label in the same clip. The audio stays in the temporary folder. Each run removes its decoded files when it exits.

Credit goes to Denglin Jiang, Haoran Zhou, Anshul Wadhawan, Brendan Fahy, Vinay Ramesh, David Weisberg, Dmitriy Derkachevskiy, Helen Sheehan, Srivas Prasad and Michele Franceschini, Bloomberg, [Earnings25, Interspeech 2026](https://arxiv.org/abs/2607.23813). The [original dataset](https://doi.org/10.5281/zenodo.18762167) includes transcript annotations and metadata under [CC BY 4.0](https://creativecommons.org/licenses/by/4.0/) and audio of publicly disclosed corporate calls. This repository contains the extraction procedure and aggregate results only.


## Optional Base English decoder cache

On Apple silicon, Cadence keeps the selected Base English audio encoder and mel transform at their original precision. The CPU computes the mel transform. Core ML can use the Neural Engine for the encoder and the decoder. The original local model can handle recordings while the optimized pipeline warms up. The app adopts the new pipeline when idle. Dictation and Compose share the prepared model when their selections match, with one prediction at a time and separate recording state.

The developer tool [compact-base.py](compact-base.py) creates a local representation of the original decoder using [Core ML per-channel symmetric INT8 weight quantization](https://apple.github.io/coremltools/docs-guides/source/opt-quantization-api.html). It touches only weight tensors meeting the 16,384-element threshold. It needs Xcode command-line tools, Python 3.11, the supported Base English download and a compatible version of the Apple compiler. Use a disposable environment.

```sh
scratch="$(mktemp -d)"
python3.11 -m venv "$scratch/tools"
"$scratch/tools/bin/python" -m pip install 'coremltools==9.0' 'numpy<2.4'
"$scratch/tools/bin/python" -I tools/DictationPauseProbe/compact-base.py --stage "$scratch/candidate"
```

Staging creates an isolated folder outside the live store. Inspect and compare the candidate before enabling it. To opt in locally, run

```sh
"$scratch/tools/bin/python" -I tools/DictationPauseProbe/compact-base.py --install
```

The installed cache lives in `~/Library/Application Support/Cadence/WhisperKit/Optimizations/base.en-int8-v1`. Neither mode overwrites a previous destination. The producer and loader check the original decoder and generated model program and weights against pinned fingerprints. Compiler output may vary across systems. If the fingerprints differ, stop and requalify that combination before changing pins. Cadence retains the installed model when the optional cache is missing, stale, inconsistent or cannot load. It never downloads a replacement as part of acceleration.

The optimized pipeline references about 89.6 MiB of weight files, compared with 138.9 MiB in the original. Retaining the original for startup and rollback adds about 50 MiB on disk for the cache, plus any system-managed Core ML compilation data. These figures do not measure resident memory. To revert, quit Cadence, move just the optional cache folder outside the model store and reopen Cadence. Keep the original download and tokenizer in place.


## Reproduce the engine comparison

Build the Debug app with testability enabled and install Base English through Cadence. From the repository root on macOS, run

```sh
CADENCE_INTEGRATION_DERIVED_DATA=/path/to/DerivedData bash tools/DictationPauseProbe/run.sh 100
```

The probe synthesizes both phrases with macOS speech, adds half a second of silence, then appends either 100 ms of silence or the correction. It alternates execution order and excludes one warm-up pair per case. It fails on different cleaned transcripts, missing “Friday” or an unexpected reuse count. It calls the production engine directly, waits for the optional pass to finish before simulated release and bypasses the microphone, pause detector, HUD, postprocessing and insertion.

## Observed on Apple silicon, Debug, Base English

Each row covers 100 measured runs. Times are milliseconds. Total starts before any optional pass and ends when the transcript returns. It measures elapsed work in this harness, excluding model setup and real speaking time.

| Tail | During pauses | Release median | Release p95 | Total p95 | Reused |
| --- | --- | ---: | ---: | ---: | ---: |
| Silence | Off | 117.3 | 126.3 | 126.4 | 0 |
| Silence | On | 16.7 | 17.6 | 147.0 | 100 |
| Correction | Off | 169.9 | 183.6 | 183.7 | 0 |
| Correction | On | 170.1 | 199.2 | 329.9 | 0 |

All 200 measured pairs agreed. These are repetitions of two synthetic inputs. Real background noise can change the normalized samples and prevent reuse. A late correction costs another pass. Keep the feature off by default pending varied speech, end-to-end timing and energy measurements.

Previously the coordinator could finalize preview text based on its word count. Now the engine accepts prior work only for identical processed samples and settings in the same session. Dictation and Compose drain accepted frames in order before finalizing. If the bounded queue overflows, only the accepted prefix is eligible for local review. Disabling the switch retains these correctness fixes.

## Model setup and session isolation

The table predates the cache and decoder serialization changes. Two separate launches using the explicit Base English model folder prepared in 659 and 663 ms. Earlier standard setup runs took 36.1 and 2.0 seconds. Those observations have uncontrolled OS cache and network conditions. They establish neither a startup multiplier nor fully offline operation. Standard setup remains available for absent, incomplete or unreadable model payloads.

After serialization, five additional measured pairs per case agreed and reused exactly the five unchanged inputs. The native overlap regression starts a successor while a delayed final pass is running. It requires a single active decoder, rejects the old result and accepts only the new transcript.

## Longer recordings

The optional pass eligible for reuse accepts up to 30 seconds of captured audio. Beyond 12 seconds it waits for five seconds of new audio between attempts. A reusable pass covers the complete prefix. For longer dictation, recent-speech previews are display only. Cadence continues recording and checks the entire input at release. Meeting decoders that need citation timing skip speculative transcription.

To reproduce the longer case on an existing Debug build, run

```sh
CADENCE_INTEGRATION_DERIVED_DATA=/path/to/DerivedData nice -n 18 bash tools/DictationPauseProbe/run.sh 8 long
```

On this Mac the generated opening lasted 13.716 seconds. The pre-change engine missed both eligible reuse trials in a two-pair baseline. After the change, all 16 measured pairs agreed on their complete cleaned text. The probe also checked for “budget” and “Thursday” in both cases and “Friday” after the correction. The table reports milliseconds on the Debug build with the local Base English model. With eight trials per row the reported p95 is the maximum.

| Tail | During pauses | Release median | Release p95 | Total p95 | Reused |
| --- | --- | ---: | ---: | ---: | ---: |
| Silence | Off | 355.71 | 390.37 | 390.38 | 0/8 |
| Silence | On | 0.17 | 0.22 | 358.89 | 8/8 |
| Correction | Off | 387.39 | 393.33 | 393.34 | 0/8 |
| Correction | On | 389.14 | 393.14 | 748.35 | 0/8 |

The fast result assumes the pause pass already finished. At the time of this measurement the engine could skip preprocessing for unchanged input or a proven digital-zero extension. The quiet-tail optimization below extends this to nonzero samples. The late correction nearly doubled total work in this experiment. The switch remains off by default. Disable it to return to one final pass. This is a narrow engine benchmark on two repeated signals. Room noise, physical shortcut timing, real pause length, battery cost and delivery into an editor remain unmeasured here.

## Compose pause scheduling

Compose and voice refinements use the existing **Transcribe during pauses** switch, which defaults to off. With silence trimming enabled and a warm recognizer, the Compose engine can start a local pass after 320 ms of quiet audio in the first 30 seconds. It examines complete 10 ms windows across audio callbacks and waits at least five seconds between attempts. The optional pass never starts a download or sends words to a writing provider. Meetings and Dictation retain their separate scheduling.

Calling the Dictation preview timer from Compose would add a second session lifecycle and infer silence from wall time even when audio delivery stalls. Instead the Compose engine counts captured frames after speech, starts the same bounded decoder task as Dictation, and keeps accepting audio. Only finalization can use its result. Changed decoder input, a failed early pass or different recognition settings require a full pass. Speculative decoding can waste energy or delay the final pass when speech resumes. Disable the setting to restore release-only behavior, or remove the Compose initializer flag to roll back Compose independently.

Run the following with the same Debug build and cached model as above.

```sh
CADENCE_INTEGRATION_DERIVED_DATA=/path/to/DerivedData bash tools/DictationPauseProbe/run.sh 1 compose
```

This mode delivers synthetic audio in 20 ms blocks faster than real time, then allows 180 ms of wall time before the tail. It never requests a preview explicitly. With one measured pair per scenario after warm-up, Base English took 252.6 ms after release with the setting off and 0.65 ms on for a quiet ending. With a spoken correction it took 261.5 ms off and 186.6 ms on. Both modes kept Thursday and the subsequent Friday correction. Only the quiet ending reused a pass. These observations verify overlap and fallback in the engine. They do not estimate typical latency, battery impact, live microphone behavior or time to a written draft.

## First Compose recording with a cached model

Compose used to wait until release to load its own speech model. Preparing at application startup would also spend memory on days when Compose is never used. Instead, the first nonempty audio chunk schedules a cache-only load off the audio consumer. This works even with pause transcription disabled. No speculative speech decoding occurs with that setting off.

The task checks the selected model files without creating folders and passes an explicit local folder with downloads disabled. A short recording joins the in-flight load at release. Missing or damaged weights fall through to normal setup at release. Cancellation and model changes invalidate the task. A model already accepted into the engine remains available for subsequent recordings. A cancelled first recording may still incur some loading cost while the system finishes work. Remove the call to `beginCaptureLoad()` in `appendAudio` to restore loading at release while retaining the optional pause decoder.

```sh
CADENCE_INTEGRATION_DERIVED_DATA=/path/to/DerivedData bash tools/DictationPauseProbe/run.sh 1 cold
```

The probe launches one command-line process per mode with Base English cached, no explicit preparation and pause transcription disabled. It delivers the first 20 ms, waits for the remaining duration of the 3.61-second synthetic sentence, then delivers the rest. It checks readiness before release, compares the two transcripts byte for byte, requires Thursday and rejects any preview reuse.

Before the change, both processes reported an unloaded model at release and the readiness assertion failed. After the change, the ordinary engine took 874.5 ms from release through final transcription. The Compose engine was ready at release and took 176.1 ms. The first append returned in under 1 ms in both runs. Both produced “Please schedule the project review for Thursday afternoon.”

This single fixed-order comparison measures process-cold engines with a shared OS file cache. It cannot separate OS caching effects or establish a latency distribution. It excludes actual microphone capture, provider generation, rendering and insertion.

## Reusing a pass with low-level noise after speech

When an earlier pass already trimmed the padded end, the beginning of the retained audio cannot move as more samples arrive. Cadence scans backwards from the new end using the same 160-sample rolling sum, threshold and padding as full preprocessing. It stops at the prior boundary. An exact match means the retained samples and normalization gain are unchanged. Changed audio takes the full path. This works for both ordinary dictation and Compose when pause transcription is enabled. It leaves the default and meeting behavior unchanged.

The headless runner accepts `--dictation-only --no-parallel --filter 'appendedSilenceRequiresTrimPaddingAndAnUnchangedTrailingWindow|longPauseMayReuseOnlyTheCompleteRecording'`. The second check uses a synthetic 20-second signal ending in half a second of quiet nonzero samples. It appends either 20 ms of similar noise or a louder signal. In one Debug run, full preprocessing of the quiet extension took 54.78 ms and checking the boundary took 0.41 ms. Both paths produced the same retained input. The louder extension required a second decoder call. The timer excludes the decoder, microphone, user interface and insertion. These are individual observations with a simulated decoder, not release-build latency percentiles.

## Reading the live preview

With **Transcribe during pauses** enabled, the floating caption keeps the newest words visible when the line fills up. The opening words shared by two consecutive previews use the primary text color. The rest stays provisional. A later preview can replace any of the words, including the opening. The final transcript still comes from the complete audio check. Preview agreement never authorizes insertion or a command.

Cadence applies vocabulary and optional spoken corrections before comparing a complete preview with the previous one. A recent excerpt may lack comparison cues, so it skips spoken corrections. Both kinds of caption protect matched shortcut triggers from editing and show the trigger itself. If a shortcut library is still being prepared or just changed, a caption can show the raw recognition result. Finalization independently checks the current rules.

The headless filter `captionCorrectsCompleteSpeechAndKeepsShortcutPayloadPrivate` checks a complete preview, a recent excerpt and a revised final transcript. The simulated caption showed Friday, the excerpt retained the spoken Thursday-to-Friday correction, and only the final delivery included the shortcut expansion and the revised Monday appointment.

The caption keeps a separate view and measured size so waveform changes alone do not remeasure text. Turning the switch off while speaking clears the preview without stopping recording. Enabling it again starts with no prior wording.

The headless filter `provisionalPreviewCannotReplaceTheFinalCorrection` simulates two pauses, checks agreement and revision of the opening, disables the preview while recording, and checks that a later correction survives finalization. The simulated HUD receives presentation values only. This does not measure live rendering or legibility.


## Longer live captions

With pause transcription enabled, after 30 seconds of ordinary dictation a pause can produce a preview of the last 12 seconds of audio. An ellipsis and the VoiceOver label “Recent dictation preview” indicate an excerpt. Its beginning can fall inside a word. Each excerpt replaces the previous caption. No text is stitched together. Compose and timestamped meeting transcription do not run these excerpts.

The recognizer requires at least five seconds of new audio between long-recording attempts and skips a busy decoder. The excerpt is never placed in the reusable transcript cache. Release still processes the complete captured buffer. An in-progress excerpt can delay final decoding while the recognizer becomes available. This option remains off by default.

The headless filter `longPauseWorkIsPacedAndCannotDiscardNewAudio` feeds 37 seconds of synthetic samples into an injected decoder. The first two calls cover 13 and 19 seconds, the next two cover 12 seconds apiece, and the final call covers all 37 seconds including the last second after the preview. This measures input coverage and pacing. It does not establish recognition quality, rendering latency or energy use.

## Preparing decoder input without an intermediate audio copy

The release path now locates the retained range before allocating output.
It measures the peak on that slice and uses Accelerate to apply gain directly
to the final array. Full-length recordings that need no gain keep their
original storage. The silence threshold, padding, gain cap and offsets used
for meeting citations are unchanged. Nonfinite input takes the scalar path.

From a checkout containing the baseline commit, run

```sh
nice -n 18 bash tools/DictationPauseProbe/preprocess.sh
```

The command builds the preprocessor at `357efac` and the current source
together using Swift optimization and whole-module compilation. It needs no
model, microphone, sound output or editor. It supplies only the two audio
configuration switches. Each signal is a 16 kHz sine wave with 300 ms of
leading silence and 400 ms of trailing silence. The comparison checks trim
offsets and every retained byte outside the timed section. Both passes run
on the same array and their order alternates. One untimed comparison covers
each trim and normalization setting before 100 measured pairs at the default
settings. The script also checks empty, very short and nonfinite samples.

On an Apple M1 Pro running macOS 26.6.2, all 300 measured pairs matched.
The table shows elapsed microseconds per preprocessing call.

| Captured duration | Baseline median | Current median | Baseline p95 | Current p95 |
| --- | ---: | ---: | ---: | ---: |
| 3 seconds | 95.50 | 17.96 | 166.58 | 31.62 |
| 10 seconds | 321.96 | 35.58 | 421.04 | 48.88 |
| 30 seconds | 940.29 | 88.67 | 1063.92 | 114.00 |

The 10-second case saved about 0.29 ms at the median. These warm measurements
exclude recognition, capture, UI work and editor delivery. They establish no
end-to-end speedup. Reverting the preprocessor file restores the scalar path
without changing audio storage or settings.

## Spoken shortcut preparation

Run `bash tools/DictationPauseProbe/shortcuts.sh` from a checkout containing
commit `dcfc104`. This optimized Swift probe uses the original expansion
code from that commit and the current matcher with the same 50 synthetic
shortcuts. It alternates order, warms both paths and compares UTF-8 output
on every pair. The input includes overlapping global and app rules, quoted
text and a path. It uses no microphone, clipboard, application or model.

On an M1 Pro, 100 pairs produced identical bytes. Compiling the patterns
during expansion took 24.440 ms median and 25.324 ms p95. With the matcher
already prepared, expansion took 0.115 ms median and 0.149 ms p95.
This isolates expansion after transcription. It excludes the background
compilation cost, settings reads, speech recognition and delivery. It does
not estimate the fraction of real recordings with a ready matcher.

Dictation and Compose start preparation after the microphone opens. The
main actor rechecks the enabled switch, app identifier and saved library
bytes before using a result. If preparation is unfinished or the library
changed, the current rules compile synchronously as before. Preparation
does not change command authorization or send any templates to a provider
by itself. The headless check `shortcutPreparationHonorsEditsAndRevocationDuringRecording`
changes the library during one simulated recording and disables shortcuts
during the next.

### Isolated final-tail comparison

The optional `tail` and `repeat-tail` modes compare the full recording with a separate prefix and ending decoded on either side of a known synthetic pause. The latter repeats “Thursday afternoon” before correcting it. They alternate decode order, report exact and word-level differences and reject missing, repeated or changed words against the fixture. A match here cannot establish a safe boundary in live audio. Neither mode is enabled in the app. Both await authorization to run.

The optional `detect-tail` and `detect-repeat-tail` modes locate the longest
internal pause using the same 16 kHz window tracker as Compose. They require
speech after the gap and split at its midpoint without supplying the fixture
join to the tracker. Two successive previews provide the prefix. The report
separates prefix work, ending work and a fresh full decode, and shows whether
the confirmed words survived. An unavailable prefix is not agreement. An
absent usable gap or failed preview makes the comparison inconclusive.
A changed prefix or output mismatch exits with status 1. Missing stable
prefixes without a mismatch exit with status 2.
Only generated speech is eligible. No split is applied to a live transcript.
These modes have not been run.

### Dictionary hints versus explicit spelling corrections

With a current Debug build and Base English already cached, run
`CADENCE_INTEGRATION_DERIVED_DATA=/path/to/DerivedData bash tools/DictationPauseProbe/run.sh 1 vocabulary`.
This mode uses two generated WAV files, the production audio preprocessor
and decoding options, and a synthetic dictionary. No microphone, editor,
real dictionary, clipboard or playback is involved. The two orders are
reversed across recordings. The argument 1 is a placeholder. The comparison
makes six decoder calls across no decoder prompt, dictionary prompt, and
dictionary plus a single synthetic field hint. Separate temporary approvals
cover nearby text and hint use for the same action and field. Both are checked
before preparing the hint and on either side of decoding. The report shows
case-sensitive whole-word matches before and after spelling correction and
omits the decoded sentences. The unrelated counts include repeated occurrences
of the other clip’s terms, ignoring case, before and after spelling correction.
Captured bytes count the entire generated field, including an unrelated
canary. Hint bytes count only the exact approved word. The canary must stay
out of the decoder prompt and both transcripts. The report separates raw
and corrected sentence matches. Prompt bytes include the leading tokenizer
space. Friday conflicts
with the second recording. Inspect unrelated insertions, field and prompt
byte counts, preparation time, decode time, exact matches and empty results.
The final vocabulary editor is held constant across arms. A successful exit indicates probe completion only.

In the earlier two-arm run on an M1 Pro with Base English, the unhinted decoder returned “Nila” for
“Neela” and “Swift UI” for “SwiftUI”. The configured app alias fixed the
latter. The second clip correctly retained “Nina” and “Thursday”. Passing
the five prompt tokens for “Neela, SwiftUI” produced empty text for both
clips. Keep that path out of the app. This result does not identify the
underlying decoder cause or generalize to other models.

After seeing the first error, adding an explicit app-specific alias from
“Nila” to “Neela” yielded both expected sentences and left the unscoped
control app’s raw text untouched. This is an exposed correction example,
not a blind accuracy result. The fixed phrase also cannot distinguish
different people genuinely named Nila and Neela within the same app.

### App-aware text polishing

Run `nice -n 15 bash tools/DictationPauseProbe/polish.sh` from a checkout
containing commit `f1d7ce4f`. The probe compiles that polisher and the
working copy with Swift optimization, sharing the current literal detector.
It uses a synthetic Mail target, skips one warm-up pair per input, alternates
order and checks the profile, suffix and exact insertion bytes on every pair.

M1 Pro, 100 pairs per sample, in microseconds

| Sample | Old median | New median | Old p95 | New p95 |
| --- | ---: | ---: | ---: | ---: |
| Short | 118.46 | 43.88 | 187.62 | 70.17 |
| Long | 1481.65 | 65.19 | 1892.58 | 85.42 |
| Multilingual | 89.69 | 34.92 | 102.79 | 35.46 |
| Quoted spaces, link, newline and tab | 45.60 | 45.75 | 60.42 | 52.08 |

All four outputs matched. The final sample still needs whitespace cleanup
and showed essentially unchanged median time. These measurements cover only
formatting in memory. They exclude audio, transcription and editor delivery.

### Updating a spelling while recording

The speech engine retains only the model, decoding mode, trim and normalization
options, and pause preview setting. Dictionary edits and filler preferences
apply after recognition. Changing them clears a visible caption and requests
a fresh preview at a pause. Long excerpts may stay blank until enough new
speech arrives for the next preview. The original speech is still available
for the final pass. Preview reuse remains opt-in.

A simulated decoder received one call across a preview, a spelling change
and release with identical audio. Changing the audio or switching to beam
search took two calls. Editing the dictionary while a delayed final pass
was running also returned the transcript in one call. A separate coordinator
check saw the revised spelling in a refreshed caption and kept a later
spoken date correction on delivery. The checks count calls and verify
text using synthetic inputs. They do not measure latency with a live model.

```sh
nice -n 15 bash tools/ComposeHeadless/run.sh --dictation-only --no-parallel \
  --filter 'spellingEditReusesAudioAndKeepsAnInFlightFinal|newSpeechOrChangedConfigurationForcesAFullPass|provisionalPreviewCannotReplaceTheFinalCorrection'
```

### First live level and buffered audio

Previously the first above-threshold level was sent once for each retained
quiet buffer and again for the live buffer. Cadence now tags the quiet
lead-in inside the active recording, carries the actual level of each buffer
and skips historical meter events in Dictation, Compose and onboarding.
The recognizer still receives the last six quiet buffers in order, followed
by the live signal. No audio is collected before activation.

The headless filter `firstSignalDrivesOneMeterUpdateAndKeepsSixQuietBuffers`
sends eight quiet buffers and one live buffer through the production gate
and dictation stream with a fake recognizer. The decoder received buffers
3–9 and the meter received one live level. The previous loop would have
requested seven updates at that level. This verifies event counts, without
measuring AVAudioEngine startup, a hardware route or display timing.
The [local timing report](../../docs/privacy.md#dictation-speed-on-this-mac)
records separate capture, first audio and waveform request intervals.

### Keeping the meter current when speech recognition stalls

The original consumer handed a level to the waveform, awaited the engine
and then requested the next buffer. A suspended first append prevented the
second level from reaching the waveform. Moving that await to a lower
priority would leave the dependency intact. Spawning an independent task
for each level would allow old levels to pile up.

Dictation and Compose now share two bounded streams per recording. Audio
keeps its ordered 256-buffer queue and stops on overflow. The meter holds
only the newest pending live frame and shares its sample storage with the
audio queue. At Stop, the meter is cancelled immediately while audio drains.
Dictation tracks speech activity on the ordered path too, so a quiet update
replacing a short syllable in the meter cannot hide it from pause detection.
This adds a second stream yield per live frame. It does not add an audio
tap, a persistent worker or a storage migration.

The headless check suspended the first engine append, then submitted a
32-buffer burst without yielding the main actor. The latest level reached
the simulated HUD before the engine accepted any samples. At most three
meter updates were delivered across the initial sample and burst. On
release, the recognizer received all 33 samples in order and the editor
received one insertion. The companion overflow check withheld delivery
and allowed a fresh recording. No physical display latency was measured.

```sh
nice -n 15 bash tools/ComposeHeadless/run.sh --dictation-only --no-parallel \
  --filter 'meterReachesLatestLevelWhileRecognizerIsSuspended|overloadedCaptureCannotInsertATruncatedTranscript'
```

For rollback, restore the single stream consumer and its coordinator
callback from `264185f`. This keeps the quiet lead-in fix and startup
measurements while restoring the dependency on engine progress.

### Recovering an overloaded recording

A full queue used to fail ingestion, cancel recognition and lose the entire
utterance. Enlarging the queue would only postpone that failure. The current
design seals the queue at the first dropped frame and requests Stop once.
The queue lock covers admission of a frame and the decision to stop
accepting audio. Closing the stream observes the
same decision even when the user releases the shortcut immediately. No
engine calls, UI work or asynchronous waits occur under that lock.

Only the continuous prefix is eligible for interrupted-recording review.
No later samples can be joined across a gap. Cancellation still discards
the queue. Dictation follows the existing history preference. Compose
requires explicit local review and never generates from the partial request.
The cost is a short critical section per audio callback. Hardware contention
and accuracy near a cutoff remain unmeasured. Reverting the recovery change
restores the discard-on-overflow behavior without migrating stored data.

```sh
nice -n 15 bash tools/ComposeHeadless/run.sh --no-parallel \
  --filter 'overloadedCaptureCannotInsertATruncatedTranscript|overloadedComposeCaptureNeverDispatchesPartialSpeech'
```

### Draining a backlog after a stall

The queue at `1a3bf427` awaited the recognizer for every buffer. A longer
queue would cost memory without reducing those waits. Instead, a fixed
256-slot ring wakes the consumer on the first pending frame. The consumer
takes up to 16 existing buffers in one call to the WhisperKit actor. It
never waits to fill a batch. Keeping the original chunk boundaries lets
Compose count quiet samples just as it does on a single append. Meter updates
remain independent. A full queue still seals the prefix for local review.

After building Debug, run the following with the same DerivedData path.

```sh
CADENCE_INTEGRATION_DERIVED_DATA=/path/to/DerivedData nice -n 15 bash tools/DictationPauseProbe/queue.sh
```

The probe compares the prior stream extracted from Git with the current
stream using the same Debug engine and a synthetic decoder. It submits
20 ms buffers at 16 kHz as an immediate burst. The timer runs from queue
creation through Stop and completion of ingestion. It excludes session
startup, decoding, display and insertion. Every run checks the complete
decoder input against the expected samples with trimming and normalization
off. One warm-up pair per size precedes 100 alternating pairs on an M1 Pro.

| Buffers | Previous median | Current median | Previous p95 | Current p95 |
| ---: | ---: | ---: | ---: | ---: |
| 1 | 49.2 µs | 56.1 µs | 84.8 µs | 93.3 µs |
| 32 | 630.7 µs | 143.5 µs | 816.4 µs | 195.1 µs |
| 192 | 3566.7 µs | 595.1 µs | 3943.4 µs | 697.4 µs |

All 300 measured pairs matched. A single-buffer recording paid a small setup
penalty. The 192-buffer burst drained about six times faster at the median.
These results do not estimate the rate of real capture interruptions or
interactive transcription speed. The separate headless check
`releaseDrainsEveryAudioChunkInOrderAndRejectsStaleCallbacks` checks 383
ordered samples across a ring wrap and a late callback after restart.
To roll back batching, restore the queue, engine protocol and WhisperKit
implementation from `1a3bf427`. No persisted audio format changes.

## Offline dictation, recovery and missing endings

With a current Cadence Debug product, set `CADENCE_INTEGRATION_DERIVED_DATA` to its DerivedData directory. Use `CADENCE_PROBE_DEVELOPMENT_SIGNING=1 bash tools/DictationPauseProbe/offline.sh --run` for a development-signed run. The probe needs the existing Base English payload, the built-in Samantha voice and a macOS installation with sandbox-exec. It never downloads a model.

One process cannot read the local model directory. Both model preparation and recording startup must stop with setup guidance. A second process loads the local recognizer, times the first preparation and immediate reuse, and runs generated speech through normal Dictation, words-only review, unavailable-writer recovery, an explicit literal request and two missing-ending takes. The only clipboard is a private named pasteboard. The writer reports an unavailable model through the provider interface. IP egress is denied for both probe processes. Hardware, editor events and commercial providers are outside this check.

The literal case speaks “Write the words delete this paragraph.” A disposable shortcut, vocabulary correction and custom Return phrase all match the payload. The review must keep only the requested words byte for byte, retain the full utterance for Original, and make zero writing-provider calls, editor attempts or clipboard changes.

The first preparation can include Core ML compilation. Record it separately from a fresh process reusing compiled assets and from repeated preparation in the same process. Do not clear the user’s caches to force a cold run.

## Quiet speech, noise and late corrections

With the same Debug product and installed Base English model, run `bash tools/DictationPauseProbe/run.sh 5 conditions`. Each condition has a warm-up pair, then alternates which setting runs first. The two arms receive identical generated speech with the switch off or on. The noise is deterministic uniform noise of amplitude 0.008 added to normalized samples. The long gap adds four seconds to the existing half-second pause. The correction continues the sentence after Thursday.

The probe reports medians in milliseconds from release and from first append. These timings cover processing, without waiting for real-time playback. It checks the expected words, compares the full output bytes between settings, and rejects any reuse after speech resumes. It also checks that the setting defaults to off. The comparison concerns synthetic inputs and does not measure real microphone or Bluetooth behavior.

## Offline startup and the explicit install boundary

Set `CADENCE_INTEGRATION_DERIVED_DATA` to a Debug build directory and run `bash tools/DictationPauseProbe/models.sh`. This opt-in check uses local Tiny and Base English weights plus tokenizer fixtures for all four choices. It requires APFS cloning. It copies the fixture directories into a private temporary root, hides the real model and token stores from the child process, and denies IP traffic. Configuration changes, damaged JSON and an atomic replacement affect only those copies.

The probe compares the local adapter to the dependency's tokenizer on representative text, special tokens and language IDs. It counts requests at the URL loading boundary. Fresh startup, offline model changes, missing or invalid assets and a replacement during loading must produce none. Only the explicit install may request public metadata. The observer holds that first request until the client cancels, without downloading weights. A separate successful transfer is needed to demonstrate an end-to-end installation. First preparation can include device compilation. Compare repeated fresh processes separately from immediate in-process reuse.

## Live microphone, waveform and sounds

With an existing microphone grant, set `CADENCE_INTEGRATION_DERIVED_DATA` to the current Debug build and run `bash tools/DictationPauseProbe/live-meter.sh --run`. Expect a floating recording bar, four short microphone captures and brief system sounds. The probe may play a reference chime if the room stays below the speech threshold. It never changes the system volume. Keep the current app in front because a focus change fails the check.

The production capture, stream, coordinator, sound service and HUD use a disposable settings suite. The speech engine counts and discards live samples, then returns one fixed phrase. It neither recognizes nor stores the sound. No external editor is authorized. The test checks only a private pasteboard and runs under an outbound IP denial. The timings start with a real, non-preroll signal. A published state without an actual waveform draw fails the probe. The initial denial uses an injected permission result. The run does not change the Mac’s microphone grant.

## Shortcuts with a live input clock

With an existing microphone grant, downloaded Base English, the Samantha voice and a current Debug build, set `CADENCE_INTEGRATION_DERIVED_DATA` to the derived-data directory and run `bash tools/DictationPauseProbe/live-meter.sh --gestures`. No global hotkeys are registered. The probe replays AppKit modifier and key events through the actual hotkey handlers. It opens the input briefly for each take, discards microphone samples and substitutes a generated sentence starting on the first live callback. Only that sentence reaches the offline recognizer. Its output goes to a private pasteboard. The probe blocks outbound IP traffic and removes the generated files on exit.

Expected results include no start after an immediate Fn release, one finish for each of hold, toggle, double-press lock and immediate restart, a cancelled take with no delivery, and no effect from a stale Cancel. This checks the first word from the capture boundary. It cannot measure acoustic pickup before the microphone starts or Bluetooth behavior.

## First recording after model specialization changes

On Apple silicon, use an unsigned Debug product and the already downloaded model. Run `python3 -B tools/DictationPauseProbe/first-use.py /path/to/DerivedData` for Base English or add `--model large` for the local Large V3 variant. Each invocation generates the same Samantha utterance, clones the assets into a fresh temporary home, denies outbound IP and disallows reading the regular Cadence data store. No microphone, keyboard, general clipboard or visible editor is involved.

The first recording starts 90 ms into preparation. Five decodes must recover all 13 words with beam search. One recording stays open until the optimized pipeline is waiting, then the probe checks that the pending pipeline retired at the boundary and decodes again. An additional cancellation must yield no transcript. If optimization finishes before the held recording or is unavailable, the boundary observation is inconclusive. A timeout never counts as a pass. The private home does not reset system-wide caches. Timings start at engine finalization with buffered audio and exclude the physical trigger, editor and display.

## First visible recording frame and meter response

This check shows a real, nonactivating recording bar in the top-right corner. Run on an authorized, unlocked Mac with existing Screen Recording permission and a matching testable Debug product. Leave the pointer away from the bar. The process never requests permission, posts keys, touches the general pasteboard, records a microphone or opens an editor. It refuses input activity between starts. Use a new output directory each time.

```sh
python3 -B tools/DictationPauseProbe/display.py "$CADENCE_INTEGRATION_DERIVED_DATA" \
  "$PWD/Build/CadenceEvidence/display-01" --allow-own-panel
```

Add `--pilot` for three unscored starts. The full run has three initial starts plus 100 warm observations. A private background bundle supplies the compiled app catalog. ScreenCaptureKit receives only the current process's verified HUD window by number and owner. Cursor and audio are disabled. Pixels are reduced in memory to shape and contrast counts. Neither the screen nor any window image is saved.

The start is a recognized hold callback. The first qualifying frame must show at least four more pixels of visible width and 100 more nontransparent pixels than the resting mic. The meter check waits for a quiet model and stable rendered reference after the entrance animation, then submits a known PCM pulse and level directly to the audio callback. It requires at least 12 more light pixels in dark appearance with the same outer silhouette. The tool timestamps the WindowServer event from each complete frame's display-time attachment. Callback arrival is not a display timestamp. The refresh period is the local median of independent display-link timestamps. Reject inconsistent baseline geometry, changed assets and unowned panels.

The [before and after study](../../docs/cadence-local-followup.md#recording-feedback-at-60-hz) reports the two paths separately. Results apply to the tested screen, steady recording geometry and generated pulse. They exclude physical keystrokes, microphone startup, perception and LCD response. Report misses alongside latency. Keep priming events and stopped runs out of the warm denominator.

Add `--backlog` for the loaded path. The normal audio consumer suspends inside its first append and 16 more 1,024-frame chunks queue behind it at 16 kHz. The meter pulse must reach the screen while the consumer is still blocked. Release the consumer after the sample, retire the take, and repeat with a new baseline. This tests how meter presentation behaves with 1.024 seconds of audio waiting for recognition. It does not emulate a saturated CPU or an external microphone.

The display run records whether the panel's display is built in and its backing scale. A shared display ID or serial number is unnecessary. A changed display or foreground application stops the run. The panel ignores clicks during measurement. Keep the pointer away from the top-right corner and use a quiet desktop. The scorer accepts older receipts with no display metadata and rejects a mixture of display types, scales or metadata coverage.

For each pulse the instrumented runner samples the session's first real waveform draw after the observation period. It checks that the process clock and recorded draw use the same time base. The report breaks out time to the HUD callback, callback to drawing, and drawing to the first independently qualified presented frame. Drawing itself cannot satisfy a displayed-frame target. Legacy samples without draw data retain their previous score.

### Replay the waveform acceptance check

Use a known quiet bar from the same display class, followed by the normal and backlogged observations from the candidate. This check has no desktop effects.

```sh
python3 -B tools/DictationPauseProbe/check_display.py \
  docs/evidence/bar-internal-a2485535.ndjson \
  "$NORMAL/frames.ndjson" "$BACKLOG/frames.ndjson"
```

For the external 60 Hz panel, use `docs/evidence/bar-quiet-a2485535.ndjson` as the first argument. The previous build supplies only the reference appearance and display class. It need not have passed the timing check. For built-in placement without moving the pointer, apply the [placement patch](../../docs/evidence/bar-internal-a2485535.patch) with `git apply --unidiff-zero` in a disposable checkout, then run both commands from that checkout's root.

The original scorer checks each input independently. The replay also compares the settled silhouette and foreground counts in the left, middle and right thirds before each pulse. This catches a frozen entrance frame hidden under a working meter. It requires a live draw in every trial and a p95 local period within 5% of the advertised interval or faster. It exits nonzero for a missing or late warm pulse or recording acknowledgement. All 100 warm pulses must appear within two locally measured refresh periods and all 100 warm starts within 50 ms in each run. No outlier is removed.
