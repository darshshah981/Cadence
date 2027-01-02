# Cadence development evidence

## Large v3 Turbo on both shortcuts

The Large option is WhisperKit’s `openai_whisper-large-v3-v20240930_626MB`. Settings now names it **Large v3 Turbo**. Dictation and Compose use the same selected recognizer on this Mac. A Compose turn borrows the prepared model and owns its own samples. The writing provider and the separate meeting path stay as configured. Other installations retain their existing selection and preview preference.

**Prepare quietly** is an option under **During pauses**. With silence trimming on, Cadence can start after 160 ms of quiet once the recording exceeds 1.5 seconds and the audio contains all the trailing samples the final trim would keep. It keeps the opening, the normal trim padding and the complete recording. Speech resuming cancels provisional work. A final speech check, unchanged recognition settings and a match of the complete processed audio are required for reuse. An empty result or a failed prediction takes the ordinary final path. No partial text is displayed or submitted to a writing provider.

For a longer turn, quiet preparation can also recognize complete sections as they become available. WhisperKit still chooses the final boundaries from the full recording. Each section can consume its prepared result once, inside the same turn, on an exact byte match. A louder phrase can change the volume adjustment throughout the recording, even moving a section boundary. Cadence checks for changes to that adjustment and can prepare affected sections again before release. Two refreshes at most count against the six-prediction budget. A late change cancels an obsolete prediction still in progress. Anything missing gets ordinary final recognition.

### Speed and accuracy experiments

**Turbo preserved its transcripts and still trails Base in speed.** Across 307 distinct LibriSpeech recordings, optimized Turbo matched the original text byte for byte on all 307 and finished sooner on 294. In the 190-clip replay, the median fell by 160 ms (12.7%) and the 95th percentile by 69 ms (4.1%). Optimized Turbo made 140 word edits and Base made 259. Base completed the median turn about six times as fast. The largest savings arose when useful work could finish before release.

