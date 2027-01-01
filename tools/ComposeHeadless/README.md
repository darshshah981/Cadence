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

The original native and web run passed 13 of 18 cases. Two safety guards, a value mismatch, a foreground timeout and a changed host identity failed. A real TextEdit trial also returned only a prefix. The [signed replay](../../docs/cadence-editor-replay.md) covers those five setups and both forms of interrupted TextEdit delivery with independent readback. The two old guard labels do not establish human intervention. Desktop checks still require permission to take focus.

If the caret check causes spurious recovery, revert the commit adding this check and its probe together. Keep the separate foreground checks. No persistent format changes or data migrations are involved.

## Voice revision safeguards

Run the command above with `--filter ScribeDraftRefinementPolicyTests` to isolate the production validator. The coordinator test `unsafeStyleEditLeavesCurrentVersionAvailableForCorrectionAndUndo` also exercises simulated recording, generation, refusal, a new correction and undo.

For example, start with “Maya, the pilot budget is at most $500 per month.” Ask for “Shorter.” A candidate saying “at least $500” leaves the original in review. “Change $500 to $650” can then produce a new version. Undo restores $500. No rejected version enters the next request.

A prompt alone leaves the model responsible for noticing its own mistakes. A second model would add latency and another failure point. Cadence instead checks ordered figures, weekday names and common English qualifiers locally before accepting a style edit. It checks the current version so earlier corrections remain in effect. It keeps existing recipient and literal checks first. Nothing new is persisted or sent to a provider beyond a fixed style instruction.

The original validator accepted 59 of 60 deliberately misleading candidates across four instructions. The regression suite adds four weekday-order cases. This is a development set with synthetic candidates, not an independent model-quality estimate. Unrecognized requests, spelled-out quantities, uncommon units and changes in which words a negation modifies remain limitations. A conservative refusal can also reject harmless paraphrases. Reverting the revision guard commit requires no data migration.

## Compare a draft with the transcript or an earlier version

Choose **Compare with transcript** to see the current draft alongside the original processed transcript, even before the first refinement. The transcript can include spoken instructions. It stays in the active review session and the comparison makes no provider request. This control is hidden for selected-text rewrites, persistent memory commands and unchanged transcripts. Copy and Insert still use the current draft.

After accepting a voice refinement, choose **Show changes** in Compose review or use **Refine** and say “Show me what changed.” The current version comes first. Additions are underlined and deletions in the preceding draft are struck through. The comparison is local to the active revision session. It neither requests another rewrite nor grants authority to insert the earlier version. Undo still restores that version explicitly.

After two edits, choose **Earlier drafts** to compare with an older retained
version. In local voice refinement, say “Compare with the first draft” or
“Compare with draft 2.” References use the original draft numbers. Only
the current branch is available, with up to eight versions including the
current draft and any redo versions. A request for a missing draft leaves
the current text unchanged. Undo and redo stay separate from comparison.

For example, start with “Hi Maya, the budget is $42.50 for Friday.” Edit
the amount to $76.25, then change the greeting and day. Compare with draft
1 and select only the amount in **Choose changes to restore** in the notch.
**Review selected changes** opens “Hello Maya, the budget is $42.50 for
Monday.” Confirm that the earlier amount still makes sense before saving.
Insert is disabled during editing. Undo after Save returns to the
$76.25 draft. The headless filter
`compareOlderDraftRestoresOnePassageWithoutDispatchOrLosingNewEdits`
checks this merge, an unavailable reference and a stale redo destination
with a simulated provider and editor. It does not measure usability.

The prototype compares the underlying UTF-8 of word and punctuation tokens while keeping extended grapheme clusters intact. This avoids asking a model to describe its own edits. Up to 256 tokens per side use the standard collection difference. Larger inputs use a bounded Myers search for up to 48 token insertions and deletions in total, with at most 32,768 token comparisons. Each side is limited to 8,192 tokens and 32 KiB of UTF-8, with up to 8 KiB per token. Exceeding any budget shows both complete versions without partial highlights or restoration controls. Show changes defaults to the immediately preceding accepted version. Earlier drafts lets you pick a more distant reference. Undo changes that pair and invalidates clicks for the superseded version. A comparison cannot recover a discarded session.

The headless cases cover speech routing, stale controls, cancellations, undo, copy source, insertion, diacritics, emoji, CJK text and the large-input fallback. For a future supervised usability trial, alternate the comparison view and manual review of the same synthetic edits in counterbalanced order. Include inserted negation, punctuation, a changed amount, a removed sentence and an unchanged control. Measure time to identify the edit, missed changes, accidental insertions, and reviewer confidence. Check the smallest notch and panel sizes, keyboard access and VoiceOver. This trial requires a dedicated desktop session. Keep the feature experimental until it shows a reliable benefit. Reverting the comparison commit restores the prior review controls without a migration.

## Restore figures across revisions

The Compose notch offers **Review earlier numbers** in an editable draft
comparison when a matching set of figures differs. The action opens an
inline preview. Saving it creates a manual revision. Cancel leaves the
review intact. A comparison against the raw transcript never offers this
action. For the headless replay, use
`--no-parallel --filter cloudDraftReviewsEarlierNumbersLocallyAcrossReorderedSentences`.
It uses a simulated OpenAI destination and the production review model.
No app, credentials or network access are needed. The replay checks that
the price and seat count follow their labels across reordered sentences.
A price-only preview restores $1,250.50 while keeping eight seats. Closing
the preview leaves the draft intact. Empty and unknown selections fail.
The replay then restores both figures, checks that Undo recovers the complete latest draft and that a stale comparison
cannot open an edit after switching to the transcript.

In a local draft with two accepted versions, choose Refine and say “Keep the exact numbers from the last version, use the shorter opening, and show me what changed.” A shorter form is “Restore the figures from the previous draft.” The result opens in comparison view. It still needs review before insertion. Undo returns to the exact version immediately preceding the merge.

| Version | Synthetic example |
| --- | --- |
| Earlier | Hello Maya, here is the latest update. The cap is $1,250.50 per month. We need 12 seats. Thanks. |
| Current | Hi Maya. The cap is $900 per month. We need 8 seats. Please reply. |
| Merged | Hi Maya. The cap is $1,250.50 per month. We need 12 seats. Please reply. |

“Previous draft” means the immediate predecessor in this session, including after Undo. To reach further back, say “Restore the figures from draft two” or “Keep the numbers from the first draft.” The requested number must refer to a retained version before the current draft. Comparison uses the same numbering. A new edit after Undo discards later versions without reusing their numbers.

The headless check `numberedFiguresSurviveBranchingWithoutReusingDiscardedDrafts` discards draft 2, creates drafts 3 and 4, and confirms that asking for draft 2 leaves draft 4 unchanged. Restoring from draft 1 brings back the $500 cap and shorter greeting, retains the latest request for a reply, and opens the comparison against draft 4. Undo recovers draft 4. The only writing request is the initial draft.

Each numbered sentence must have a unique counterpart with identical nonnumeric bytes. This permits reordering while keeping each value with its label. A positional substitution could swap the seat count and price. Asking the writing model to combine drafts would expose the prior version to another generation and make exact reproduction uncertain.

At `f235852`, “Hello Jo, the pilot was cancelled. The cap is $900.”
became “Hi Jo. The cap is $500.” when the user requested a shorter opening
and an earlier cap. The cancellation disappeared. Replay with
`--draft-only --no-parallel --filter shorterGreetingKeepsCurrentDecision`.
The expected wording is “Hi Jo, the pilot was cancelled. The cap is $500.”
This preserves introductory phrases even when they contain no decision.

The command is deliberately conservative. Reworded labels, changed units, missing or duplicate numeric sentences, links, common code identifiers and ambiguous requests can require a direct correction. For a shorter opening, Cadence compares the greeting words for the same recipient. It keeps the current name, punctuation and everything after the greeting. The check is English-oriented and limited to 8 KiB per version. Review the result carefully, particularly if the surrounding context has changed. The comparison does not establish that an old amount is still appropriate.

The coordinator tests use synthetic speech and a provider double. The first two generations create the versions. The local merge must make zero additional provider calls, add exactly one undoable revision and leave the editor untouched. A refusal must retain the existing history. No persistent data changes are required to revert this increment.

## Dictation without a desktop

Pass `--dictation-only --no-parallel` to compile just the dictation coordinator and early decoding cases. The fixture replaces the live HUD with a no-op presenter and isolates hint and personalization settings in a temporary defaults suite. The clipboard double counts writes without accessing the system pasteboard. The empty-selection sentinel also counts reads so even a discarded clipboard lookup fails the test.

