# Local speech and delivery comparison

Both builds returned identical text on all 300 paired trials. The newer build used fewer Unicode events to fill an isolated AppKit text view. The improvement was concentrated in delivery. Recognition took almost the same time on both builds. The experiment does not establish a speed ratio for dictation in other apps.

## What changed

For the 4.108-second ordinary clip the two builds recognized the same sentence about moving a design review to Thursday. Earlier Cadence sent 79 key-down and key-up pairs. The newer build sent five. Each payload reached the private editor, and its final UTF-8 bytes were compared against the transcript. The median time spent in delivery and readback fell from 8.181 to 0.999 milliseconds. The respective median recognition times were 140.222 and 140.306 milliseconds.

The 4.484-second clip contained a spoken correction. The median event count fell from 81 to six and delivery from 8.486 to 1.179 ms. The 14.668-second clip dropped from 278 to 18 pairs and from 28.062 to 3.124 ms for delivery. These medians are calculated separately. They need not add up to the median of a whole trial.

## Warm trials

The clock starts when buffered speech reaches finalization. It stops after the private editor is read back. Each cell below shows milliseconds and a 95% interval in parentheses. The final column is the median of the individual candidate-minus-baseline differences. Negative values mean faster completion.

| Clip | Original median | New median | Original p95 | New p95 | Paired median change |
| --- | ---: | ---: | ---: | ---: | ---: |
| Ordinary | 148.34 (147.93–148.80) | 141.41 (140.93–142.44) | 157.23 (152.20–166.74) | 152.82 (148.42–154.35) | −6.38 (−7.12 to −5.51) |
| Spoken correction | 148.23 (147.89–148.91) | 141.33 (140.75–142.46) | 159.16 (153.41–165.42) | 153.36 (145.69–155.80) | −7.22 (−7.76 to −6.46) |
| Longer | 398.39 (397.53–399.06) | 373.80 (373.01–374.49) | 413.20 (407.81–471.07) | 389.41 (381.94–409.55) | −24.69 (−25.32 to −23.75) |

There were 100 pairs per clip, with each revision first in 50 pairs. All 600 warm attempts finished. Zero failures, abstentions, readback mismatches or normalized word mismatches were observed. Normalization ignores punctuation and case. The correction was recognized as spoken, with both dates retained. This does not grade semantic editing. Six setup pairs were excluded before measurement. One earlier pilot stopped at a scratch path check before any recognition. Resolving the macOS temporary directory alias on both sides fixed that check.

The intervals use 5,000 seeded resamples of the 50 balanced blocks. They quantify repeat variation for three recordings from one synthesized voice on one Mac. They say little about other speakers, applications or machines. Neither the host's 300 ms end-to-end target nor its 1,000-trial reliability gate can be decided from this study. The clock excludes real capture, stopping the microphone, focus checks, personalization, persistence, system event dispatch and cross-process editor delay.

## Preparation and resources

Each worker used a separate new home and a private copy of the pinned model and tokenizer. The timer for preparation excludes worker launch and model staging. The first ordinary result ran after preparation. Each cold observation has a sample size of one.

| Measurement | Original | New |
| --- | ---: | ---: |
| Model preparation | 34.990 s | 35.623 s |
| First ordinary result | 217.96 ms | 226.06 ms |
| Preparation disk writes attributed to process | 199,376,896 B | 199,376,896 B |
| Peak physical footprint over process lifetime | 99,828,576 B | 99,877,680 B |
| CPU per successful warm trial | 123.82 ms | 110.52 ms |
| Process energy per successful warm trial | 250.73 mJ | 209.19 mJ |
| Process disk reads and writes during warm series | 0 B | 0 B |
| CPU in 15 s idle before trials | 0.41 ms | 1.93 ms |
| CPU in 15 s idle after trials | 2.06 ms | 2.23 ms |

Process counters cover the helper, model integration and private editor. OS services and neural-engine work may be charged elsewhere. Small idle readings include sampling and control messages. The test blocked outbound IP traffic for the workers. It did not measure system network bytes, whole-machine energy, costs, simultaneous meeting capture or microphone contention. A setup sample showed Core ML waiting on the neural-engine compiler. The fresh-home number should not be presented as the cost of every relaunch.

## Reproduce and inspect

The [frozen reference](evidence/reference-b58474b6.json) identifies the original `1a60cbe4` and candidate `b58474b6` Debug builds. Both used the same English base speech model, greedy decoding and identical 16 kHz mono PCM. The [protocol](../tools/ReferenceComparison/README.md) describes the timing, private destination and blocked network. The [600 rows](evidence/speech-b58474b6-timings.csv) and [summary](evidence/speech-b58474b6-summary.json) retain the order, counts, timing, environment references and digests. Neither build was installed. The signed release candidate is separately identified in the [candidate review](cadence-candidate-review.md).