These measurements use the M1 Pro with **Accurate** decoding and local models. Time starts at release with the audio already delivered and ends at the final local transcript. It excludes microphone startup, application focus, editor insertion and writing-provider latency. The [public replay tools](../tools/DictationPauseProbe/README.md#large-v3-turbo-and-base-english) describe the audio sources, scoring and reproduction steps.

In an initial optimized engine comparison, 24 generated English turns were repeated three times with alternating order. Warm Base English took a median 120 ms and Turbo took 1,208 ms. Per pass, Base had nine word edits out of 233 and Turbo had two. Median Turbo audio encoding alone took 889 ms. The Neural Engine path was faster than moving either the encoder or decoder to the GPU.

A shorter representation for the silent padding took 252 ms on 62 development turns, but raised errors from 22 to 36 and returned one blank. Another approach improved overall error counts on public speech but missed two more technical names and an opening word on short commands. A conservative retry rule preserved all 105 transcripts in a separate development comparison. It reran 64 turns, raising the median from 1,182 to 1,409 ms. None of these reduced-context experiments ships in Cadence.

### Preserving the complete recording

The optional encoder divides the query rows within each attention layer into smaller batches. It keeps all 32 layers, all 1,500 audio positions and the full set of keys and values for each row. Eight groups of four layers share the original weight file. A resumed phrase can cancel a stale prediction between groups. Every finished result passes through all eight groups. The [builder](../tools/DictationPauseProbe/turbo-encoder.py) checks input and output hashes. It creates no new model weights. Changing the order of floating-point operations can still change results, so the comparison checks the transcript on each clip.

The first screen compared 12 identical turns with the spelling index available in every arm. Grouping four attention heads at a time saved a median 34 ms per pair. Grouping 128 query rows saved 50 ms. Grouping 256 saved 59 ms and was quicker on every pair. All three produced the same text as ordinary Turbo. A check on a disposable copy accepted an intact cache and rejected swapped sections, a changed graph, a missing weight link, a link to another file and an extra model. A missing or incompatible optimization leaves the selected Turbo download available.

A second screen added 320, 384 and 512 rows per batch. The 256-row version was again fastest, saving 70 ms per pair at the median with no changed text. Dropping the decoder's alignment output saved no time. Using fewer decoder cache columns saved 12 ms per pair on 24 clips, at the cost of relying on a tighter token bound. Cadence keeps the full decoder.

### Repeated immediate release

These three runs used the same 24 generated English clips each time. The table counts 699 reference words across all three runs. The optimized standalone comparison delivered each recording in full at once. Times are milliseconds from release to final local text.

| Warm model | Median | 95th percentile | Word edits | Empty results |
| --- | ---: | ---: | ---: | ---: |
| Base English with the local compact decoder | 106 | 143 | 27 | 0 |
| Original Turbo | 1,154 | 1,267 | 6 | 0 |
| Optimized Turbo | 1,111 | 1,225 | 6 | 0 |

Optimized Turbo finished sooner on 71 of 72 pairs with a median paired saving of 44 ms. Every final transcript matched original Turbo byte for byte. Median audio encoding alone took 837 ms. **Immediate release still takes substantially longer than Base.** A pause can move work into the recording interval. It does not remove that work.

The original three runs of unmodified Turbo varied by 61.77 ms across their medians. In the final comparison the three unmodified medians were 1,160.19, 1,153.28 and 1,157.98 ms. Optimized Turbo took 1,108.73, 1,111.70 and 1,113.52 ms. That immediate-release difference cleared the 6.91 ms spread in the paired rerun. It fell within the earlier spread and below the 5% comparison threshold. Treat it as a small, inconclusive gain in isolation. The public replays below each use one matched run and separately measure work during speech.

### Public speech at immediate release

The signed Debug engine received each of 93 public LibriSpeech clips in one batch. Dictation handled 47 and Compose handled 46, borrowing the same prepared model on its turns. The two Turbo paths returned byte-identical text on all 93 clips, including the 21 with at most six reference words. Optimized Turbo finished sooner on 93 pairs with a median paired saving of 49 ms. An early prediction can start as the last buffer arrives. Reuse alone does not measure the time saved.

| Model | Median | 95th percentile | Word edits | Wrong first word | Empty results |
| --- | ---: | ---: | ---: | ---: | ---: |
| Base English | 138 ms | 290 ms | 123/1704 | 8 | 0 |
| Original Turbo | 1,281 ms | 1,666 ms | 64/1704 | 6 | 0 |
| Optimized Turbo | 1,231 ms | 1,607 ms | 64/1704 | 6 | 0 |

### Natural pauses and last-word corrections

Another 190 clips came from 49 speakers outside the development group. The probe paced the final 1.8 seconds in 20 ms callbacks, with no silence added after speech. The first pass cut median time from 1,256 to 1,106 ms, but the 95th percentile rose from 1,696 to 1,816 ms. That result informed the following two changes, so the repeat is a regression check.

1. Cadence waits for the real trailing padding used by the final trim. A sound between two scheduling windows can shift the end by a few samples.
2. Resumed speech can now stop an obsolete encoder prediction after each group of four layers. On a separate selection of 14 development clips with more speech after a gap, dividing the graph cut the median from 1,524 to 1,211 ms and kept the text identical.

The rerun matched the original Turbo text on all 190 clips. Optimized Turbo finished sooner on 177 pairs. The median saving on matched recordings was 159 ms.

| Model | Median | 95th percentile | Word edits | Wrong first word | Empty results |
| --- | ---: | ---: | ---: | ---: | ---: |
| Base English | 181 ms | 346 ms | 259/3293 | 14 | 0 |
| Original Turbo | 1,255 ms | 1,703 ms | 140/3293 | 16 | 0 |
| Optimized Turbo | 1,095 ms | 1,634 ms | 140/3293 | 16 | 0 |

On the 43 short clips, each Turbo path made 27 word edits across 196 words, including five first-word errors. Base made 33 edits, including three first-word errors. An overall improvement does not guarantee a better first word. The median for Dictation went from 1,253 to 1,063 ms. Compose speech went from 1,255 to 1,130 ms.

### Full recordings at speaking speed

After the timing changes, an additional 24 previously unused recordings from 24 of those speakers were fed to all three paths in 20 ms callbacks from start to finish. These recordings lasted about 150 seconds in total. The original and optimized Turbo paths produced identical text on all 24. The optimized path finished sooner on all 24 pairs with a median paired saving of 193 ms.

| Model | Median | 95th percentile | Word edits | Wrong first word | Empty results |
| --- | ---: | ---: | ---: | ---: | ---: |
| Base English | 198 ms | 355 ms | 34/400 | 2 | 0 |
| Original Turbo | 1,342 ms | 1,747 ms | 17/400 | 4 | 0 |
| Optimized Turbo | 1,007 ms | 1,682 ms | 17/400 | 4 | 0 |

### When a pause is long enough to finish

A deliberately generous 1.5-second quiet ending let the Mac finish work during capture. All 12 generated clips reused the same input and matched original Turbo byte for byte. After release, the median was 3.15 ms with a 95th percentile of 152.32 ms. Base took 160 ms at the median and original Turbo took 1,228 ms. These figures exclude the quiet period. Cadence adds no wait before release.

In six more recordings, a second phrase followed a half-second gap. Cadence reused none of the obsolete predictions and produced exactly the original Turbo text in all six cases. Both made one word error across 52 words. The median after release was 1,162 ms with preparation and 1,176 ms without it. Quiet preparation was faster on four of the six recordings.

### Long Dictation and Compose turns

The signed Debug comparison joined whole public utterances and used the same optimized Turbo model on both sides. The waiting control received each recording in one batch. Quiet preparation received the first 29 seconds in one batch, then the rest at normal speed. The table measures the remaining delay after release. Each pair produced identical UTF-8 text.

| Shortcut | Recording | Wait for release | Prepare quietly | Sections reused |
| --- | ---: | ---: | ---: | ---: |
| Dictation | 40 s | 3,732 ms | 1,684 ms | 1 |
| Compose | 41 s | 3,576 ms | 2,231 ms | 1 |
| Dictation | 65 s | 5,440 ms | 1,982 ms | 2 |
| Compose | 67 s | 5,818 ms | 1,491 ms | 3 |

The first implementation missed every section in the 67-second turn. A louder sound at about 40 seconds changed normalization and the earlier split points. That turn initially took 5,873 ms with preparation and 5,803 ms without it. The revised scheduler checks the current boundaries, refreshes only a changed section and cancels a prediction if its samples no longer match at release. It reused seven sections in these four recordings. The median after release fell from 4.59 to 1.83 seconds. This small sample cannot establish the frequency of useful pauses for an individual speaker.

### Coverage

The targeted native run passed 677 checks with zero failures. Three opt-in checks for the signed correction flow and local writing pilots were skipped. The privacy canary scan passed. Recognition replays used generated or public audio without a live microphone, an editor, a writing request or a personal voice sample. The tuned setup can spend more energy during pauses, and its first background preparation can take minutes.

### Names and technical vocabulary

The [AI-Terms comparison](../tools/DictationPauseProbe/README.md#public-ai-terms-comparison) used the same prepared Turbo model on 12 public recordings and alternated between the Dictation and Compose paths. With public vocabulary disabled, 46 of 64 marked mentions matched exactly. With it enabled, 48 matched directly from the recognizer and 51 after local spelling corrections. Company names went from five to nine out of nine after correction. Technical expressions went from 30 to 29 out of 33 after formatting. Exact spelling includes punctuation. For example, applying the existing formatter to the annotated text changes `sub-agents` to `subagents`.

## Recovery before the first keystroke

An editable field can temporarily stop answering cursor queries. Earlier versions treated a missing reply, timeout and invalid response alike. A synthetic editor reproduced the missed insertion even when the original position returned on the next read. All three new recovery tests failed before the change. The other 14 destination tests passed.

Ordinary dictation can now wait briefly for two confirmations of the original empty cursor. A persistent gap can offer **Insert here** in the original app or **Copy text**. The prompt never retries a partial post. It expires after 30 seconds and can be dismissed or superseded. Deleting the source recording revokes the actions. The original app-switch choice retains its own 90-second window.

The signed Debug run passed 644 tests with three unrelated opt-in cases skipped and no failures. The privacy canary scan passed. Across 32 new cases the checks covered temporary gaps, timeouts, stale choices, conflicting selections, field or app changes and recovery after a user choice. An isolated AppKit text view received intercepted Unicode events from the production insertion service. Automatic and user-directed recovery preserved the exact bytes, adjacent text and final cursor. A simulated loss after the first batch stopped delivery without replay.

An offscreen review checked the action labels and nonactivating panel in 15 combinations of content and appearance. No test typed into another application or used the system clipboard. These checks do not establish which reply a particular external editor returned or measure real-world failure rates.

## Microphone handoff from Dictation to Compose

On build 752, macOS reported a nine-channel voice-processed input for Dictation followed by a three-channel ordinary input for both Compose attempts. Both shortcuts started and stopped an audio engine. Those logs establish the input formats but contain no recording of the failed turns.

A local signal-only comparison reproduced two independent failures on the built-in microphone at 44.1 kHz. Keeping the stopped voice-processing engine alive left both ordinary starts with zero callbacks. Releasing it first restored six input buffers per start. Automatic mono conversion then lost the signal in all 12 buffers. Selecting the first microphone channel preserved it in all 12.

The capture services now share one stopped engine. A change of processing mode discards the old engine before opening another. Each recording still owns its tap, converter, speech detection, queue and interruption handler. A failed, interrupted or flat capture cannot leave an idle engine for the next recording. Built-in spoken input selects the microphone channel on both paths. External devices and raw meeting captures keep system channel selection.

The signal-only rerun used the updated capture code with the two observed route states supplied locally and speech buffering disabled. It preserved signal in 6 of 6 Dictation buffers, 9 of 9 Compose buffers and 9 of 9 on the next Compose start with no interruptions. Samples were discarded at the tap. There was no playback, transcription or provider request. This establishes input delivery on this Mac. It does not exercise a live spoken draft or other devices.

The new three-channel converter regression failed at both 44.1 and 48 kHz before the change. A separate synthetic replay of ordinary and quiet speech, silence, other-channel input and interruptions passed 40 of 48 cases before the fix and all 48 afterward. The signed Debug run passed 403 checks, skipped three unrelated opt-in cases and had no failures. The privacy scan passed.

## Cursor recovery and delivery feedback

Some editors expose a general control to macOS while drawing a perfectly usable cursor. The earlier shortcut path read the selection once. A missing answer left even a fully posted dictation with a **Check text** notice. Dictation can now use a single unambiguous range from either selection attribute, retain the first verified field available before recording, and check again after capture starts or immediately before typing. A recovered position only adds safeguards. It must be empty and stable, and cannot authorize replacing text, larger events, automatic Return or redirection to another app. An initially unresponsive editor must supply a usable position before delivery.

**Keys sent** appears briefly for fully posted Dictation or Compose text without observed cursor movement. History still records that distinction. **Return sent** reports the standalone key event without claiming submission. **Check editor** still warns of a possible partial write. The sparkle has its own space between the activity and app name. Opening and closing use the actual pill width to keep the moving icon clear of the name and sparkle.

Signed Debug checks passed 654 cases across two focused runs with three unrelated opt-in cases skipped. An early geometry check caught insufficient space in the first two sampled widths of the bottom-center transition. The corrected mask passed 121 widths at each of five positions. Offscreen review captured 83 pill frames and 30 related interface frames in light, dark and increased-contrast appearances with no visible windows. Privacy canary checks passed.

A separate synthetic check intercepted 322 generated key-event pairs and applied them directly to private, windowless AppKit text views. All 16 examples preserved the exact UTF-8 payload and surrounding text, including line breaks and emoji. Both scalar and grouped delivery reached the expected UTF-16 position across 32 intermediate checks. No events went to another app. This checks the generated payload and native text handling. It cannot establish that an external editor accepted a particular user's keystrokes, or that content with the expected length is identical.

## Writing by app and missed dictation

**Settings → By app** compares Dictation and Compose using the app identity and rules used at recording time. App switches edit Compose guidance only. The summary lists app-scoped spellings, shared shortcuts and the effective style. The editor separates a short preference from a full prompt override. Preview and Cancel preserve existing settings. Apple TextEdit options are grouped together, project styles apply to one recording and archived profiles are labelled inactive.

Pointer clicks suppress focus outlines inside Cadence. Keyboard navigation restores the focus cue. A sparkle signals possible cleanup while recording. Final feedback distinguishes text that changed, unchanged words, manual edits, clipboard delivery and uncertain insertion. This comparison creates no additional transcript store.

If an ordinary editable field briefly reports a different empty cursor, two fresh checks must confirm the original location before any write. The normal path has no extra wait. A lasting mismatch stops insertion. **Not inserted** replaces the ambiguous selection warning. The menu can copy the exact missed revision on request. Partial and uncertain deliveries retain their separate review flow.

The signed Debug run reported 925 passing checks, no failures and four opt-in skips covering a signed document reopen, two local writing-model exercises and foreground keyboard focus. The privacy scan passed. Native offscreen review captured 185 settings, editor, pill and draft frames and six recovery frames in light, dark and larger high-contrast variants. Activating **By app** at 384 and 720 points scrolled to the correct section in each appearance. A synthetic copy handler accepted one current result and rejected a stale one without touching the clipboard. These checks did not reproduce the user’s editor session or verify the appearance of every system focus ring on a physical screen.

## One prepared speech model and current vocabulary

Dictation and Compose can reuse one prepared Base English model. Each recording still owns its audio, cancellation, draft and destination. Fast and Accurate change how much work the selected recognizer can do. They no longer change the selected model. A [built-in vocabulary](cadence-speech-vocabulary.md) adds 2,511 preferred spellings and 603 alternatives. Base English can use the public spellings to finish a partly decoded name. A separate formatter applies the spelling to ordinary prose, after command detection. Personal dictionary entries take priority. The switch in Settings → Dictation → Dictionary controls both stages. Meetings stay separate.

### Company and product names in real speech

The [public comparison](../tools/DictationPauseProbe/README.md#public-ai-terms-comparison) checked exact case and spelling, with counts capped at the reference occurrences in each clip. The longest matching name is counted first. The two comparisons answer different questions.

**What did the vocabulary contribute on its own?** The production speech engine replayed each digital clip twice on one already prepared compact Base English model. Only the built-in vocabulary setting changed. Order alternated by clip. Of the 66 extra correctly spelled mentions, ten came before formatting and 56 more came from spelling correction. These counts describe an initial comparison before the last guarded aliases and overlap fix. The preferred spellings sent to the decoder stayed identical.

| Public recordings | Mentions | Vocabulary off | Hints only | Hints and spelling |
| --- | ---: | ---: | ---: | ---: |
| Earnings25, first batch | 508 | 393 | 394 | 429 |
| Earnings25, second batch | 312 | 240 | 247 | 266 |
| AI-Terms | 64 | 35 | 37 | 39 |
| All 681 clips | 884 | 668 | 678 | 734 |

**What changed across the whole update?** The following comparison includes the audio and compute changes. Unlike the switch-only check, it ran the audio through the simulated microphone conversion and speech gate first. The two runs have different baselines.

A paired replay scored 625 of 820 company, product and technical mentions correctly before the change, 638 in the new raw recognition and 690 after spelling correction. Word errors across all 16,227 reference words fell from 1,447 to 1,423. Exact mentions improved in 63 clips and regressed in four. In the second batch alone, the score rose from 240 to 265 of 312. For example, OpenAI rose from 16 to 21 of 25, CrowdStrike rose from 36 to 41 of 51 and Qualcomm fell from eight to seven of nine. A stricter context rule left “cohere health” lowercase and cost one exact match. The public AI-news passages went from 36 of 64 to 38 raw and 40 after spelling correction.

[Earnings25](https://arxiv.org/abs/2607.23813) supplied 669 excerpts across 21 public calls, selected for 95 technology names. One batch informed Copilot spellings. The other 275 excerpts were held apart from that tuning. [Trelis AI-Terms](https://huggingface.co/datasets/Trelis/ai-terms-public) supplied 12 passages from one speaker. See the [extraction recipe and attribution](../tools/DictationPauseProbe/README.md#optional-company-and-product-names) for both. These are deliberately name-heavy samples. They do not measure everyday dictation, every listed name or the user's own accent.

### Recognition time and ordinary speech

The offline paired replay used Accurate settings, alternated order per clip and kept model loading out of the warm samples. Each path used the production conversion, speech gate and trimming rules. The reported time covers processing of the prepared audio, recognition and spelling. It excludes key handling, microphone startup, visible feedback and editor delivery. Applying the final spelling rules to saved decoder outputs changed eleven generated examples and one public excerpt out of 2,012 candidate texts. The word metric counts insertions, deletions and substitutions while ignoring case and most punctuation.

| Replay | Words | Previous errors | New errors | Previous median | New median |
| --- | ---: | ---: | ---: | ---: | ---: |
| 438 original recordings | 4,995 | 435 | 435 | 139 ms | 119 ms |
| Same 438 with added background | 4,995 | 770 | 749 | 140 ms | 119 ms |
| All 876 replays | 9,990 | 1,205 | 1,184 | 140 ms | 119 ms |
| Subset of 270 replays with at most seven words | 1,570 | 301 | 304 | 100 ms | 86 ms |

The 95th percentile fell from 212 to 186 ms over the 876 replays. There were 49 clips with fewer errors and 36 with more. The additional 292 replays of previously unseen utterances from the same speakers went from 365 to 367 errors. Noise processing ran on 249 mixtures and no originals. The overall gain does not establish an accuracy improvement for short phrases, competing voices or every background.

The originals came from the clean and other test sets of [LibriSpeech](https://www.openslr.org/12/) by Vassil Panayotov, Guoguo Chen, Daniel Povey and Sanjeev Khudanpur, under [CC BY 4.0](https://creativecommons.org/licenses/by/4.0/). Six recordings per speaker across 73 speakers were replayed unchanged and with generated interference or another public voice. The first group used steady and tonal backgrounds at 6–15 dB. The second included changing music-like chords, competing speech and occasional impacts at 7–16 dB. No recordings or transcripts are included here.

A further 91 generated speech cases went from 20 to 18 word errors out of 697. All ten silence, key, tone and noise controls stopped at the speech gate. In 264 synthesized name and vocabulary clips, exact mentions rose from 202 to 331 out of 392. That includes 64 to 122 of 136 product mentions. Phrases involving people went from 40 to 68 of 100. The speech examples informed the spelling rules, including paired tools such as Codex and Claude Code, so these figures describe the development set. Three of 100 ordinary-language controls produced different text, one a case change. None gained a spurious brand. Synthesized speech is a regression check, with no claim of human accuracy.

### Short replies after the noise filter adjustment

The original 270 short replays went from 301 to 304 word errors in the first comparison. Replaying them with the compact model and vocabulary intact but with noise reduction disabled restored the count to 301. Extra leading silence did not resolve the regression. The fix changes how quickly the filter responds to a new sound. For eligible clips up to four seconds, each 10 ms frame contributes 32% of the signal estimate instead of 8%. The existing noise checks, 6 dB attenuation limit and sample count stay intact. Clips of 1.5 seconds or less still bypass the filter. Decisions use audio duration and energy alone.

The following comparison held the compact model, vocabulary, format and Accurate setting constant. A short replay contains up to seven reference words. A source recording and its noise mix are correlated, so the replay count is twice the number of original utterances.

| Short speech | Replays | Reference words | Build 748 errors | Revised errors |
| --- | ---: | ---: | ---: | ---: |
| Original short subset | 270 | 1,570 | 304 | 300 |
| Independent speakers | 416 | 2,174 | 432 | 430 |
| Combined | 686 | 3,744 | 736 | 730 |
| Unmixed recordings from both groups | 343 | 1,872 | 297 | 297 |
| The same recordings with added noise | 343 | 1,872 | 439 | 433 |

The filter setting was selected using the original subset and 246 additional calibration replays. Independent evaluation used 208 other utterances from 72 speakers in the [LibriSpeech development sets](https://www.openslr.org/12/), with no matching speakers or reference sentences in the original study. Backgrounds included low tones, filtered noise, changing chords and impacts at 7–16 dB signal-to-noise ratios. The source and license are given above. Eight short replays improved, four worsened and 674 tied on error count. First-word mismatches went from 103 to 102. The observed short-speech error rate fell from 19.66% to 19.50%. Resampling by speaker puts the 95% interval for this change at −0.39 to +0.06 percentage points. The small observed improvement may vary by voice.

Across the original 876 replays of all lengths, the comparison produced 1,182 and 1,181 errors. On the 54 longer sentences where the audio actually changed, the count fell from 93 to 92. Across all 606 longer sentences it rose from 878 to 881 because repeated recognition of identical input can vary during the Accurate setting’s fallback. The old uncompressed configuration likewise produced 304 errors on the original short subset in this run and 301 in the first study. The compact paths agreed on all short inputs outside the filter change.

Each of the 686 short replays was then run twice per filter, with decoder order reversed on the second run. Both rounds gave the same aggregate error counts. The warm medians were 85.73 ms before and 85.72 ms after, with 95th percentiles of 115.50 and 115.83 ms. The median per-clip timing difference after balancing order was +0.04 ms (95% bootstrap interval −0.09 to +0.14 ms). Part of the first round overlapped another model process. A separate isolated run of the original 270 clips in both orders repeated the 304-to-300 change. Median recognition went from 86.28 to 85.98 ms and the 95th percentile from 111.14 to 113.57 ms. The uncompressed configuration in the three-way replay took 97.27 ms at the median and 128.86 ms at the 95th percentile for the same subset.

The regression suite measures the first 20 ms of a quiet sound at the start and after a pause, separately from steady background energy. A second test checks the exact audio and number of calls delivered to an injected decoder with preview off. It covers normalized Base English Dictation and Compose, normalization off, another model and both meeting paths. Across six signed Debug suites, 393 tests passed, none failed and three opt-in tests were skipped (a signed reopen and two writing-model checks). The privacy canary scan passed. The public replays do not measure a particular user’s microphone, shortcut timing or editor insertion.

### Short turns that start immediately

Build 749 is the reference for this follow-up. Adding silence to every short recording helped some speakers and hurt others. Across 427 public replays of up to two seconds, 13 improved and 13 worsened. Disabling normalization also caused regressions. Both settings remain unchanged for ordinary speech.

The decoder now gets 320 ms of leading silence only for normalized Base English Dictation and Compose clips longer than one second and no longer than two seconds, with a clear signal beginning within 160 ms. This supplies context in memory at prediction time. No microphone time, transcription pass or second model is added. Other clips, noise-filtered speech and meetings bypass the change. Preview matching, saved audio and timing still use the original frames.

The paired comparison used [LibriSpeech](https://www.openslr.org/12/) and the compact decoder with the same vocabulary and Accurate settings. For the quick-start simulation, only the initial quiet portion was shortened, retaining about 80 ms before the estimated sound. The final comparison replayed the same inputs through each path in alternating order.

| Replays that met the conditions | Replays | Words | Earlier word errors | Revised word errors |
| --- | ---: | ---: | ---: | ---: |
| Simulated quick starts, initial set | 580 | 3,098 | 472 | 458 |
| Simulated quick starts, additional utterances | 100 | 635 | 104 | 94 |
| Original timing, including noise mixes | 27 | 104 | 18 | 19 |
| Combined | 707 | 3,837 | 594 | 571 |

The 707 replays represent 699 source utterances from 122 speakers. Errors fell on 49 replays, rose on 32 and tied on the rest. Exact matches rose from 422 to 424 and first-word mismatches fell from 102 to 100. Median processing time went from 81.65 to 81.11 ms and the 95th percentile from 105.82 to 102.43 ms. These warm measurements include input preparation and spelling corrections. They exclude model startup, recording and insertion. Most results use simulated starts. The original-timing subset was small and lost one word, so these figures cannot establish an improvement for every voice or editor.

### Why only the decoder is smaller

A Neon engineering review in Antigravity informed local experiments with compute placement, conservative audio processing and decoder compression. No agent or second recognizer is involved at runtime. On a short generated calibration set, compressing the encoder as well slowed the median from about 91 to 107 ms with the same CPU mel transform. Compressing only the decoder took about 82 ms in that experiment. The measured production-style timings above use a separate, larger set.

The [optional local cache](../tools/DictationPauseProbe/README.md#optional-base-english-decoder-cache) reduces the active weight files from 138.9 to 89.6 MiB. Keeping the original model for startup and recovery uses about 50 MiB of additional disk space for the cache. Resident memory was not measured. A new tokenizer over the same two verified files reused the immutable vocabulary index in under 0.01 ms after an initial 348 ms preparation in a local Debug probe. Preparation runs outside the audio callback. The app never needs the training data or a network request to build these hints.

### Integration checks

A separate offline run used the production coordinator, a nine-channel conversion fixture, the real speech gate and an isolated simulated editor. All 251 generated and public cases reached one insertion each with no clipboard change. Median time from finish to the transcript was 103 ms. The simulated editor confirmed a write at 103 ms median and 187 ms at the 95th percentile. The test checks delivery count and timing. It does not establish whether each inserted transcript was correct. Compose borrowed the same accelerated model, recognized “once I speak” and released its reference without unloading the Dictation model.

The signed Debug run passed 800 tests across 29 selected suites with three opt-in tests skipped and no failures. The skipped cases covered a signed reopen and two local writing-model checks. The privacy canary scan passed. The offscreen interface review produced 678 frames, 117 accessibility checks and zero visible windows. The new dictionary setting was inspected in light, dark and larger layouts. This run used no microphone, general clipboard, live editor or writing provider. It did not exercise the physical shortcut, the user's voice or an end-to-end desktop UI test.

## Short replies and the recording meter

A synthetic key strike followed by a quiet “yes,” “no” or “once I speak” exposed a second cause of missed speech. Trimming retained only 167 ms of each recording and Whisper Base English returned no transcript in all three cases. The speech gate had accepted them. Dictation, Compose and spoken refinement now preserve the full recording through 1.5 seconds before applying the configured gain. Longer recordings still trim silence, and meeting trimming is unchanged. With trimming enabled, offline replay through the microphone converter, speech gate and Base English recovered all three replies. All ten silence, key, tone and noise controls still produced no transcript.

In a separate comparison with three synthetic voices, all three models recognized “once I speak” in each clean recording. In the noisy versions, Base English got the phrase in two of three, Small English in one and Large v3 in all three. Only Large v3 recognized “Codex” in a separate prompt. Over the six clean and noisy clips, median time inside the prepared engine’s finalization call was 209 ms for Base English and 2,240 ms for Large v3 on this Mac. These are small, local Debug samples. They exclude model loading, live capture and editor delivery. The comparison made no change to the configured model.

The recording pill now derives an energy envelope from each microphone buffer, at roughly 120 samples a second. The leading bar reacts immediately and the other bars move through that history on the display clock. A delayed frame advances the audio timeline while limiting the visible jump. The meter stores only levels and timing. Reduce Motion still uses direct level updates. The keyboard beside “Keys sent” means all keystrokes were posted without a cursor reading. A magnifying glass beside “Check editor” indicates a possible partial write. Recovery and status controls use contextual symbols in place of the exclamation mark.

A signed offscreen probe drove the native meter with 100 ms packets of synthetic speech. On a 120 Hz display it updated on all 288 callbacks in the measured 2.4 seconds. The 95th percentile interval was 8.33 ms, with 0.79 ms for the two meter updates and one bitmap draw. This measures display callbacks and offscreen work. It does not establish physical presentation of every frame under load. Focused tests also exercise 60 Hz, a delayed frame, stalled input, both recording modes and Reduce Motion.

The signed Debug run selected 756 tests. 753 passed, none failed and three optional checks were skipped (signed correction reopening and two on-device model pilots). These results do not change unrelated acceptance criteria.

## Microphone input and the transition to Done

Build 740 could receive sound on the built-in voice-processing input and still deliver silence to the recognizer. In a short, local signal-only comparison, ordinary mono input retained signal in 22 of 22 buffers. The nine-channel path received signal in 22 of 22 buffers and retained it in zero after automatic mono conversion. With the first microphone channel mapped explicitly, 22 of 22 converted buffers contained signal across two starts. The check discarded samples and did no transcription or playback. Ordinary capture and meetings keep their existing channel mapping.

A separate offline replay used 26 synthetic clips. The corrected nine-channel conversion matched mono sample for sample and excluded a signal placed only on another channel. All ten nonspeech cases were rejected. The opening phrase was correct in three clean voices and two of three noisy mixes. One mix still changed “speak” to “see.” This does not measure recognition of a particular speaker or isolation during real playback.

The microphone and speech outcomes now have different labels. A quick silent release remains quiet. A longer, exactly flat input produces “No mic signal” and skips recognition. “No speech” covers unsuccessful recognition. A failed spoken refinement keeps the accepted draft.

Offscreen renders showed the old stop square at release and overlapping status text during the handoff to Done. The new frames keep the app cue in place, settle the meter and move the labels on separate lines. Tests cover a pending result on the last animation tick, simulated 60 and 120 Hz steps and Reduce Motion. These checks do not measure physical display cadence.

The focused signed Debug pass selected 750 tests. 747 passed, none failed and three optional checks were skipped (signed correction reopening and two on-device model pilots). Cloud revision checks used synthetic requests without a live provider call.

## Follow-up on the last 41 rows

[Release 728 is installed](cadence-local-followup.md#build-728-on-the-mac) from `62d816d3` with the high-refresh waveform, TextEdit and meeting selection contrast fixes. The running process and backup passed [identity checks](evidence/installed-62d816d3.json).

At `62d816d3`, [all 400 warm pulses](cadence-local-followup.md#high-refresh-waveform-measurements) appeared within two measured refresh periods. The normal and backlogged maxima were 1.928 and 1.904 periods at 120 Hz and 1.746 and 1.880 at 60 Hz. The [build record](evidence/waveform-62d816d3.json) identifies the measured Debug library and Developer ID Release 728. The slowest visible recording acknowledgement was 40.723 ms. At `a2485535`, [TextEdit readback](cadence-local-followup.md#measured-recording-and-insertion-latency) matched all 303 deliveries. Ordinary and correction p95 were 256.447 and 256.355 ms across 100 warm trials each. The longer clip was separate at 508.759 ms p95. The [signed build record](evidence/performance-a2485535.json) distinguishes the measured Debug app from Release 723. The earlier timing and installation evidence below retains its original scope.

The [installation record](cadence-local-followup.md#build-713-on-the-mac) covers Developer ID Release 713, the signed native checks, the initial focus failure and the two separate foreground passes. The [public walkthrough and guides](cadence-verification.md#item-165) are available from GitHub. The [original and optimized editor runs](cadence-local-followup.md#build-713-source-in-textedit) both exceeded the 300 ms p95 goal.

The [two-display review](cadence-local-followup.md#two-display-review) found a selected meeting timestamp at 3.47 to 4.13 against the highlight. Commit `1e789bfb` raised the measured range to 5.37 to 6.33. The change followed build 713 and is included in build 723. The [keyboard observations](cadence-local-followup.md#keyboard-only-review) cover safe confirmation, forward and reverse traversal and an inert delivery action.

The [local follow-up](cadence-local-followup.md) starts at `0aa722f3` and distinguishes installed behavior from later changes, paired measurements and withheld releases. The [numbered ledger](cadence-169-ledger.md) is the current source of completion counts. The [corrected gallery](cadence-local-followup.md#accessibility-labels-and-scroll-positions) supersedes the earlier scroll counts where rows changed height during measurement. The earlier implementation history below retains its original verification boundaries.

## Source changes after the main handoff

Development resumed on main at `1a60cbe4`. The table below records the source review after `7275897f` and the initial [unsigned build](#single-headless-build). For the subsequent live pass, see the [verification record](cadence-verification.md) and [repair ledger](cadence-product-ledger.md#review-42). Earlier entries describe only their own revision and permissions.

| Source commit | What changed | Evidence still needed |
| --- | --- | --- |
| `6627813` | App-only insertion skips redundant activation and refuses to take focus from another app. The final check covers even one-character drafts. Abandoned process captures are released. | Independent focus and exact text readback, including Unicode, partial delivery and a replaced target. |
| `d064a08` | Accepted draft versions retain which style fields speech overrode. Undo restores the selected branch. The prompt compiler reuses parsed directions. | Try a saved formal style, request warmth, shorten, undo and compare. Check the actual request and the result separately. |
| `52cdebf` | Project styles, memory expiry on wake and clock changes, provider cancellation, recording indicators and in-memory timing rows. Settings avoid premature release claims. | Check that labels stay local, expiry survives pause and recovery, late results cannot write, and visible indicators match hardware state. |
| `829b4b91` | Compose review revisions and lease retirement, History export scope, ordered live meeting transcription, cancellable capture startup and partial-file handling. | Reorder actions, cancel during startup, change history in the save panel, stall recognition and truncate a disposable recording. |
| `ab0d2b4e` and `882b2de7` | Deferred meeting storage, saved recording ownership, file revision checks, quarantine protection and retry of current edits. | Deny storage, restore access, edit again, replace a file, then relaunch with a quarantined owner. Check every retained file. |
| `b1d13fd9` and `546bf5f` | Bound pending writes, request stop on the first overflow, preserve a continuous prefix and keep decoder errors out of attributed speech. | Stall the writer separately from the decoder, race Stop with overflow and inspect timestamps, resident memory, recording state and summary sources. |
| `1e65f15c` | Retain previous standard packages, decline occupied custom destinations, recheck source identity and print the final SHA-256. | Rehearse with disposable outputs, source drift and both archive and export identities. No distribution authorized. |
| `c722ffbe` | Reject superseded foreground samples, recheck session ownership after waits and review the last Dictation post even without a cursor. | Suspend a focus sample across another activation, change field during a short write, revoke permission and inspect exact contents independently. |
| `c3bcb4da` | Share one transcript merge policy across appending, display, local summaries and Markdown. | Keep identical words from different speakers, recordings and separate time ranges distinct. Check legacy contiguous duplicates and passages with audio windows. |
| `45da0ee3` and `35f934d9` | Search original passages locally, cite marked decisions and actions, bound displayed matches and reject stale report copies and exports. | Compare source IDs and time ranges after edits, filtering, speaker reassignment and finalization. Include unmatched queries, repeated names, numbers, questions and long recordings. |
| `0e18d270` | Separate joining from recording, scope asynchronous Calendar work and caches to a connection, and expose sign-in cancellation. | Use isolated accounts with a reused event ID. Cancel during callback, exchange and refresh, sign out offline and inspect the next launch. Keep real joins disabled. |
| `fd5a75c8` | Saved provider controls bind activation and removal to the displayed configuration. Connection and credential reconciliation share a lock. | Inspect failed replacement, concurrent cleanup and reactivation without a usable credential. |
| `87bfc88f` | Bind discovery and validation to a setup attempt. Keep selection explicit and protect drafts during setup. | Inspect outbound phases with disposable credentials. Dismiss or return to a prior step during discovery. |
| `fca102e5` | Bound setup network work across requests in one operation and reject late completions. | Delay each request in turn. Distinguish the transport deadline from time spent saving and cleaning up. |
| `a0e5d243` | Bind paused review to the presentation that requested document preparation. | Cancel, return to an equivalent screen and deliver both late success and failure. |
| `804bb73a` and `f6ac9a5a` | Separate explicit installation from local preparation. Explain missing files during setup, Compose and refinement. | Inspect clean and partial caches, offline launch, cancellation, model selection and independent meeting setup. |
| `0fa17b1c` and `a3a65e70` | Check local tokenizer parsing before WhisperKit loads cached weights. XcodeGen linked Tokenizers 1.1.9. | Resolve packages and compile when authorized. Inspect network behavior if files change during loading. Measure cost of parsing twice. |
| `600a2dfd` | Preserve restored defaults and unrelated vocabulary. Guard late callbacks. | Restore partial preferences, switch models rapidly, reset quality and inspect the saved values. |
| `90ce2325` | Keep pending images separate until final release checks. | Inspect failure and success paths in [release rehearsal](release-checklist.md) before distribution. |
| `ab3f9bc2` and `fb5e2b40` | Return authority belongs to one recording. Empty commands cannot replace the clipboard. Recheck capability after cursor progress and clear inherited event modifiers. | Establish exact editor content and focus, verify no unintended submission, and measure added Accessibility calls. The earlier editor failures remain open. |
| `f60ae480` and `58581440` | Refuse unfamiliar archive fields, duplicate IDs and stale replacement. Limit recovery exports to unsaved or matched entries. | Exercise simultaneous writers, unavailable storage and stale export panels. Inspect exported bytes and quantify large archive overhead. |
| `54474210` and `5ce3d639` | Distinguish a committed deletion from failed reopening. Expose retry and withdrawal after rollback. | Inspect physical storage, absence of reprovisioning, stale drafts and provider credential cleanup with Compose disabled. |
| `096a6789` | Seek within a local citation and invalidate stale playback completions. | Check the audible range, replacement, output changes and accessibility. |
| `1247b08a` and `487ca77d` | Keep speaker edits and retained drafts tied to the reviewed recording. Compare both versions before committing a choice. | Reopen after interruption and retry with mismatched turns, late results and failed saves. |
| `8175e56d` and `8a451100` | Review unattached audio before Trash. Preserve unreadable references and mark newly relinked sources unknown. Skip opening completed audio during recovery. | Interrupt inventory, replace files, relink concurrently and inspect startup I/O on a large library. |
| `93c60d3d` and `45242b92` | Preserve retry delays, distinguish generation errors from setup errors and separate recording startup from drafting. | Observe supported provider responses and verify wait expiry does not start work or steal focus. |
| `1988fdba` and `37e4af29` | Keep correction mode through transport failures. Pin retries to the current review and protect saved revisions. | Compare actual prompts after interruption. Double-click, edit, undo, dismiss and revoke access while authorization is pending. |
| `f00af445` | Compare recognized first-person completion verbs across the entire coding request and draft. | Review conditional and quoted wording, paraphrases and repeated actions with different targets. |
| `1a1f917b`, `b7f0766a`, `525ed079`, `6a27c980` | Retain live TextEdit window identity, distinguish failed metadata reads and check the editor selected inside the host. | Exercise same-title files, 17 windows, hidden tabs, replacement, application restart and background review. Measure the added Accessibility calls. |
| `6b3e3827` | Separate notice lifetime from fact retention. Retire document context on observed permission loss. | Observe actual notice dismissal and access withdrawal during generation, review and insertion. |
| `c828ad2f` and `9bebdee4` | Show the store confirmation deadline. Check the current scope after loading, reject expired approval and compare reviewed record IDs before deleting a document’s facts. | Compare disposable records across expiry, rollback, external edits and late confirmation. Verify both review surfaces. |
| `af9a212f`, `472afc9f` | Review repeated endings and re-resolve the selected suffix at copy time. Stage the clipboard item and compare ownership before writing. | Compare exact Unicode, overlapping matches, expired history and competing clipboard changes. Clearing and writing remain separate operations. |
| `252ae51e`, `ca383d74` | Check live process identity during startup and activation. Remove forced field restoration and unrelated app fallback. | Switch windows or relaunch the host while loading. Check focus, audio and cancellation cleanup. |
| `bd66b973`, `ad47867e` | Distinguish metadata failures from unsupported attributes. Recheck recording authority after startup and cursor progress around posting. | Exercise denied access, slow hosts, secure ancestors and absent ranges. Compare editor contents independently and measure latency. |
| `63011af4` | Index draft clauses for local review. Compare recognized figures within one clause or use shared words for facts without figures. | Check wrong subject, matching dates, absent facts, multilingual wording, false warnings and review latency. |
| `aebc5e1a`, `47e09f95` | Check whole identifiers and direct mutation instructions. Revise shared principles and use one final-day cue in a local short update. | Inspect actual prompts and outputs on approved routes. Compare literal content, refusals, discarded values, role reversal and output labels. |
| `5e69803c`, `1f55d1eb` | Release dropped memory sources and bind confirmation to the retained revision list. | Interrupt each store transfer, change versions during review, retry without facts and inspect actual data lifetimes. |
| `a9e9f987`, `dc8f035e` | Limit the History view to results, filter unsaved entries and retry the current archive after a write failure. | Check search cancellation, original-only matches, stale menu actions, external changes, restart and history off. Preferences readback cannot prove durable storage. |
| `63cb9a74` | Place exported transcript and meeting content in dynamically sized literal blocks. | Inspect rendered links, image syntax, headings and long nested code fences. Check long exports for latency and memory use. |
| `7abadafc`, `a27d010d`, `fa2b7724` | Retire hidden ending capture, separate startup from active audio and bind fixed and native menu controls to each take. | Observe actual microphone transitions, permission withdrawal, stale actions, scrolling and sleep. Check narrow layouts and assistive technology. |
| `45c43c19`, `72e7b952` | Retain a chosen inserted draft only after observed cursor progress. Prepare reviewed copy and history eligibility together and check fact expiry after retrieval. | Check successful and failed copy, missing ranges, a revised draft and facts expiring during a read. The updated coordinator scenario has not run. |
| `99c1dc14`, `d1e21085`, `8ad434a5`, `bdf1f2fe` | Scope screen controls, picker observers, provider results and expiry to the current review. Retire on sleep or user switch. | Observe late callbacks after a second attempt, clock changes, permission revocation, actual picker and local provider behavior. No live screen capture or provider request was made. |
| `e6197558` | [Reconcile the 18 Compose goals](compose-current-status.md) with source and prior evidence. Correct the screen adapter disclosure. | The current build, app entry points and released package have not been exercised. |
| `471fe9a8`, `ea3d6c55` | Reject incomplete recording scans, isolate ID collisions, scope Keep to reviewed file metadata and restore reminders on demand. | Check an inaccessible folder, a missing reference with a duplicate ID, a replacement after Keep, an older dismissal and a changed file before Trash. |
| `f35b368e`, `914e501b` | Bind Delete Note to the reviewed note and files. Require a known revision for replacement. Defer unfinished first saves and uncertain inventories. | Change notes during confirmation, swap audio, race a new file, interrupt staging and restore from backup. Check refusal and recovery with disposable files. |
| `9f584000`, `6973733a` | Corrected short updates reject named excluded events even without promise words. Explicit local fact retries give a day-only fallback. Recognized style edits compare clause qualifiers against individual figures and weekdays. | Revisit the earlier model refusal, benign negated mentions, alternate event names, two events on one day, joined sentences and time abbreviations. No new generation or acceptance result. |
| `8449fd23`, `a9544ec9`, `5802fdd4`, `991aa71f` | Separate unclear subjects from firmer wording, scroll to warnings, retire obsolete fact controls and reuse warning categories within one review. | Check both review surfaces with keyboard and VoiceOver, long facts, manual edits, Undo, expiry, delayed dismissal and stale regeneration. Measure refresh cost separately. |
| `9e70c71c`, `38522115`, `df7871f0` | Separate takes on pause, source ranges on recap entries, explicit recovery of a staged first save. | Check gap audio, attribution, duplicate sources, changed files, relaunch and recording ownership. |
| `b9f2a483`, `fbdc8eca` | Pin available fallback fields, label event-only writes, post short composed characters together and refresh clipboard authority. | Independently inspect both editors, focus, Unicode, delayed writes and clipboard races. The five failures and partial write remain open. |
| `abb51469`, `59e2b853` | Bind coding claims to objects and narrow corrected updates to a named recipient and tentative subject when the saved fact is explicit. | Compare initial, retry and user-repair drafts, counterfactuals, paraphrases, time zones, list limits and legitimate refusals. |
| `b7b5c336`, `a649ae81` | Limit analytics, separate OCR grants and add a field-scoped synthetic vocabulary comparison. | Review outgoing data and revocation, denied surfaces and unrelated suggestions. No new live field collection. |
| `74daf618`, `e257a580` | Add Slack drafting guidance, unify automatic Claude matching, confirm draft replacement and expose paused meeting actions. | Check Slack modes, keyboard, VoiceOver and scaled layouts. Claude certification remains blocked without signed evidence. |
| `29ca3232` | Separate the final cursor wait and prepare synthetic final-tail comparisons. | Measure actual display and editor behavior separately. A known silent split cannot establish safe live segmentation. |
| `dbcf94f6`, `046a8c5c` | Search current passages with bounded overlap. Check saved recap content before reuse and export recording ranges with speaker ambiguity. | Compare cross-block phrases, deleted facts, conflicting sources and exported text against original audio. |
| `c7a4ae34` | Require a field pin to activate a fallback destination and recheck all four Compose copy paths after staging. | Observe focus, exact output and clipboard ownership through delay, cancellation and mid-write interruption. |
| `5ffecf63` | Distinguish the speaker and framing of coding claims, protect tentative updates, skip code fences in lists and limit Slack broadcasts. Restrict automatic Claude signatures. | Review model errors and paraphrases. Verify the three Slack styles. The Claude catalog remains empty. |
| `861c0cab`, `e262a88f` | Recheck file identity at EOF, restrict analytics before dispatch, bind OCR and field grants to the invocation. | Observe interrupted writes, denial, revoked access, captured bytes and outgoing events on an authorized candidate. |
| `c0d0f5ca`, `c8b2f20f` | Separate queue drain, recognition and formatting. Use monotonic preview timing, safer focus transitions, high contrast controls and file-specific recovery actions. | Observe rendered frames, speech boundaries, reduced motion, scaled layouts and actual assistive navigation. |
| `70fdbc52`, `8ba7a6e2` | Offer suffix recovery for uncertain Compose delivery and restrict process-only destinations to manual copy. | Observe missing and repeated endings, history off, focus changes, secure fields and clipboard replacement across editors. |
| `4bd68bff` | Match numeric expressions and recheck cited meeting text at copy time. | Compare dates, amounts and mixed sources with the recording and exercise narrow windows and assistive navigation. |
| `a7220a40` | Apply shared writing rules, correction guidance and counted list checks across more Compose paths. | Review actual provider output, unsupported claims and over-rejection on independent examples. |
| `863553f5` | Defer unfamiliar top-level meeting fields and clear the local analytics identifier on opt-out. | Review nested schema changes, restoration and outgoing traffic. |
| `5b20b111` | Record OS event delay and complete preview prefix agreement in memory. | Physical input, rendering and stable completion still need independent observations. |
| `92b3eceb` | Require separate nearby text and hint permissions in the offline comparison. | The three-arm comparison has not run. Live context adapters remain disabled. |
| `0d126d73`, `99595780`, `6d0eaca8`, `35b27a4b` | Bind clipboard commits to the reviewed version, verify field and window identity and retain revocation warnings without retaining text. | Independently inspect destination and control editors, expiry, event counts, permission changes and delivery with partial Unicode text. |
| `bc42b6b1`, `e1ed8d8d` | Recheck dictionary selection, count unwanted words before and after editing, and distinguish original modifier timing from release. | Run the controlled vocabulary comparison and observe physical input, frame timing and word stability separately. |
| `56c65855` | Defer unfamiliar nested meeting objects in normal and pending files. | Measure load cost and inspect interrupted writes, backups and restoration on disposable data. |
| `421b8cba`, `6d0eaca8`, `8fd0b9ac` | Filter ambiguous citations before ranking, qualify numeric queries and support cancellable meeting searches. | Compare real source passages and time ranges, then assess responsiveness, keyboard use, VoiceOver and scaling. |
| `69c67116` | Carry conditions across coding claims, reject contradictory single-plan updates and enforce counted list structure and Slack broadcast removals. | Compare first attempts and repairs on independent examples. Assess false rejections and missed paraphrases. |
| `94225061`, `c522e939` | Seal the audio buffer before recognition awaits work. Detect 320 ms pauses in complete 10 ms windows and add two isolated, automatically located split comparisons. | Observe overlapping cancellation, late buffers, warm and cold latency, stable prefix agreement and final words. No split result is used in production. |
| `b42e47de`, `96d10803` | Rotate selected-text permission on every capture, compare receipts on refresh, reject duplicate grant IDs and restrict nearby text to one action and surface. | Inspect delayed refresh, revoked permissions and category exclusions on an authorized Mac. No new live context readers are connected. |
| `96f237b3` | Preserve Slack references in presentation edits and check broadcast counts inside and outside code. | Compare unchanged references, active notifications, quoted examples and over-rejections across the three styles. |
| `3e2e2835` | Current recap claims disclose original lines. Markdown includes citations. | Check duplicate IDs, edited summaries, timing, speaker labels and navigation with real recordings. |
| `2d60b496` | Meeting copy and export recheck the reviewed source and report the outcome in the editor. | Observe changes during clipboard staging and panel presentation, cancellation and failed writes. |
| `0fbf23d7` | Recognized conditions stay with a preceding claim when a new marker follows. Owner syntax comes from the marked line. | Compare the wording with the original and check mistaken attribution and omitted conditions. |
| `e894df66` | Compact reports quote source text literally and include line references. Email subjects flatten line breaks. | Inspect Markdown rendering, accessibility and exact draft content. |
| `51cfddd9` | Temporary recovery checks the reviewed suffix and stopping point before copying. | Inspect changed offsets, expiry, invisible whitespace and stale confirmation. |
| `4c5ee300` | The poster retains a known stopping point while waiting between batches. | Interrupt at the permission checks and during an event. Compare exact editor contents. |
| `e0c50b94` | Retire keyboard sessions and Carbon registrations when the review changes. | Queue Copy, Escape and Return across successive drafts and a transition into failure. |
| `d9d5342f` | Failed copy and uncertain delivery keep Compose open during outside clicks. | Check actual pasteboard contents, late clicks, message visibility and draft retention. |
| `bf22fd41` | Visible notch actions check the rendered revision. | Compare queued and current actions across Undo, duplicate text and a replacement request. |
| `07519595`, `7be7c3a1`, `2ba4b57a` | Keep the original editor pin, show uncertain delivery and retain version-specific recovery. | Observe foreground, exact text and safe recovery over real interruptions. |
| `927ee088`, `08f42f67` | Use a consistent meeting citation, rank the displayed passage and interrupt obsolete searches. | Compare speakers, dates, amounts, conditions, latency and freshness with the source. |
| `4219d859`, `0218b51e`, `ef5a8165` | Share draft review, preserve tentative plans and separate approvals from completed commitments. | Compare first attempt, forced retry and user repair. Repeat on unseen examples. |
| `905a60f5`, `cb77b436` | Preserve quotation and action boundaries in coding requests. Bind Slack destinations and links to supplied material. | Measure false positives and missed claims. Inspect formatting and recipient safety in Slack. |
| `a772d31c`, `1db5b844` | Keep field identifiers process-local, revalidate authorizations and count field hint bytes separately. | Check each permission, real host stability and spelling comparisons. No signed Claude Code signature is certified. |
| `1b185a10`, `42cdd30c`, `2cf59b46` | Isolate capture owners, time live drawing and prevent preview reuse from counting as a second vote. | Observe device loss, first visible waveform, full-input decoding and late corrections. |
| `bbf9232c`, `91399d86` | Tie note and encrypted fact mutations to the reviewed files. Preserve unfamiliar records. | Rehearse interrupted writes, backup, concurrent changes and downgrade with disposable data. |
| `bbf57453`, `2434395d` | Separate Calendar transport and errors from provider content. Remove continuous frame logging. | Inspect actual caches, sign-out, diagnostics and performance. |
| `5964a109`, `25810531` | Give tray and History copies independent feedback and recovery choices. | Check the clipboard, menu, keyboard access and announcements with competing writes. |
| `ce40ad03`, `6b6aaf76` | Hide meeting titles by default, retire late reminders and focus safe Compose inspector actions. | After the build. Compile, observe withdrawal on sign-out and check keyboard and VoiceOver behavior. |
| `65d8e1e0` | Replace the insertion suite’s external editor with a second controlled bundle. Require exact case identities and observations from both hosts. | After the build. Check setup, both runners, missing evidence and focus on a dedicated Mac. Real editor certification stays separate. |
| `c35718c8` | Require complete waveform observations and compare accepted wording in deferred examples. Make immutable test metadata available without actor isolation. | After the build. Compile and run only when authorized. |

### Single headless build

On 2026-12-25 one authorized `xcodebuild build-for-testing` invocation returned **exit 0** for `258105316ab86d61a72bc10cb8c28a7eafc7e0c5`. The worktree was clean when compilation began. The output included the Debug executable, its linked debug library, the `CadenceTests.xctest` executable and the arm64 test-run manifest. No test process or application was launched. The [32-item ledger](cadence-product-ledger.md) identifies what remains unobserved.

| Setting | Recorded value |
| --- | --- |
| Host and toolchain | macOS 26.6.2 (25G83), Xcode 27.3 (27C47), macOS 27.3 SDK |
| Project | Tracked `Cadence.xcodeproj`, scheme `Cadence`, configuration Debug, macOS arm64, three jobs |
| Isolation | Fresh temporary DerivedData, nine matching cached dependencies, automatic package resolution and package updates disabled |
| Overrides | `CODE_SIGNING_ALLOWED=NO`, `ONLY_ACTIVE_ARCH=YES`, `COMPILER_INDEX_STORE_ENABLE=NO` |
| Excluded | Release, Intel, signing, installation, launch, tests, benchmarks, live providers, microphone, clipboard and desktop automation |

The quiet log printed nine contradictory “failed with exit code 0” messages alongside warnings. Both executable products linked and the command returned zero. This was a successful compilation with warnings. It establishes no runtime behavior. The log contained warnings at 20 distinct Swift file locations, including repeated diagnostics from generated test macros.

- The Calendar notification callback and three older SwiftUI change observers prompted reviews [38](cadence-product-ledger.md#review-38) and [39](cadence-product-ledger.md#review-39). Their corrections followed the build.
- The deprecated test-only activation option led to [review 40](cadence-product-ledger.md#review-40). The optional waveform observation, ignored validator outputs and test fixture isolation prompted [review 41](cadence-product-ledger.md#review-41). The changed sources were not recompiled.
- Other warnings concern legacy Compose intent compatibility, Foundation Models option naming, noninteractive Keychain access and an intentionally weak test reference. Keep the existing behavior until migration can be checked. A strong reference would invalidate the deallocation example.

[040](research/wispr-flow/CADENCE_COMPLETION_CHECKLIST.md#task-040) has partial evidence. [001](research/wispr-flow/CADENCE_COMPLETION_CHECKLIST.md#task-001), [041](research/wispr-flow/CADENCE_COMPLETION_CHECKLIST.md#task-041) and [151](research/wispr-flow/CADENCE_COMPLETION_CHECKLIST.md#task-151) remain open. Further verification requires separate authorization. The compiler did not evaluate standalone probes or the desktop runner.

### Document identity review

The previous 16-entry cache discarded its oldest window even when that window remained open after a file replacement. A subsequent visit could establish a new identity for stale visible text. The current reader retains that block and declines memory for an additional window if no slot can safely be reclaimed. It stops starting new retirement probes after 25 ms. An in-flight call can run longer. There is no measured latency result.

A confirmed write checks document selection again after loading the stored records. macOS focus and a filesystem commit are separate operations. The remaining interval needs observation during the signed two-document exercise.

### What the earlier refusal showed

The [document memory probe](../tools/ComposeDocumentMemoryProbe/README.md) deliberately compiled both arms for the tentative pilot. The first passed and the local model declined the second. The later first-attempt run omitted that second arm. Neither observation establishes how the current retry instruction performs. Keep the saved-fact prompt separate and compare it with the same facts and speech before changing defaults.

## Historical handoff before the integrated pass

At this handoff, integrated checks had yet to run. The table records the decisions as they stood then. For later results, see the [full hosted and interface checks](cadence-verification.md#item-041), [controlled editor rerun](cadence-verification.md#item-075) and [current checklist](research/wispr-flow/CADENCE_COMPLETION_CHECKLIST.md).

| Sections | Current source and historical evidence | Decision still open |
| --- | --- | --- |
| 1–2 · Integration and document isolation | [Ownership](cadence-session-ownership.md) and [document probe](../tools/ComposeDocumentMemoryProbe/README.md). Earlier simulated focus and real storage cover different boundaries. | Review the integrated candidate and prove the two-document workflow with actual permissions, dispatch, undo, insertion and deletion. |
| 3–4 · Editor delivery and capture | [Desktop failures](../tools/ComposeHeadless/README.md) and [editor matrix](cadence-capabilities.md#editor-delivery). Prior run passed 13 of 18. | Resolve both interventions, wrong value, foreground switch, host replacement and the independent partial TextEdit write. Measure physical input and displayed output. |
| 5–6 · Writing and personalization | [Shared instructions](../Cadence/Services/ScribeRequestPolicy.swift), [refinement](../Cadence/Services/ScribeDraftRefinementPolicy.swift) and [context compiler](../Cadence/Services/ComposeContextCompiler.swift). The previous forced retry refusal and role error remain exposed examples. | Freeze independently prepared material before any tuning. Require actual request, route, consent, fact expiry and blinded meaning evidence. |
| 7–9 · Meetings, accessibility and privacy | [Meeting evidence extraction](../Cadence/Services/MeetingSummaryService.swift), [Calendar](../Cadence/Services/GoogleCalendarService.swift), [recovery](cadence-candidate-notes.md) and [data boundaries](privacy.md). | Verify failures on disposable data, accessibility in the running app, permission withdrawal, data transfers and downgrade behavior. |
| 10–12 · Measurement and release | [Paired experiment plan](research/wispr-flow/CADENCE_COMPLETION_CHECKLIST.md#10--quantitative-acceptance) and [release process](release-checklist.md). | No integrated performance ratio or release evidence. Record a frozen source ID, signed binary, image digest and environment before drawing conclusions. |

See the [capability matrix](cadence-capabilities.md), [ownership and rollback notes](cadence-session-ownership.md) and [completion checklist](research/wispr-flow/CADENCE_COMPLETION_CHECKLIST.md). All commands below are deferred.

## Historical development branch

The earlier review covers `820cb704..ad4c208d` on `codex/cadence-document-memory`.
The [development mandate](research/wispr-flow/README.md) defines the targets.
The branch built in Debug and in the unsigned Release configuration.
The installed app remains separate. The examples below use synthetic material.

## Optimized build

At `ad4c208d`, Xcode produced a 54 MiB app on disk containing both arm64
and x86_64 executable slices. The [read-only identity check](../scripts/verify_release_identity.sh)
accepted the full development commit and rejected the GitHub baseline.
The property list had the same SHA-256 before and after both calls.
The build emitted deprecation and unused-mutation warnings. No signing,
launch, installation, notarization or distribution was attempted.

To repeat this check on a new candidate, run the following in a clean
checkout containing the packaging scripts. Use a Mac with the pinned
packages available and a separate build folder.

```sh
revision="$(git rev-parse HEAD)"
derived="$(mktemp -d /tmp/cadence-optimized.XXXXXX)"
nice -n 18 xcodebuild build -jobs 2 -project Cadence.xcodeproj -scheme Cadence \
  -configuration Release -destination 'platform=macOS' -derivedDataPath "$derived" \
  -disableAutomaticPackageResolution CODE_SIGNING_ALLOWED=NO CADENCE_SOURCE_COMMIT="$revision"
app="$derived/Build/Products/Release/Cadence.app"
lipo -archs "$app/Contents/MacOS/Cadence"
scripts/verify_release_identity.sh "$app" "$revision"
```

## Finish interrupted dictation

If recognition falls too far behind, Cadence keeps the continuous part
of the recording it could process and marks the transcript as incomplete.
It skips automatic insertion. Open the local copy, choose **Record ending**
and review the new words before choosing **Append**. This changes only the
editable copy. The missing audio cannot be reconstructed.

The [coordinator checks](../CadenceTests/DictationCoordinatorTests.swift)
use simulated audio. They cover recovery and cancellation without measuring
how often a real microphone session encounters an interruption.

## When only the beginning reached the editor

A recording can be complete even though insertion stopped. For example,
Cadence tried to type “Meet Jo at noon.” but the editor shows only “Meet Jo”.
Open **Find where typing stopped** in the saved or temporary result and
enter “Meet Jo”. Preview and copy “ at noon.”, including the first space.
The search stays within that transcript. If the phrase repeats, include
more of the preceding words. This action never types or sends anything.

The [delivery checks](../tools/ComposeHeadless/README.md#focus-changes-during-cursor-reads)
also simulated a cursor reply from an editor that lost focus during the
read. Dictation withheld the next batch. Compose with original-cursor
protection blocked the first write into a different field in the same app.
A late switch after validation can still race with queued keystrokes.

## When a supporting fact expires

A fact can expire while the local provider is writing. Cadence now checks
the deadline before dispatch and requests cancellation at the earliest
included expiry. In a simulated delayed response, review cleared before
the provider returned. Its late answer never reached the editor. The
[privacy guide](privacy.md) describes remaining scheduling limits.

## One rewrite with less context

Say “Ask for an update on SwiftUI and the refund.” In this example the
session and saved memory both say the SwiftUI project is delayed. The
session also says the refund needs approval. Saved memory says the refund
is delayed.

Previously, removing two distinct facts required two successive generations.
In the new inspector, select the project delay and approval requirement,
then regenerate once. The duplicate counts as one choice. The new request
contains only the refund delay from memory. Both saved records remain
available for later use. Excluding facts affects future requests and cannot
recall text already sent to a provider.

The [coordinator check](../CadenceTests/ScribeCoordinatorTests.swift) inspected
the actual request assembled for a simulated provider. It counted one initial
draft and one rewrite. A stale selection after a manual edit and a selection
containing an unknown ID sent no requests. Nothing reached an editor.
This checks request construction and state transitions. Visual layout,
interaction time and generated prose still need separate evaluation.

To reproduce, follow the [headless Debug build instructions](../tools/ComposeHeadless/README.md)
through the build step and run this focused command in the same shell.

```sh
nice -n 15 bash tools/ComposeHeadless/run.sh --no-parallel \
  --filter oneRewriteOmitsSelectedFactsAcrossStoresAndRejectsStaleEdits
```

## What else changed

| Journey | What to review | Evidence and limits |
| --- | --- | --- |
| Dictate | Prepare shortcuts while recording, reuse eligible quiet endings and recover unsent words after interrupted delivery. | [Audio and shortcut probes](../tools/DictationPauseProbe/README.md) isolate individual stages. Pause transcription starts off. |
| Compose | Compare versions, restore a draft, edit in place, retry a failed refinement or keep the original words. | [Service checks](../tools/ComposeHeadless/README.md) use simulated speech, providers and editors. An uncertain write must never trigger an automatic second paste. |
| Remember | Review scope and expiry, correct a unique phrase or forget one saved fact and its correction history. | [Privacy rules](privacy.md) separate permission to save from permission to use facts in local writing. Exclusion from a rewrite leaves storage untouched. |
| Follow up | Combine selected meeting passages while retaining the evidence for each. | [Meeting checks](../tools/ComposeHeadless/README.md) exercise local source validation. They do not measure real recording quality. |

## Measurements that changed decisions

* **Drain queued audio in batches.** In the [synthetic burst comparison](../tools/DictationPauseProbe/README.md#draining-a-backlog-after-a-stall),
  a 192-buffer backlog took 0.595 ms at the median, down from 3.567 ms.
  A single buffer took 56.1 µs, up from 49.2 µs. The decoder received the
  same samples in all 300 pairs. The timer excludes speech recognition,
  display and insertion.
* **Prepare shortcut matchers early.** On an M1 Pro, 100 warm pairs with
  50 synthetic shortcuts produced identical bytes. Median expansion fell from
  24.440 to 0.115 ms and p95 from 25.324 to 0.149 ms. Preparation itself is
  outside the timer. Reproduce with `bash tools/DictationPauseProbe/shortcuts.sh`.
* **Keep Llama 3.2 3B Instruct experimental.** In the [two-message local comparison](../tools/ComposeDocumentMemoryProbe/README.md#local-llama-comparison),
  the 4-bit MLX conversion took 2.412 and 0.841 seconds versus Apple's 8.927
  and 9.989 seconds. Llama changed the meaning twice. Apple's drafts preserved
  both examples. A shorter instruction fixed the schedule but still turned a
  tentative Friday pilot into a Friday status update. Both compact outputs
  passed automated checks. These single calls exclude model loading and do
  not establish typical speed or general accuracy.

## Release decision and recovery

This historical decision remains a development hold. The [desktop run at that revision](../tools/ComposeHeadless/README.md)
passed 13 of 18 cases. Two runs required intervention, one value mismatched,
the foreground app changed unexpectedly once and one host identity changed.
A separate TextEdit trial delivered only a prefix before a successful retry.
Headless results leave these failures open. Do not run desktop automation
on an occupied Mac.

The next integration experiment belongs in a dedicated, authorized Mac
session. Compare the original and revised builds on the same short message,
verify the entire resulting text and destination independently, then change
focus during delivery and check for duplicate or misplaced text. Record
abstentions and recovery time. End-to-end p95, manual correction rate,
energy and the mandate's reliability target remain unproven.

For source rollback, use a separate checkout at `820cb704` and a fresh
build directory. Keep experimental data separate from the installed
profile. No downgrade of saved records has been established. For a narrower
rollback, revert `e1187cd8` to restore one-at-a-time exclusion without a
storage migration.