The regression baseline overwrote the newer clipboard for all three automatic-copy routes. The tests cover changes during startup and recording, a fresh next session, explicit user copying, secure targets and disabled shortcut expansion. A simulated secure role cannot establish how every app reports its password fields. The cost of the extra Accessibility metadata checks still needs measurement during a dedicated interactive session.

## Return after dictation

The initial simulated editor accepted a Return after each of four changes during insertion. These included a different app, another editable field in the same app, a secure field and an unknown target. A shortcut expansion could also create a command. The coordinator tests exercise these transitions with event and field doubles. They verify the one allowed text post separately from the later Return. They also cover a real spoken trigger after a shortcut payload, missing identity and command preference changes. All use synthetic transcripts.

The field and window references have the lifetime of the pinned target. Reusing the initial secure-field inspection avoids a second independent capture for the pin. When the field cannot be pinned, ordinary dictation retains its existing fallback behavior and Return is withheld. This preserves editors with limited Accessibility support. A live editor may replace its Accessibility objects while accepting text, which can cause a conservative refusal. A desktop trial still needs to measure that rate, the extra focus-query time, and whether the editor actually accepted all text. Use only disposable offline editors in an approved session. Never exercise Return in a live conversation.

## Interrupted Unicode insertion

Use the normal headless command to cover both Dictation and Compose. The
dictation-only option also includes event construction and simulated posting
tests. The tests construct keyboard events in memory and use a recording
double for delivery. No events are posted to the desktop.

In the original simulated field switch after 16 characters, all remaining text
was posted and the completion sound fired. The regression requires the first
16 only, a retained full transcript, an interruption message and no completion
sound. A Compose case changes foreground after a line break and checks that
the next line is withheld and a second attempt cannot replay the prefix.

The interval trades query cost against the unchecked span. It is provisional.
For a dedicated future desktop trial measure focus-query time, p95 insertion
time, partial output and wrong-field writes at several offsets inside each
group. Include editors that rebuild Accessibility wrappers after a newline.
Do not infer zero wrong-field writes from the simulated boundary tests.

## Microphone interruptions

The simulated capture services can signal a hardware interruption without
accessing a microphone. Dictation tests cover a competing shortcut release,
duplicate signals, draining queued samples, a phrase ending in “press enter”,
and a late callback after the next recording starts. Compose tests cover
ordinary and words-only review, a saved-memory command and an interrupted
revision. These tests exercise the coordinators and per-recording signal.
They do not exercise AVAudioEngine or establish hardware compatibility.

For a separately authorized device trial, record synthetic speech and disconnect
the active USB microphone mid-sentence. Check that Dictation offers Copy Last
without typing, sending Return or changing the clipboard. Repeat in Compose
and verify no generation starts. Interrupt a refinement and verify the original
draft remains. Reconnect, record again and verify the new recording contains
only new audio. Repeat with a Bluetooth route change. Record device and OS
versions and outcomes without collecting speech or editor contents.

## Correct one value by voice

In an eligible local Compose review, say “Change Thursday to Friday” or
“Replace €1,250.50 with €1,249.99.” A successful edit opens the comparison
with a new revision. Say “Undo” to return to the preceding draft. Neither
step inserts text or changes saved facts. The command is only interpreted
during Refine. Inline speech in the original request follows the existing
drafting path.

A general model rewrite can handle “move both dates back a week,” but
it can also change unrelated prose. For an explicit single substitution,
the local editor checks the current version and target, requires a unique
standalone value of the same kind, splices the original text, then runs
the ordinary revision validation. Ambiguous matches keep the accepted
version. Other instructions still use the usual refinement path. This
English grammar covers weekdays, numbers, percentages and selected currency
symbols. It does not convert units, reconcile a weekday with a calendar
date, or infer which occurrence the user meant.

To reproduce the request-count comparison, run the headless suite with
`--filter spokenComparisonNeverDispatchesOrCreatesAnotherVersion`. Compare
with commit `8babd89` in a separately built checkout. The simulated sequence
composes a $500 cap, changes it to $650, compares versions and inserts the
accepted draft into a fake editor. The original test required two provider
requests. The local edit should leave only the initial request. This
measures dispatches, not on-device model latency or recognition accuracy.
The implementation uses the existing session store and needs no migration.
Reverting this change restores model-based refinement for these instructions.

## Corrections in the original request

Use `--filter supersededSpokenValuesCannotReachReview` to reproduce the
provider-output challenge against a simulated workshop notice. In the
baseline at `24ad138`, five incorrect responses reached review. The cases
cover a stale weekday, a stale fee, a tenfold fee, an omitted fee and a
repeated correction. The positive control in
`correctedDraftKeepsOriginalSpeechAndGuidesTheProvider` requires a faithful
draft to reach review with the original recording transcript still available.
A separate retry case checks that no second microphone session is needed.

The direct Compose compiler adds the final recognized values to the writing
request. A prompt alone cannot ensure compliance. Before exposing the draft,
the coordinator checks the ordered values within each recognized category
present in the spoken request. All supported currencies share one ordering
check, while a spoken repair still requires matching currency symbols.
For example, “The workshop is Wednesday, actually Thursday, and the fee is
$45, sorry, $55” permits Thursday and $55. It leaves the literal transcript
alone. A mismatch offers retry or local review of the original words.
Selected-source rewrites, dictation, stored facts and spoken revisions have
independent rules. Reverting this change requires no data migration.

At `87c5087`, retrying a rejected correction sent identical writing input,
including the superseded weekdays and price. Run
`--filter 'correctionRetryCompilesOnlyFinalTermsAndNeverReplaysRejectedText|correctionRetryChangesOnlyTheRepairedSpans'`.
An explicit retry after a correction mismatch now recompiles a temporary
copy of the spoken request with each recognized repair chain collapsed to
its final value. “Tuesday, actually Wednesday, sorry Friday” becomes
“Friday”. “At most $500, actually $650” becomes “at most $650”.
The same word elsewhere stays intact. The original transcription remains
available for recovery and still governs validation, permissions and
document fact selection. Rejected output never supplies retry instructions.
Selection rewrites and ordinary retries retain their existing paths.

The simulated provider demonstrates changed request contents, a fresh
attempt binding, one recording and no automatic insertion. Whether this
improves real model success requires a matched evaluation. The user must
choose Retry, and another rejected result still offers original words.

At `4e9d45e`, correcting only the weekday allowed a $55 fee to become $550
in review. Five additional synthetic responses passed with an omitted or
changed tax, a changed hour, swapped prices or an extra price. Run
`--filter 'weekdayRepairCannotChangeTheUncorrectedFee|inlineRepairPreservesOtherSpokenTerms|priceCorrectionKeepsTheUnchangedAppointmentAndDeposit'`
to check rejection, recovery from the same transcript, and the reverse
case where a price correction must keep the appointment intact.

At `d813eee`, “$1 million, actually $2 million per year” allowed a draft
saying “$2 per year” into review. Replay with
`--filter 'correctedBudgetCannotLoseItsMagnitudeOrBillingInterval|correctedPricesProtectMagnitudeAndRate'`.
The simulated provider first drops the scale and then changes the billing
period. Only the third answer, “$2,000,000/year”, should reach review.
All three attempts share one recording.

The price check compares exact decimal digits with a power of ten, currency,
billing interval and unit. For example, $1.25M per seat per month and
$1,250,000/month/seat compare equally. A changed seat count elsewhere in
the sentence is outside this check. The grammar assumes English grouping
and decimal separators, recognizes thousand through trillion and common
K, M, B and bn suffixes, and requires a currency symbol on each price.
It does not infer exchange rates, unstated units, or equivalence between
different billing periods.

At `716e7ad`, “at most $500, actually $650” let “at least $650”
reach review. Replay with
`--filter 'correctedFiguresKeepTheirOwnLimits|correctedSpendingLimitCannotBecomeAMinimum'`.
A bare replacement inherits the preceding price or percentage limit. An
explicit replacement limit wins and carries through further corrections.
The provider reminder includes the final limit. The local check keeps strict
and inclusive comparisons distinct, so “under” cannot become “at most”.
A mismatch offers the original words and retry without recording again.

This check covers nearby English prefixes and comparison symbols. It can
reject a valid paraphrase that moves the limit after the amount. It cannot
infer conditions elsewhere in a sentence or prove that the speaker's
intent was correctly transcribed.

The three clock cases can be replayed with
`--filter 'correctedClockTimesKeepMinutesAndDayPeriod|clockRepairsRejectMalformedOrEmbeddedTimes|correctedAfternoonAppointmentCanRetryWithoutRecording'`.
At `85ed860`, a correction from 14:00 to 15:30 let 3:30 AM through to
review. The same validator also read the tail of the malformed time
“15:05 PM” as “5 PM”. The retry case requires the revised provider request
to keep 15:30, accepts 3:30 PM and verifies one simulated microphone start.

