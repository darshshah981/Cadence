# Dictation during pauses

With a warm local WhisperKit model, enable **Transcribe during pauses** in Settings. Dictate “Please schedule the project review for Thursday afternoon.” Pause for a second, then release. Repeat and say “Actually, make that Friday morning” before releasing. The final transcription must retain the correction. Disable the switch to restore one pass at release.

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

Previously the coordinator could finalize preview text based on its word count. Now the engine accepts prior work only for identical processed samples and settings in the same session. Dictation and Compose drain accepted frames in order before finalizing. If the bounded queue overflows, the user must record again. Disabling the switch retains these correctness fixes.

## Model setup and session isolation

The table predates the cache and decoder serialization changes. Two separate launches using the explicit Base English model folder prepared in 659 and 663 ms. Earlier standard setup runs took 36.1 and 2.0 seconds. Those observations have uncontrolled OS cache and network conditions. They establish neither a startup multiplier nor fully offline operation. Standard setup remains available for absent, incomplete or unreadable model payloads.

After serialization, five additional measured pairs per case agreed and reused exactly the five unchanged inputs. The native overlap regression starts a successor while a delayed final pass is running. It requires a single active decoder, rejects the old result and accepts only the new transcript.

## Longer recordings

The optional pass now accepts up to 30 seconds of captured audio. Beyond 12 seconds it waits for five seconds of new audio between attempts. A prior pass covers the complete prefix, never just the most recent words. Once the window closes, Cadence continues recording and checks the entire input at release. Meeting decoders that need citation timing skip speculative transcription.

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

The fast result assumes the pause pass already finished. The engine can skip preprocessing when the append-only buffer is unchanged, or when trimming already removed the padded end and both the prior final 160 samples and all appended samples are digital zeros. Otherwise it preprocesses again and compares all decoder input samples and settings. The late correction nearly doubled total work in this experiment. The switch remains off by default. Disable it to return to one final pass. This is a narrow engine benchmark on two repeated signals. Room noise, physical shortcut timing, real pause length, battery cost and delivery into an editor remain unmeasured here.
