# Signed meeting resource study

Use a private, signed arm64 Debug app from a clean checkout. Keep this fixture out of Release. Use a fresh, non-symlinked temporary home and working directory for each run. Disable outbound IP access and refuse access to the ordinary Cadence data store. Stage only the cached English base model, its tokenizer and the repository's fixed synthetic speech sample. No microphone, system stream, provider request, editor or clipboard is needed.

The windowless app uses its normal recording ownership, audio writer, live transcription, final transcription, storage and metering. Its Settings journey supplies disposable preferences, permission results and offline provider dependencies. The recording adapter emits a 320-frame block every 20 ms. Each eight-second cycle contains all 87,558 frames of the fixed phrase followed by silence. The app rejects every other input digest, argument combination or home layout. Opening the regular app cannot select the source.

## Record before judging

1. Validate the driver with an eight-second pilot. Keep pilot attempts separate.
2. Measure the first complete ten-minute run. Keep failed attempts and their causes in the report. Use a fresh process with locally provisioned assets. The OS file cache may already be warm.
3. Include launch and 60 seconds idle. Start capture, observe the first minute including lazy model preparation, then observe the remaining nine minutes. Count completed live segments before stopping. Record the entire finalization interval.
4. Wait 60 seconds in the same app. Start a second eight-second recording, finalize it, then wait another 60 seconds. Require all three competing voice owners to get the busy response in each capture. Require the exact recording ID, an empty voice lease, intact frame count, no write gap and a nonempty final transcript for each recording.
5. Independently parse both on-disk CAF files and compare every Float32 sample with the scheduled input. A short, duplicated or altered file fails. A successful ten-minute recording must also have at least one real live segment.
6. Read the signed process's cumulative CPU, physical footprint, peak footprint, energy and disk counters externally. Report gross measurements, per-success costs, scoped IP observations and logical storage. Compare the final 30 seconds of each idle window. Investigate unexplained activity, continuing disk writes or sustained growth. Never extend process counters to system services or infer a zero electrical cost from local inference.

A synthetic microphone tests the app's ownership and contention behavior. Use the separate signed built-in microphone runs for device behavior. This study does not measure a conference call, external hardware, a live service bill, transcript accuracy or a distribution build.

## Reproduction

Use the existing Xcode scheme with Apple Development signing and set `CADENCE_SOURCE_COMMIT` to the full revision of the clean checkout. Supply the private DerivedData directory, a cache containing the two `models` subtrees described by [the paired speech protocol](../ReferenceComparison/README.md), and a new report path. The harness enables Meetings only in the disposable child environment.

```sh
python3 -B tools/MeetingLoad/test_measure.py
python3 -B tools/MeetingLoad/measure.py --derived "$derived" --cache "$cache" --output "$work/pilot.json" --pilot
python3 -B tools/MeetingLoad/measure.py --derived "$derived" --cache "$cache" --output "$work/study.json"
```

The timestamp begins before spawning the sandbox. Subsequent boundaries use receipt of the app's flushed phase markers. The observer samples about four times per second between boundaries. The kernel peak includes earlier phases and the maximum observed within an interval can miss shorter spikes. The driver checks the persisted note as well as every audio sample. It emits counts and relative timing only. Keep raw samples and process diagnostics in the private working directory. Outbound IP is denied for the app, and process-scoped network snapshots are sampled separately. A header-only sample means no visible flow. The report does not infer system-wide network or energy measurements from those observations.