This English check recognizes weekday names, explicit AM/PM times, two-digit
HH:mm times, numeric percentages and amounts marked with $, €, £ or ¥.
It treats a leading zero as an explicit 24-hour format. For 10:00 through
12:59 without an AM/PM marker, it requires the original time spelling.
It skips bare single-digit times and avoids treating pairs of unsuffixed
times as clock corrections in requests mentioning scores, ratios, timestamps,
timecodes, chapters or verses. It cannot establish timezone equivalence.
It skips protected literals
and several quotation and contrast forms. Equivalent paraphrases, reordered
facts and values added from document memory can cause conservative refusals.
Matching the values cannot prove their roles, polarity, or factual accuracy.
Use fresh human-graded examples to evaluate those separately. Synthetic
outputs measure the decision to accept a response, not speech recognition or
the frequency of mistakes from a live model.

## Meeting follow-up from a selected transcript passage

Run `bash tools/ComposeHeadless/run.sh --meeting-only --no-parallel` with
the same derived-data setting as above. The replay test creates a temporary
synthetic CAF file and uses an injected decoder. No personal recordings,
microphone, model, clipboard access or windows are needed.

In the optional meeting workspace, search the Transcript tab for “Friday”.
Choose **Draft follow-up** under a block and select “We might pilot on
Friday.” A preview asks what was decided and what remains open. It quotes
the sentence exactly, cites the recording and audio range, and identifies
a user-applied speaker label or marks the speaker unconfirmed. Check the
quote before choosing **Copy draft**. This does not send a message.

To keep related qualifications together, choose **Add to follow-up**.
Use **Change passage** or search another block to add “No launch was
promised.” Expand the follow-up at the bottom of the transcript. Verify
both quotes, each source range and the order, then choose **Copy follow-up**.
Previously the two passages required separate copies and manual assembly.
Each retained quote with verified audio windows can be played separately.
The draft holds at most six passages. Removing a quote frees a slot.

Use `--meeting-only --no-parallel --filter 'editedFollowUpMovesEvidence|combinedFollowUpKeepsQualifications'`.
The editing check supplies a multiline opening, reverses two quotes, and
compares the assembled text with the exact opening and both cited passages.
It checks that a blank custom opening prevents copying and that clearing
the last quote restores the suggested question for the next draft.

The headless filter `combinedFollowUpKeepsQualificationsAndRejectsStaleEvidence`
combines two passages with a third from a different speaker. Renaming the
speaker invalidates the entire copy until the reviewer accepts a verified
label or removes the stale quote. The filter
`reviewedSpeakerUpdatePreservesOpeningAndRejectsStaleOrChangedEvidence`
checks that correcting Mira to Meera retains the custom opening and exact
tentative wording. A second rename before acceptance rejects the old
preview. Altering the underlying speech prevents a label-only update.
This checks the text and source policy without opening a workspace,
playing audio or touching the clipboard.

A whole-meeting summary can lose the connection between an individual
claim and its source. This flow starts at a transcript block and only
includes explicitly chosen passages. The final transcriber retains a
single transcript block. With valid chunk timing, a passage cites the
covering audio windows. Without it, the citation uses the full block. Live drafts and conflicting
versions are marked. A collapsed run refers to its first source segment.
Sentence boundaries may be imperfect, particularly in unpunctuated speech.
Use **Show all** to inspect other passages when search filters the choices.

The source is checked again against the selected note when copying. Tests
exercise speaker edits, identical text in another meeting, repeated IDs,
Unicode changes, recording replacement, reversion, missing metadata,
JSON round-trip and preservation after an invalid final pass. Earlier recordings without
timing continue to use the original block. Revert the timing change to drop
precise citations without migrating notes. The meeting feature stays disabled by default.
Window layout, keyboard navigation, VoiceOver and clipboard integration
still need a separately authorized interactive session.

### Timing decision and reproducible comparison

Splitting a final transcript at audio chunk boundaries can split sentences,
change summary inputs and complicate speaker edits. Instead the final replay
keeps one segment and adds an optional array of UTF-8 offsets and seconds.
WhisperKit's VAD chunk start offsets already refer to the processed audio.
The next chunk start bounds the current chunk. The last ends at the processed
sample count. Leading frames removed by the silence trimmer are added back.
The mapping is retained only when the complete reconstructed text matches
the cleaned transcript byte for byte. No extra decoding pass is required.

Run the meeting-only suite and inspect
`repeatedQuotesAndSentencesAcrossChunksUseTheirOwnAudioWindows`. The fixture
has two occurrences of “Same words.” and one sentence spanning two chunks.
The two occurrences resolve to 00:01–00:22 and 00:46–01:02 respectively.
The spanning sentence resolves to 00:01–00:47. The ranges round outward.
The test uses supplied offsets. It does not measure transcription accuracy
or guarantee the model attributed words to the right audio. The
[offline timing probe](../MeetingTimingProbe/README.md) checks the saved
audio and frame selection against known utterance times with the actual
local model. The meeting-only tests inject a silent playback sink to check
capture preemption, stale completions and recording ownership. To roll back
playback, remove its control, player and pre-capture callback. The note
format and window citations remain independent of the player.

## Dictating a shortcut as text

Use the background runner with `--dictation-only --no-parallel` for command,
replacement and punctuation checks. The full runner additionally checks the
compiled Compose provider input. At `f71277c`, simulated Dictation expanded
the shortcut in “Write the words quick note then press enter” and posted
Return. In a second case, it expanded the same trigger inside a quote,
inline code, an email address and a URL.

The new checks require a single literal insertion and no Return in the
first case. In the second, only ordinary prose occurrences may expand.
The provider test checks the system message, user message and optional
prepared draft for the synthetic shortcut body. The regression suite also
checks contractions, Unicode quotes, file paths, flags, custom Return
phrases and a closed quotation followed by a real command. Filler cleanup
retains “I mean” between corrected dates.

The matcher uses ranges in the current transcription. An unterminated
quote or a spoken literal cue can suppress a later shortcut in the same
recording. Use a separate recording for a command in that case. These
rules depend on recognized text and cannot guarantee the recognizer kept
the cue or punctuation. They do not change the user's saved shortcuts.

## Cursor movement and spoken Return

At `8963a93`, a stable editable field without cursor metadata received both
“Review this” and Return. The fake also observed a completion sound request.
Reproduce with `--dictation-only --no-parallel --filter 'spokenReturnNeedsCursorEvidence|trailingPressEnterCommandIsRemoved'`.
The corrected path posts the words once, marks Return skipped and gives no
success cue. The second example confirms that an editor reporting the
expected cursor still receives the requested Return.

In the background runner, use `--dictation-only --no-parallel`. At
`6ccd2c6`, the same-field simulation posted the pending transcript and
updated the clipboard after a caret move, a new selection or loss of
range metadata. An insertion that advanced just two of eight UTF-16 units
also posted Return. The regressions require no automatic effects after
a range change before insertion and no Return following incomplete typing.
The transcript remains available through Copy Last.

Capturing the range after model startup would miss a selection change
during that wait. Cadence samples the range with the original field before
startup instead. This adds a local Accessibility lookup with a 10 ms
messaging timeout. Delivery checks the cursor after each batch and at the end of insertion.
When an editor lags, the first retry waits 2 ms. Dictation retains its 80 ms
polling deadline. A requested Return requires another check after verifying
the target. These are provisional
settings. The deadline does not bound time spent in a stalled system call.

A pasted emoji can contain several Unicode scalars and UTF-16 units. The
expected end uses UTF-16 length and the original selection start. An
unchanged range does not establish text equality. No selected text is read.
The simulation checks controller behavior, including stale ranges,
replacement, delayed advancement and a second focus change. An authorized
desktop session is still needed to measure device latency, platform range
support and false skips in editors that transform text.

### Focus changes during cursor reads

A field can answer an Accessibility request after another field has gained
focus. A correct offset from that old field must not release the next batch.
Dictation checks the field after a successful range read and again after a
clipboard backup when a field was pinned. For ordinary streaming batches,
one of the two existing identity checks now follows the cursor read.
Compose with original-cursor protection enabled also revalidates the field
after the final cursor check before posting.

Use the existing Debug build and derived data settings with this focused
runner. It compiles only the delivery suites and uses injected targets.

```sh
bash tools/ComposeHeadless/run.sh --delivery-only --no-parallel \
  --filter 'staleCursorReplyCannotReleaseTheNextBatch|composeRejectsSameAppFocusChangeDuringFinalCursorRead|delayedCaretKeepsEveryBatchInOrder|composeCursorGuardChecksUnicodeProgressAndStopsAtChangedCaret'
```

The simulated dictation stopped at the 16-character prefix. Compose posted
nothing after a same-process field change. In the delayed success case all
16 batches arrived in order with 32 range reads. These checks cannot detect
a switch that happens after the last check or recall queued keystrokes.
They do not establish live editor reliability.

## Cancelling dictation

Run `bash tools/ComposeHeadless/run.sh --dictation-only --no-parallel` after building. The coordinator tests suspend target lookup, engine startup, decoding and destination verification. They resume old work after cancellation and check microphone starts, history, clipboard ownership, typed text and the next recording.

The menu uses the same session ID from startup through finalization. A cancellation invalidates that ID synchronously. The owner of a pending start finishes cleanup when the suspended operation returns. This prevents a late result from opening the microphone or clearing a newer session. It also means an unresponsive startup dependency can delay a retry. Simply cancelling a Swift task would rely on every dependency cooperating. Once insertion begins, the menu withdraws cancellation because the editor may already have accepted text.

The next-key preference applies to toggle recording, including setup. An ordinary key during setup cancels the pending start. During recording it finishes the current dictation. Hold-to-talk keeps its release behavior. No new keyboard monitor or stored preference is required. The simulated checks do not establish live menu accessibility or OS event ordering.

## Dictionary scope and spelling

In Settings → Dictation → Dictionary, select **Add a spelling**. Enter “CShell” as the preferred spelling and “sea shell” as the spoken form. Choose an installed app by name to limit the spelling to ordinary dictation in that app. Leaving the destination unset applies the spelling globally, including Compose. App selection only sets the dictionary scope. It does not change application writing preferences or grant screen or field access.

The form checks the current dictionary at save time. An existing spoken form can have a different spelling in another app. Conflicting spellings for the same destination and duplicate entries are rejected. To change an existing spelling, edit its line under **Custom words**. The text format remains available for bulk edits and multiple spoken forms. For example, try these lines with “use sea shell”.

```text
seashell: sea shell
[app=com.openai.codex] CShell: sea shell
[app=com.apple.dt.Xcode] ShellKit: sea shell
```

Ordinary dictation into the captured Codex app produces “use CShell”. Xcode gets “use ShellKit”. A different destination or clipboard-only recording gets “use seashell”. The identifier must match exactly. This only controls spelling. It cannot identify a project or conversation, confer permission to read a field or authorize delivery. Compose and unscoped speech hints receive only global dictionary entries. Remove a prefixed line to undo that override. Remove the prefixed lines before opening these settings with an older build that lacks scope parsing.

The previous implementation repeatedly searched already edited text. With “Project Atlas: project at last” and “Atlas Labs: atlas”, it produced “Project Atlas Labs” from “project at last”. The matcher now applies one left-to-right pass over original prose, choosing the longest match at each position. An app-specific mapping takes priority over a global mapping for the same spoken form. Equal-priority conflicts leave that form untouched. Literal spans and identifiers remain protected.

Reproduce the focused checks with `bash tools/ComposeHeadless/run.sh --dictation-only --no-parallel --filter 'Vocabulary|vocabulary'`. The 500-entry case checks output across overlapping numeric labels, Unicode boundaries, currency, quoted text and paths. Its runtime includes dictionary construction and test overhead. It does not measure microphone latency.

## Dictation delivery feedback

The dictation-only runner includes the HUD state model and timing tests. These use in-memory presentations and simulated clocks without creating a window. In the original six-case replay, partial output, a selection that never moved, missing range metadata and an unrelated field with a plausible cursor all produced incorrect success feedback. The revised coordinator checks the original field and the expected collapsed UTF-16 offset. It tolerates a delayed cursor for up to 80 ms of polling, subject to Accessibility call and scheduling latency. The simulator exercises delayed and immediate complete writes, including an emoji and a replaced selection.

If an editor initially omits its range, Dictation can recover a stable, empty cursor from the same field while listening or immediately before typing. A timeout requires a real position. When the editor supplies no position and ownership checks pass, a single completed delivery attempt shows **Keys sent**. Losing a previously observed range stops further typing and shows a warning. Both preserve Copy Last. Equal-length substitutions remain undetectable. Verify actual character equality separately with disposable synthetic content in an authorized interactive session. No editor value readback is enabled by this change.

### Recovery after the HUD disappears

History now preserves a notice for an interrupted recording, a blocked write, a clipboard-only result, an uncertain insertion or a skipped Return. A blocked write can be copied directly. When insertion is uncertain, check the original editor before pasting to avoid duplicating a prefix. The notice describes the original attempt and does not assert that the clipboard still holds the text. A missing notice on an older entry says nothing about delivery.

The coordinator still saves words before attempting insertion. A subsequent notice updates only the matching session in existing history. Deleted rows stay deleted. The optional code adds no editor text or target identity. Markdown exports retain the warning and Copy Last uses only the transcript. Earlier builds ignore the extra field. Unknown future codes do not prevent opening the history.

Run the dictation-only suite with `--filter 'interruptedSpeechIsRecovered|externalAppWithoutEditableFocus|unknownCustomEditorBacksUp|focusSwitchBlocksInsertion'` for the simulated recovery paths. These checks use a fake clipboard and no editor windows.

### Cursor movement during a long write

Run the dictation-only suite with `--filter 'streamingDictationCannotFollow|editorCannotRewind|stableCheckpoints'`. The simulated poster moves the cursor after a 16-scalar prefix beginning with an emoji. That prefix occupies 17 UTF-16 units. Before the fix the remaining words were posted in all five unsafe cases. Now a cursor jump, a new selection, a missing range or stalled progress stops the remainder. Stable and delayed updates finish. A separate replay rejects movement behind an already observed position within the same batch and across batches.

The check uses existing range metadata for ordinary dictation. It cannot revoke already queued events, detect every movement between observations or protect editors without range support. Compose keeps its separate field and selection validation. Each batch can wait for up to 80 ms of polling plus scheduling and Accessibility calls. Latency on real editors remains unmeasured.

Dictation and selected-text replacement share the same cursor rules. An
original selection can stay visible until it collapses. If the selection
reappears, delivery stops even when the insertion point had only reached
the beginning of the range. Both paths check immediately, then after 2 ms
if needed. Subsequent waits spread the remaining 78 ms across at most nine
more checks for Dictation and four for selection replacement. The latter
also keeps its 200 ms overall budget for asynchronous Accessibility reads.
Neither path reads document content to track cursor movement.

Run the headless filter `delayedCaretKeepsEveryBatchInOrder` with
`--dictation-only --no-parallel`. The synthetic editor reports one partial
cursor position per batch followed by the expected position. A 256-scalar
message with 16 emoji took 155.75 ms on the previous Debug build at
`07c0c15` and 46.87 ms with earlier polling. Both runs took 32 range reads
after capture and posted the same message. These are single observations
of a simulated editor that catches up on the next read. A real editor may
need more time and additional reads. The test does not measure operating
system event delivery or establish that the editor accepted the text.

### Compose selection replacement

The opt-in TextEdit rewrite now checks each batch against its original selected range. Run the full headless runner with `--no-parallel --filter 'replacementRejectsARewoundCursor|composeRechecksFocusAfterSuspendedProgress|selectedReplacementChecksProgress'`. The previous final check accepted offsets 7, 4, 8 for a five-unit replacement starting at 3. It now stops at 4. The controller also rejects regression behind a previously acknowledged batch, even if a later observation would match.

The coordinator replay covers delayed progress, a jump and a rewind. There are exactly two selected-content reads, one for initial capture and one for the existing preflight. Further observations are range metadata only. A separate production event-loop test injects a simulated poster, changes focus during the range check and verifies that the suffix is withheld. The interactive probe uses these same checks, but real TextEdit latency and exact readback remain unverified.

### Facts during Compose insertion

Run the headless suite with `--no-parallel --filter 'factBackedDeliveryCannotOutlive|persistentRevocationCallback|factForgottenDuringInsertionPreflight'`. The coordinator replay uses injected memory and a simulated posting adapter. It forgets a session fact or replaces a saved record with identical words and a new ID after the first batch or immediately after the final write. The previous coordinator reported success in all four changed cases. The revised coordinator stops further posting, disallows copying the invalid draft and avoids recording a successful choice. The active attempt owns the warning, so revocation before authorization can be distinguished from possible partial delivery.

Production checks resolve the same permitted facts as review. This can require additional encrypted store reads for a long saved-fact draft. The simulation does not measure disk, Keychain or editor latency. The checks cannot retract events that already reached another app.

### Saved facts during insertion

Run `bash tools/ComposeHeadless/run.sh --memory-only --no-parallel` against a current Debug build. The two suites use temporary files, synthetic records and injected key providers. The paired measurement alternates order, discards one warmup pair and checks identical records on every call. Times below are microseconds from 40 pairs per size on one local Debug run.

| Records | Existing leased median / p95 | Synchronous median / p95 |
| ---: | ---: | ---: |
| 1 | 484 / 551 | 444 / 506 |
| 32 | 2272 / 2575 | 1673 / 1852 |

The synchronous draft lookup authenticates and validates the manifest once per checkpoint. It rechecks policy, identity, retention, time and the key, then compares all encrypted bytes under the second file lock. Replacing the file even at the same revision rejects the read. No bytes are cached across checkpoints. Deferred consumers keep full manifest revalidation. These timings exclude production Keychain and editor access, relevance ranking and text delivery. They measure store overhead only.

### Search and recover an older recording

Open Dictation history and search for a phrase in the transcript, the finished Compose draft or the original request saved with that draft. The **Needs review** filter includes interrupted recordings, blocked or uncertain insertions and skipped Return. **Clipboard only** is separate. A match in the original request is labeled. Open that Compose entry to compare both texts. Copy uses the entire final text even when the row shows only a short excerpt. Clear filters to export the entire archive.

The former preview ended at 100 entries. Show more now continues in groups of 100. Search scans the complete retained archive in its existing order, without writing a second index. A 150 ms typing delay limits repeated work. A query or history change cancels the old scan and hides stale matches. The menu and Home continue to show their existing history views. No new transcript data or query is persisted.

Run the dictation-only runner with `--filter searchFindsRecoverableWordsAndOriginalComposeRequestsBeyondThePreview`. A single Debug scan of 5,003 synthetic entries found all three matches at the end in 40.1 ms. Searching for ZOE matched Zoë in an original Compose request, a late phrase in an interrupted transcript and a clipboard-only item. Filtering to Needs review retained just the interrupted entry. The timing excludes typing delay and rendering. Performance on a much larger archive or a query matching every item remains unmeasured.


### Read a match before copying

In Home or Dictation history, open the text of an entry to read it in the main window. The separate Copy button still copies the entire final entry in one click. An interrupted recording keeps its warning in the reader. Select a passage in the full text to copy just that passage with the standard system command.

The first search match is emphasized in each matching section. When only the original Compose request matches, it appears first. The explicit **Copy composed text** control still uses the draft. The history list stays mounted behind the reader with input and accessibility disabled. Back returns to the same list while its contents are unchanged. A new recording or delivery update invalidates stale search results.

The synthetic archive check above verifies section order, Unicode matching, full text and the final copy source with a simulated pasteboard. For a supervised UI check, search for a late phrase, open the row, select part of the text and go back. Check the search state, scroll position, keyboard focus and VoiceOver order. Check that opening alone leaves the clipboard unchanged. These interactions require a separate desktop session.

### History updates on the insertion path

Dictation saves the transcript before typing. A delivery notice can require a second save. Previously both operations encoded the whole history on the main actor. A separate append-only journal could avoid large writes but would introduce another store of private text and require replay, cleanup and downgrade handling. The current design keeps the same JSON array and preferences key.

The archive reuses the encoded array after decoding it successfully. Prepending encodes one record and copies the existing suffix. Updating that new head uses the byte offset recorded when it was encoded. No part of a transcript is parsed to infer the boundary. Moving or annotating an older entry rebuilds the array. A previously unreadable archive is left untouched. In that case new entries remain in memory for the current session and the history screen advises exporting them before quitting. Rollback requires no format conversion.

Run the dictation-only runner with `--filter incrementalHistoryPreservesLegacyEntriesAndDeliveryUpdates`. In one Debug run, preparing both snapshots for 5,001 synthetic entries took 25.20 ms with full encoding and 0.23 ms with incremental encoding. The resulting archive was 632,960 bytes. The check decoded the initial and updated snapshots, compared the records, reopened an older Compose update and checked that malformed input was protected.

These timings exclude preferences writes, disk flush, SwiftUI updates and text insertion. The complete serialized array remains in memory alongside decoded items and each save still copies and submits a full blob. Memory and preferences write cost therefore continue to grow with history length.

### Saving known delivery status immediately

The deferred writer experiment in `3330fad` left a gap before preferences
submission. Its scheduled handoff time excluded the actual write. Both
Compose and dictation now submit the archive immediately again. If the
editor lacks a pinned cursor range, the initial record already carries
the check-editor warning. Interrupted audio and preflight target failures
also have a known status at publication. Clipboard success and a newly
known unsent suffix still require a later update.

The 5,001-entry replay above compared the former two snapshots with one
pre-annotated snapshot. Their decoded final records matched. Combined
encoded size fell from 1,265,885 to 632,960 bytes for this path. These are
payload sizes, not physical disk writes. The dictation-only filter
`unknownCustomEditorBacksUpClipboardAndAttemptsKeyboardInsertion` checks
that the temporary result already has its warning at simulated insertion
and that success requires no second delivery callback.

### Pausing archive writes

Use `--no-parallel --filter pausedHistoryCannotBeReauthorizedByTogglingDuringCompose` with the full headless runner. The injected speech and provider sequence revises a draft while retention is paused. The test checks the original recording permission survives the revision, re-enabling cannot authorize the old result, the two-minute deadline works without waiting on a timer, and stale Forget actions cannot remove newer words.

An in-memory permission identifier changes when saving resumes. Dictation associates it with the starting session and Compose passes it with the eligible history draft, including across asynchronous insertion. The final archive check requires the current nonempty identifier. Reading only the latest value of the toggle would permit a recording begun while saving was paused. The temporary recovery slot has no archive encoder and copying checks the deadline again. This is independent of provider and document-memory authorizations. No existing entries are migrated or deleted.


### Removing an individual history entry

The dictation-only filter `deletingReviewedHistoryRemovesBothTextsAndRejectsLateComposeWrites` exercises an updated Compose entry next to an unrelated recording. It rejects an obsolete confirmation, deletes the latest saved version, attempts a late update, reopens the encoded archive, searches and exports it, and checks temporary recovery ownership. This test uses synthetic values in memory. It neither launches a window nor modifies the system clipboard or the user's saved history.

The app stages the new archive and checks preferences readback before updating the list. Deletion is confirmed against the exact item, including both texts. The process retains a set of removed identifiers to prevent a pending Compose completion from restoring those entries. This set contains no transcript text. Preferences readback does not verify a disk flush. Confirmation UI and relaunch behavior require a separate disposable app session.

### Switch to the transcript during generation

While the first ordinary Compose draft is being written, choose **Use my words** in the header. The transcript becomes a reviewable result immediately. Choose **Edit** to fix it locally, including when recording without a writing provider. Undo restores the exact transcript and Redo restores the correction. Neither action reactivates generation. Copy or Insert remains a separate choice. When a local draft uses document facts, the switch drops the active fact references and keeps only the current recording. The control is unavailable for refinement, selected-text instructions, recovered drafts and memory commands. A matching generation attempt is required, including after a provider retry. The keyboard policy stays unchanged during generation.

Run the headless runner with `--no-parallel --filter useMyWordsWhileDraftingIgnoresLateResultsAndStaleButtons`. The synthetic provider holds its response until after the review switch. The check verifies that the original words are available before the response, no automatic write occurs, a late bound response cannot replace them, and a stale button cannot cancel the next request. The test uses simulated insertion. It does not certify live provider cancellation, visual layout or pointer behavior.

The headless filter `useMyWordsDropsDocumentContextBeforeLateCompletion` checks that a synthetic fact reached the pending local request, then verifies that only the fresh transcript survives the switch and late result. `excludingFactsFromRecoveredDraftNeverReclassifiesPriorSpeech` checks the opposite case. The older recording stays unavailable as a transcript even after explicitly regenerating without facts.

### Retry a voice refinement without recording again

If a local edit times out or the provider reports that it is busy, offline or unavailable,
choose **Retry refinement** beside the last instruction. The previous draft remains
available. Cadence retries only the writing stage with the same draft, normalized
instruction, protected wording and writing preferences. Each attempt gets a new
identifier. A different draft version or a new recording cancels the old retry.
The control is unavailable for a refusal or a rejected change to protected facts.

Run the headless filter `retryRefinementReplaysOnlyTheFailedLocalEdit`. It simulates
a timeout while shortening a draft based on a saved fact. The check compares the
provider inputs, counts microphone starts and target captures, and tries the old
button after Undo. It uses a simulated provider and editor.

### Correct a draft by typing

Choose **Edit** in the Compose review header, make a correction and select **Save edit**. The same review surface shows the corrected draft. **Show changes** compares it with the previous accepted version. **Undo** restores that version. **Cancel** in the editor discards only the uncommitted edit. Saving an edit never inserts it. The draft still needs an explicit Copy or Insert.

The editor uses the bounded revision store rather than a second editable copy of history. Each accepted edit has its own version ID and no provider binding or voice instruction. The active action, original target, version and current text must still match. Exact literals retained in the new text remain protected. Ordinary generated drafts, local transcripts and drafts using local document facts are eligible. Selected-text rewrites, pending refinements and uncertain insertion recovery are excluded. Existing limits on voice refinement continue to apply. The editor is part of the production notch surface.

Run the headless filter `inlineCorrectionIsLocalVersionedAndNeverInsertsDuringEditing`. The simulated editor checks keyboard routing, manual correction, stale version rejection, comparison, undo, preservation of original speech, whitespace, the final insertion and the provider request count. For a supervised UI check, confirm that pressing Return produces a new line, Command-C copies a selection, Escape cancels only the edit, and the reviewed result still targets the original field. No desktop interaction is needed for the headless check.

For a draft using saved or session facts, **Edit** and **Save edit** each recheck the original document and authorized fact snapshot. Saving a correction updates the certainty cue while retaining the source record IDs. Undo restores the previous draft and cue. The draft stays excluded from history. The headless filter `localFactEditPreservesProvenanceAndRechecksConsentAtSave` simulates a saved-fact correction followed by a second edit where permission is revoked before saving. It checks the review model and coordinator without opening a window. Real typing, focus and system Writing Tools exposure still require supervised Mac verification.

### Restore a draft after Undo

Use the back and forward arrows in Compose review to move between saved versions. When voice refinement is available, choose **Refine** and say “Undo” or “Redo.” These commands restore the stored wording without asking a writing model to recreate it. Copy and Insert remain separate actions.

The active review keeps up to eight versions in memory. Saving an edit after Undo replaces the later versions. Each button checks both the displayed version and its destination, so a delayed click cannot select a replacement revision.

The filters `inlineCorrectionIsLocalVersionedAndNeverInsertsDuringEditing` and `buttonAndSpokenUndoRestoreExactVersionsWithoutGeneration` exercise typed edits, spoken commands and replacing a revision after Undo. They use simulated transcription and insertion. They do not verify live microphone recognition or the visual arrangement of the controls.

### Keep selected wording from an earlier version

Open **Show changes** or **Compare with transcript** in an editable Compose review. Expand **Choose changes to restore** above the two versions and select the edits to reverse. The small triangle marks each location in the surrounding text. **Review selected changes** opens a local editor with the combined wording. Check the complete message before choosing **Save edit**. Cancel leaves the current draft intact. Undo can reverse the saved combination in one step.

For example, if a draft changes “Hi” to “Hello”, $42.50 to $76.25 and Friday to Monday, restoring only the amount keeps “Hello” and Monday. The picker uses the existing comparison alignment and groups neighboring edits separated by spaces or punctuation. This is a text operation and cannot determine whether two changes depend on each other. Long drafts that exceed the comparison limits still display both texts and allow ordinary manual editing.

The headless filters `restoreSelectedChangesPreviewsOnlyTheRequestedAmount` and `comparisonPreservesGraphemesBytesAndLongDrafts` cover the editor proposal, reference switching, local save and undo, and reconstructing short reference texts byte for byte. The checks leave the real clipboard and focused application alone. They do not establish the speed or accessibility of the live interaction.

### Long draft comparison measurement

The filter `longDraftRestoresDistantChangesWithoutReplacingRepeatedText` changes the greeting, a budget and the closing around 240 repeated lines. The previous comparison skipped highlights for this 8,911-byte current draft. The bounded search prepared the comparison in 9.6 ms in one local Debug run. Restoring the budget kept both the new greeting and closing, and restoring every change reconstructed the previous version byte for byte. A substantially different document fell back to complete texts. The timer measures comparison construction only. It excludes SwiftUI rendering, user interaction and insertion, and does not establish a latency percentile.

### Review a temporary result after an interrupted insertion

With history saving off, the latest result stays available in memory for up to two minutes. Home, the menu dashboard and dictation history show its delivery warning before you reveal any text. Choose **Review** to inspect and select the words, **Copy last result** to copy everything, or **Forget** to discard the temporary result. Hiding the preview leaves the original deadline unchanged. A new recording never inherits the previous preview's reveal state. The temporary item stays out of saved history, search and exports.

Run the headless runner with `--dictation-only --no-parallel --filter longDictationStopsAfterTheFieldChangesAndKeepsAllWordsForRecovery`. A simulated field changes after 16 characters. The check covers the complete temporary text, uncertain delivery notice, original expiry, replacement by a new recording, rejection of a late notice and an untouched simulated clipboard. The test exercises coordinator callbacks and retention in memory. It does not verify live window behavior.

### Recover the unsent part of a Compose draft

When a continuation check stops delivery, **Copy unsent** uses the UTF-16
position reported before the next batch. **Copy unsent original** uses the
attempted recording transcript when that was the chosen insertion. Copying
the full draft remains available. Neither choice retries insertion. A failure
inside a character post gives no reliable boundary, so only the full copy
remains. The same applies to a cut inside a grapheme or a whitespace-only tail.

The headless filters `composeRechecksFocusAfterSuspendedProgress` and
`composeStopsAfterNewline` check the production posting loop with a simulated
editor. `copyUnsentUsesTheAttemptedVersionAndExpiresWithReview` checks both
text sources, dismissal and revoked fact access. The test reads the candidate
fragment in memory without writing to the system clipboard. It cannot prove
how much of a queued prefix reached a live editor.

### Recover the unsent part of a dictation

When a target check stops typing between batches, open the history entry or choose **Review** on the temporary result. Check the editor against the end of the attempted text. **Copy unsent text** copies only the portion Cadence never attempted. The editor may have missed some earlier characters too. The complete transcript remains available, and Cadence never sends a second paste automatically.

The stored marker is a UTF-16 offset into the existing transcript. It contains no editor contents. The offset is retained only when the continuation check fails before the next batch, the posted and retained text align, and the split falls between whole characters. A failure in the event poster or an unconfirmed final caret leaves no reliable split. The normal delivery warning and complete transcript remain available in those cases. Temporary recovery uses the same deadline and recording identity as the full text.

The headless interruption check above compares the attempted prefix plus the unsent suffix byte for byte with the original. It checks an in-memory archive round trip, the temporary deadline and Unicode boundaries. Its simulated event poster cannot prove how much a live editor accepted.

### Recover from the last words visible in the editor

If an editor missed part of a batch, **Copy unsent text** can start too
late. Open the saved dictation or review the temporary result. For uncertain
insertion or skipped Return, expand **Find where typing stopped** and type
the last few visible characters. Include punctuation and any trailing space.
For example, if the editor shows “Meet Jo” and the transcript continues
“ at noon.”, **Copy remaining text** includes the leading space.

A repeated ending needs more context. A match at the end has nothing to
copy. The preview and the copy use the same search and keep whole characters
intact. Cadence never inspects the editor to locate the split. Copy rechecks
the saved entry or the original two-minute lifetime. It does not paste,
press Return or change the transcript.

The dictation-only check `recoverFromVisibleEndingWithoutTrustingTheLastAttemptedBatch`
uses a simulated partial delivery and examines the proposed clipboard text
in memory. It cannot verify where a live editor stopped.

### Copy interrupted dictation from the floating bar

Expand the idle bar after an interrupted insertion. When Cadence knows that some text was never sent, the warning triangle offers **Copy unsent text** and **Copy full transcript** in the usual Copy Last position. Check what reached the editor first. The menu contains no dictated words. For a preview, open the saved entry or review the temporary result. Neither choice sends keystrokes. When delivery is uncertain and there is no reliable boundary, the warning menu offers only the full transcript. Skipping Return also warns you to check the field. Ordinary results and known failures before typing retain one-click Copy Last.

The headless filter `interruptedDictationMenuPinsBothChoicesToTheDisplayedResult` checks the view model with callback spies. A stale action cannot copy a replacement recording or act after expiry. A delivery update invalidates an old one-click action even if the transcript ID stays the same. An unknown boundary cannot authorize copying a suffix. The filter `focusSwitchBlocksInsertionWithoutRedirectAndPreservesProcessedTranscript` checks the archive ID against a newer recording with a simulated clipboard. Run alongside `longDictationStopsAfterTheFieldChangesAndKeepsAllWordsForRecovery` to check the simulated interruption that produces the boundary. These checks do not open the floating bar or change the system clipboard.

### Prepare the dictionary while speaking

Ordinary dictation starts building its spelling matcher after the microphone is running. Previews and the final transcript share the result for that recording. The original target's bundle identifier selects eligible app entries. Clipboard-only dictation uses global entries. Changing the dictionary or filler policy discards the prepared matcher and the next use requests the updated settings. The matcher is released at session end. No dictionary prompt is added to speech recognition. Spoken commands are interpreted before spelling corrections.

Use the dictation-only filter `appVocabulary|largeVocabularyPreservesLiteralAndMultilingualBoundaries`. It checks an edit during recording, clipboard-only and app-specific spelling, malformed scope rejection, and byte-equivalent output for a large dictionary. In one Debug run, constructing and applying the 500-entry example with three additional spellings took 7.33 ms. Applying the already-prepared matcher took 0.18 ms. Preparation still consumes CPU and may be unfinished when a short recording ends. These figures exclude microphone, recognition, scheduling and insertion time.

### Save a selected spelling for the current app

Select one spelling in another app, expand the floating bar and right-click the dictionary button. **Add Selection for This App Only** saves the selected casing for ordinary dictation in that application. The regular button still adds a global spelling. **Add Clipboard Text to Dictionary** is a separate explicit action. Use Settings → Dictation → Dictionary to add a different spoken form or edit several lines.

The selection reader checks the active process, field, window, secure-field metadata and selected range. It rechecks the target and range after reading. Unsupported selection metadata, a secure ancestor, a timeout or a changed target prevents saving. Quick capture accepts one spelling up to 512 UTF-8 bytes. It rejects dictionary syntax such as an app prefix, colon or embedded newline. Selection failure never reads the clipboard. The saved scope is a bundle identifier, so installed copies sharing that identifier use the same spelling.

The headless filter `emptyOrFailedSelectionNeverReadsSentinelClipboard` uses injected readers to check app-specific formatting, rejected configuration input and explicit clipboard access. It cannot establish which real editor surfaces expose enough Accessibility metadata or verify macOS secure-field behavior.

### Optional spoken corrections in Dictation

Settings → Dictation → Speech cleanup → Apply spoken corrections is off by default.
When enabled, final dictation reuses Compose’s local correction logic. For example,
“Meet Thursday, actually Friday” becomes “Meet Friday”. No provider is called.
The preview stays provisional. A recognized shortcut or protected span anywhere in
the utterance disables the repair so that it has full context or leaves the wording
alone. Command and shortcut matching use the original words. The existing history
preference and two-minute original-word recovery window still apply.

The headless test `spokenCorrectionsAreOptInAndCannotTriggerShortcuts` checks
both settings against the same simulated recording and verifies the recovery input.

### Returning keyboard focus from Compose

For an editor with a pinned Accessibility field, Insert and explicit selection
refresh skip activation if the original field already has foreground focus.
Otherwise Cadence restores focus once. During the existing 500 ms handoff
budget it checks the foreground process every 16 ms. Once the original app
is active, Cadence checks the process identity, window and field token, and
recognition signature. An early handoff requires the same target again after
another 16 ms. A different field or unrelated foreground app stops the action.
The final checks still run when the budget expires. Accessibility calls and
scheduling can extend elapsed time. The application-only route retains the
fixed delay because it lacks the field identity needed for early confirmation.

Run the headless filter `pinnedHandoffWaitsForStableFocusWithoutSleepingTheFullBudget`.
The fake foreground still reports Cadence on the first poll and the captured
editor on the second. In one Debug run the stable handoff through simulated
insertion took 37.7 ms. The earlier implementation always requested a 500 ms
sleep after activation. When the field changed between observations, the fake
editor received no text and focus restoration was attempted just once.
This check uses no live application, Accessibility queries or key events.
Actual editor readiness and insertion latency still require supervised testing.

### Keep Compose at the original cursor

With **Settings → Compose → Require original cursor** on, a field that
cannot report a range is eligible for drafting and copying only. Capture of
the cursor position and selection length stays separate from selection text
and the provider request. Changing the switch invalidates the existing
permission to insert. Start another recording to use the new setting.
The protection check also simulates an editor without range support and
checks that the notch disables insertion. It distinguishes this from a
setting change without querying the field during review.

Run the headless filter `composeCursorGuard|composeCursorProtection` with
`--no-parallel`. The fake Accessibility reader counts range reads with the
option off, moves a selection before insertion, and changes the cursor
between Unicode batches and during a suspended source check. The production
event loop posts to an in-memory string. In the stable case the first 16
scalars include an emoji and advance by 17 UTF-16 units. The changed cases
must leave the remaining text unposted. A real editor can lag, normalize
line endings or transform inserted text. Verify its supported behavior
separately before relying on cursor progress as a delivery signal.

### Reading Compose wait times

Run the headless filter `performanceRecorderCapturesLifecycleWithoutContent|composeTimingsExcludeSpeechAndMissingMilestones`
with `--no-parallel`. The first check takes a synthetic recording through
the coordinator and simulated insertion. The second varies speaking and
review time independently of the delay to review. For 20 artificial
delays of 1 through 20 ns the nearest-rank median is 10 ns and P95 is
19 ns. A failed request with no stages contributes to the outcome count
only. These numbers check arithmetic and do not measure Mac performance.

In Settings → Privacy, start means entry into Compose acquisition after
shortcut recognition. Listening means capture started. Stop means entry
into recording finalization, including automatic stops. Transcript means
the final recognition result arrived. Review means the first draft became
available in the coordinator, before any display refresh. A user choosing
Use my words can end that wait early. Revisions after review are excluded.
The interval counts include requests later cancelled or failed if both
milestones were reached. P95 appears after 20 observations for that row.
The report mixes cold and warm starts. It cannot establish a matched
benchmark, physical key latency, provider latency or verified insertion.


### Selective recovery after ordinary dictation

Use `--dictation-only --no-parallel --filter selectiveDictationRecoveryKeepsOtherChangesAndExpiresWithOriginal`.
The simulated recognizer produced “Send quick note to Maia on Friday, press
enter.” The saved dictation is “Send Atlas to Maya on Friday.” Previously
the only recovery choices were the two whole strings. In **Original words
from last dictation**, choose **Choose changes to undo** and select just
the name. The full preview should read “Send Atlas to Maia on Friday.”
This keeps the shortcut expansion and leaves the spoken command out.

The check exercises the same bounded comparison and reconstruction used
by the preview. It rejects a changed entry with the same identifier, a
stale selection and the two-minute deadline. No real clipboard is used.
The comparison is only offered while the latest saved original is available.
The temporary history-off path continues to retain only the final words.


### Correct one phrase in a saved document fact

Run the full runner with
`--no-parallel --filter 'shortSavedCorrectionSurvivesReopeningAndForgetting|savedPhraseCorrectionRequiresOneCompleteOccurrence'`.
The first check uses two temporary documents named Update.txt, an injected
identity reader, the production saved-memory runtime and encrypted store,
a test key backend and a recording provider stub. Previously “Nila should
be Neela” could not match the longer fact. Now the proposal replaces only
the name in “The client is Nila and the pilot is tentative.” The check
confirms it, opens a fresh runtime on the same data, verifies the corrected
provider input, forgets the fact and checks the next request against the
other document’s input. The second check covers ambiguity and boundaries.
The interrupted paths remain in
`confirmedDocumentFactReachesOnlyItsOwnLocalProviderRequest`.

This demonstrates same-process reopening with synthetic identity and
provider output. It cannot certify a signed app relaunch, Keychain access,
voice recognition or the writing quality of an actual model.


### Forget a single saved fact

Run the full runner with
`--no-parallel --filter 'shortSavedCorrectionSurvivesReopeningAndForgetting|forgetOneFactRemovesOnlyItsCorrectionChainAndRejectsStaleReview|cancelledDurableForgetCannotDeleteLater'`.
In the two-document replay, save a second fact about SwiftUI. “Cadence,
forget saved fact Neela” must leave the longer client fact alone. Repeat
the command with the complete fact and confirm the single-fact review.
Inspection must show only the SwiftUI fact. The document-wide operation
then removes the remaining fact. No memory command adds a provider request.

The store check also makes an intervening write before confirmation. The
stale review must fail. A fresh confirmation removes the corrected record
and its linked predecessor in one write. A newly opened store must contain
the unrelated record and no prior correction in its superseded records.
This uses temporary files and a test key backend. No migration is needed.


### Local recording from the menu bar

Choose **Record words only** before starting a writing request. With the
saved-memory preview enabled and its store open, **Record saved memory
command** is available separately. Neither action changes the provider
selection. Use **Stop and review** to finish the displayed local recording.
The menu bar icon also indicates microphone use during Compose and voice
refinement.

Run `--dictation-only --filter localRecordingMenuProtectsReviewsAndStopsOnlyTheDisplayedRecording`
for the menu policy. It checks that a stale Stop cannot end a new recording,
a current draft or recoverable failure stays protected, and an unopened
store offers no saved-memory command. The coordinator checks below cover
the speech path separately. Menu rendering and focus require a live session.

### Cancel before the microphone is live

While a new Compose recording is starting, the menu bar offers **Cancel
recording startup**. This applies to writing, words only and saved memory.
Cancellation belongs to the displayed request. A model already loading may
need time to return. Its late completion cannot start capture. When local
recording is live, the action changes to **Stop and review**.

Use the headless runner with
`--no-parallel --filter 'cancelledTargetPreparationCannotStartALateRecording|cancelledStartupTaskStopsBeforeMicrophoneEvenWhenEngineIgnoresCancellation|localRecordingMenuProtectsReviewsAndStopsOnlyTheDisplayedRecording|concurrentBeginIsRejectedWhileEngineIsStarting'`.
The simulated target and engine deliberately finish after cancellation.
The checks use a fake microphone, verify the next recording can still start
after a cancelled target lookup and reject a competing start. They do not
time a physical microphone or interact with the menu bar.

### Saved memory during a writing provider outage

Run the full runner with
`--no-parallel --filter 'memoryOnlyRecordingSkipsWritingProviderAndRejectsOrdinarySpeech|explicitWordsOnlyRecordingSkipsProviderContextCommandsAndAutomaticInsertion|shortSavedCorrectionSurvivesReopeningAndForgetting'`.
The first check fails if the writing provider resolver or dispatch gate
runs. It inspects a fact, rejects an ordinary writing request and confirms
a document forget operation. The second simulates an unconfigured provider,
checks that setup remains available and verifies that Record words only
keeps a spoken memory command literal without retrying the provider or
inserting automatically. The two-document replay uses Memory only for the
additional save, selective removal, inspection and document forget steps
against the reopened encrypted store.

Run `--no-parallel --filter confirmedDocumentFactReachesOnlyItsOwnLocalProviderRequest`
to include the memory-only recovery scenario. A simulated document switch
interrupts a validated local draft. The second identically named document
cannot recover it. Back in the original, Memory only opens the existing
result with no active writing provider. The check verifies the fact source,
no rewrite controls, no literal fallback or history, one explicit simulated
insertion and no second recovery. The only two generation calls belong to
the original writing requests in the two documents.

This exercises the coordinator directly with synthetic speech. The startup
recovery button, actual model availability, microphone and verified TextEdit
focus still need a supervised app session. The saved-memory rollout gate
remains off by default.


### Inspecting fact provenance and expiry

Run the full runner with
`--no-parallel --filter 'openReviewRechecksExpiringFactsWithoutCopyOrInsert|mixedSessionAndSavedFactsCanBeOmittedIndependently|shortSavedCorrectionSurvivesReopeningAndForgetting'`.
The first check withdraws a simulated fact while the draft is open. A
scheduled check at its expiry must remove review without any copy or
insertion attempt. The mixed-source check excludes a saved fact, then
verifies the session label and expiry still refer to the right record.
The encrypted store replay checks the corrected label and retention date
after reopening. These checks do not exercise live popovers, clock
adjustment or wake from sleep.


### Omit several facts in one rewrite

Run the full runner with
`--no-parallel --filter 'oneRewriteOmitsSelectedFactsAcrossStoresAndRejectsStaleEdits|omittingDuplicateFactRemovesBothSessionAndSavedCopies|individualSavedFactExclusionsAccumulateAndKeepRetryFactFree'`.
The batch check starts with four records across two stores, including
duplicate wording. Leave out the repeated wording and one other fact.
The previous interface required two successive rewrites. The new flow
submits both choices together. The captured replacement request must
include only the remaining fact from memory. The check also tries a
selection from before a manual edit and a batch with an unknown identifier.
Neither should start another request. No speech model, clipboard or live
editor participates in this comparison.

### Memory inspection lifetime

Use `--no-parallel --filter savedInspectionClosesOnFirstExpiryAndOnRevocation`.
The simulated store returns two records. The coordinator drops the notice
at the earlier deadline without modifying the store. After simulated
pruning, a second inspection shows the surviving fact. Session preference
changes leave this saved notice alone. Saved memory invalidation clears it
synchronously. This covers state transitions with a running process. It
does not exercise window animations, system sleep or real store maintenance.


### Recovering speech after a rejected draft

Run the headless runner with
`--no-parallel --filter 'oversizedRequestRetainsSpeechAndNeverDispatchesOrFlashesGenerating|actionCapabilityOverrideBlocksBeforeProviderDispatch|droppedRecipientRestrictionCannotBecomeAnInsertionReadyDraft'`.
The first check recovers the full transcript and shortens it locally with
one simulated recording and zero writing requests. The second retries the
same unavailable configuration, then exercises both the obsolete and current
review controls. The third rejects an incomplete model answer and recovers
the speaker’s restriction without a second writing request. None inserts
text. The production notch binds its action to the failed generation.
These service checks do not exercise the live button or speech recognition.

### Dictation stop to cursor timing

Use `--dictation-only --no-parallel --filter 'dictationStopReportSeparatesCursorEvidenceFromOtherOutcomes|noTargetRecordsAndCopiesInsteadOfShowingAnInsertionError|visibleHUDSkipsTheEphemeralInsertingState|focusSwitchBlocksInsertionWithoutRedirectAndPreservesProcessedTranscript'`.
The replay uses a five-second synthetic recording duration, a ready engine,
and simulated cursor movement after an emoji. It checks that transcription,
preparation and delivery add up to the end-to-end interval. Separate
coordinator runs cover clipboard-only, unverified and changed-target results.

The monotonic clock starts when the coordinator accepts Stop. It includes
capture shutdown, draining queued audio and final decoding. Preparation
runs from the returned transcript through formatting, target checks and
history handoff. Delivery ends after the cursor check and any requested
Return, before completion feedback. Model readiness is sampled after the
audio queue drains. It does not establish a warm model at physical key-up.
The report combines audio routes, models and editors. These synthetic
checks cannot certify real editor latency or the 300 ms target.

### Recovering joined characters after a focus change

Use the dictation-only runner with
`--filter 'interruptedBatchKeepsJoinedEmoji|stableCheckpointsPreserveUnicode|permissionRevocationStopsAnInFlightPost'`.
The fake poster receives 15 ASCII letters followed by a joined emoji and
a word. A simulated focus failure previously stopped at UTF-16 offset 17,
inside the emoji, leaving no recoverable suffix. The new check stops at 15
and the remainder begins with the entire emoji. The uninterrupted example
also checks exact scalar order across combining accents and line breaks.
These are event boundaries. They do not measure what a live editor accepted.

### Paused draft ownership

Run the headless runner with
`--no-parallel --filter 'pausedDraftUsesFactDeadline|excludingFactsFromRecoveredDraft|savedInspectionClosesOnFirstExpiry'`.
The interruption is injected. The production deadline calculation receives
a synthetic fact with 30 seconds left. The notice must carry the fact’s
expiry and omit its text. A mismatched discard request leaves recovery
available. The matching request clears the paused draft and notice while
keeping the fact and sending no text to the editor. This does not exercise
real document identity or window switching.

### Review a paused draft without speaking again

Use `--no-parallel --filter confirmedDocumentFactReachesOnlyItsOwnLocalProviderRequest`.
The `reviewHere` scenario runs the production recovery store with a synthetic
document reader, two temporary files named Update.txt, an injected key store
and a simulated editor. A stale notice ID must not initiate capture. A valid
click in the second document must leave the original deadline intact and
reveal no draft or facts. Dismissing the notice must retain the menu’s
opaque request ID and original deadline. A stale notice click after dismissal
cannot open review. An intervening words-only note in the second document
must insert once without consuming the paused draft. The menu action back
in the original document must
create a fresh capture, consume the menu entry and open review without
another microphone start or writing request. The recovered session begins
with no transcript to compare. After an edit, the comparison must show the
recovered draft and the corrected version. Undo and Redo must preserve the
fact source. Only an explicit Insert may deliver the corrected version.
Include `recoveredEditCannotOutliveItsDocumentFacts` in the filter to
check that withdrawing a supporting fact between Edit and Save clears
both versions and rejects the edit. This does not verify live
window focus, button layout or physical microphone access.
