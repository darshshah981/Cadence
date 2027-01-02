# Cadence Privacy

Cadence is a local-first macOS dictation and meeting-capture app. Optional Cloud Compose drafting has a separate, explicit provider-consent boundary.

## Meeting segments and editor context

Pausing closes a recording and finishes processing its saved audio. Resuming starts a separate recording on the same note. When a first save is interrupted, Meetings can offer to move the staged note into place. Audio cleanup stays blocked until a fresh inventory. The restore action does not upload the note. A note containing an unknown top-level field or unsupported version stays on disk outside the editable inventory. This also pauses audio cleanup.

Meeting note writes use a local lock file that contains no meeting text.
Cadence checks the file owner, identity, link count and change time before
replacing or deleting a known note. Linked or changing files stay outside
the editable inventory. A completed first save can remain staged if moving
it into place fails. Keep a separate backup. The local lock only coordinates
writers that honor it and cannot guarantee recovery after disk failure.

If microphone or system sound capture reports lost input, Meetings stops
accepting audio from both sources. It finishes earlier writes, keeps the
saved portion and live draft, and flags the recording as incomplete.
An interrupted audio file cannot silently replace the transcript with a
final pass. A microphone check that loses its input also releases its turn.

When full editor identification is unavailable, Compose can use Accessibility field and window identity to check the destination without reading its text or selection range. The screen preview requires authorization for both the image and local text recognition. Sending extracted text still requires separate approval. The field vocabulary comparison uses generated examples only.

To check that Compose still targets the same field, Cadence can inspect
Accessibility identifiers on up to six levels of that field's hierarchy.
The live snapshot keeps a keyed comparison value for each identifier and
preserves gaps in the path. The random key stays in this process. Neither
the path nor the key is saved, logged or included in the model request.
A focus change to another app stops the check before reading its identifiers.
This check does not certify a Claude Code editor. Its automatic profile
remains Other apps until a signed-app observation supports a specific path.

Each selected-text refresh creates a separate local authorization for that
invocation. A previous selection cannot authorize the refreshed result.
The policy also supports separate exclusions for capture-only metadata.
Nearby text, filenames, code identifiers and vocabulary hints require a
specific surface and action. These restrictions do not enable new readers,
grant permission to retain context or authorize sending it to a model.

## Downloading speech models

The unreleased candidate offers a Download action during onboarding and in Settings → Dictation → Writing Style. WhisperKit requests model and tokenizer files from Hugging Face. The host can observe the requested model and ordinary network metadata. The setup action takes no microphone audio. Cancelling can leave files on this Mac and cannot recall a request already sent.

Ordinary preparation uses the model already on this Mac. Cadence loads the local tokenizer directly, checks the file identities across parsing and stops if the selected files are invalid. This path avoids WhisperKit’s automatic network retry for a missing tokenizer. The optional compact decoder is derived locally from a supported Base English download.

The [built-in vocabulary](cadence-speech-vocabulary.md) ships with the app. It uses public terms for recognition hints and nearby words in the current transcript for spelling. It does not collect names from contacts, documents, other windows, personal dictionary entries or history. You can turn it off in Settings → Dictation → Dictionary. Your own spelling rules still apply. If you choose a cloud writing provider for Compose, corrected text can be part of the writing request.

## Meeting playback and recovered files

Before editing a meeting or restoring a staged save, Cadence checks the JSON
keys in the note, recordings, speakers, transcript segments, retained drafts,
audio windows, summary and action items. Unknown keys defer the file in place
so an older encoder cannot silently discard them. This check does not encrypt
the files or provide a backup.

Citation playback reads a local recording window that can include nearby voices. Anyone who can hear the selected output may hear that speech. Stop playback before changing devices. Cadence requests a stop on audio engine reconfiguration, and the timing of that stop remains unverified.

When a live draft is retained for comparison, its text and speaker labels remain in the meeting note. Choosing a version can remove the alternative after saving. The note can record that you deliberately kept the draft or that a newly relinked recording has no known capture source.

If the recording folder cannot be listed, recovery leaves the notes unchanged. A file that is present but unreadable stays linked. For an unattached recording, Move to Trash requires confirmation and a fresh check of file details and note ownership. A trashed file can remain on the Mac until Trash is emptied. Deleting a meeting note uses a separate removal path without this Trash guarantee.

Keep stores the validated UUID-based filename, volume and file numbers, byte count and modification time in local preferences. This reminder contains no speech, title or transcript. Review kept recordings clears those reminders. A complete scan also drops unmatched reminders. Cadence leaves older ID-only preferences in place for rollback and asks for a fresh review. Conflicting IDs and unavailable file details allow dismissal only until the next launch.

A first save stages the note beside its destination. An interruption can leave a hidden `.pending` file containing the note. Cadence preserves it and pauses audio recovery pending review. Preserve the entire library, including hidden files, when backing it up. File checks and removal are separate operations. Another process can still change a file between them.

## Meeting search and Calendar

Meeting search runs locally over the selected note or the available notebook. It creates no persistent search index. Reports and copied excerpts can contain names, notes and speech. A copied or exported file is outside Cadence’s retention controls.

When the Meetings preview is enabled and Google Calendar is connected, refresh can cache event titles, times, links, calendar names and attendee addresses in the local CalendarEvents folder. A random connection identifier links an event cache to the corresponding Keychain credential. A legacy cache without this identifier is ignored. A successful new sign-in rotates the identifier. A token refresh preserves it or assigns one to a legacy credential. Cached events must fall within the active cache window.

The app uses a separate, temporary network session for Google token and
Calendar requests, with shared cookies, credential storage, URL caching and
automatic redirects disabled. The browser sign-in step is separate. A
failed response contributes an HTTP status to the log. Its response body
does not appear in error messages or logs. The explicit CalendarEvents
cache described above still applies.

Sign-out cancels pending connection work, clears displayed events and attempts to remove the credential and cache. Check any reported removal error. Previously created meeting notes, recordings and exported files remain. A calendar-linked note may contain event details copied when it was created. Reconnecting can create a separate note for the same event. Requests already received by Google and browser tabs already opened cannot be recalled.

Calendar reminders use a new random notification identifier for each attempt. By default the notification directs you to Cadence for details. You can include titles on future notifications in Settings under Calendar context. This choice lasts until you quit or change connections. The title may appear on the Lock Screen. Turning the setting off, retiring the event or signing out asks macOS to remove the current reminder, including a late delivery. This cannot retract an alert already seen or remove reminders from an earlier process.

## Project styles and draft expiry

A project style is an optional local preference. Its name is visible in Settings and the menu bar and stored in ordinary app preferences. Avoid sensitive labels. Cadence passes only typed tone and length choices into that recording. It skips automatic app guidance, selected-text capture, screen drafting and document memory for the action. Normal speech, shortcut expansion, provider and History rules still apply. Removing a style does not delete earlier drafts. A new recording starts with ordinary settings unless you explicitly choose a project again.

Active memory-backed work uses the earlier of the calendar deadline and a continuous timer that includes time asleep. Cadence reschedules on wake and system clock changes. The timer applies to the running process. A device restart still requires store and permission checks against recorded dates. An already dispatched request or posted keystroke cannot be recalled.

## Spoken shortcuts and memory commands

Dictation and Compose match shortcut triggers before dictionary corrections and filler removal. Speaking “quick um note” can become the text “quick note” without expanding a shortcut named “quick note”. Dictionary corrections do not rewrite the contents of a shortcut template. Enabled shortcut expansions can still be included in Compose requests when the trigger is spoken.

With **Apply spoken corrections** enabled in Dictation, a repair can sit
beside a quoted passage, link or shortcut. For example, “Meet Thursday,
actually Friday. Keep ‘Monday, actually Tuesday’.” keeps Friday for the
meeting and both days inside the quotation. Cadence resolves the repair
locally without sending the text to a writing provider. The two values and
their correction cue must be in the same stretch of ordinary speech.
Comparisons can prevent a correction even when they occur before a shortcut.
Cadence checks triggers against the original speech only. A corrected phrase
cannot launch another shortcut or issue Return.

**Large v3 Turbo** uses the same local speech model for Dictation and Compose.
Under **During pauses**, **Wait until I finish** starts recognition at release.
With Trim silence on, **Prepare quietly** lets both shortcuts start local
recognition during pauses. On longer turns, Cadence can also make up to
six predictions on complete sections in memory, including any updates if
your speaking volume changes. It shows no partial words and
sends nothing to a writing provider during recording. The final speech check
still runs. Changed audio is decoded again. Tentative audio and text stay
within the current recording and are discarded on finish or cancellation.
Meeting recognition has its own settings.

An optional local Turbo optimization changes how the Mac groups the audio
calculations. It reuses the downloaded model weights. Its files contain no
audio, text or history. Cadence checks the graph and original weights on
this Mac before use and falls back to the original Turbo model if needed.

With **Show previews** (or **Transcribe during pauses** on other models),
a full caption can show a corrected value before release. Recent excerpts keep both spoken values because the
beginning of the recording may change their meaning. Captions show spoken
shortcut triggers without substituting the saved template. Words you say
aloud and personalized spellings can still appear on screen. The final
transcript can revise a caption and expand a shortcut.

Compose recognizes document memory commands and their facts from the original transcript before applying corrections. If an edit creates a memory command, Cadence shows the original words for local review. It does not execute the generated command or send it to the writing provider. Speech recognition itself can still mishear a command. Existing confirmation steps for durable changes remain in place.

## App-specific dictionary entries

A dictionary line beginning with `[app=com.apple.dt.Xcode]` applies to ordinary dictation for that exact captured app identifier. Cadence uses the destination it already captured. This feature does not read adjacent text or enumerate running apps. The dictionary stays in local preferences. Scoped entries are excluded from Compose vocabulary processing and general recognition hints. The finished dictation can contain the chosen spelling, including when delivery fails and you use Copy Last. App scope controls substitution, not access to history.

## Switching apps while dictating

If you finish in another app, Cadence waits for you to choose a destination.
The floating panel and the menu show app names and actions. They omit your
dictation, window titles and field contents. Only choosing the original app
can bring it forward. If Cadence cannot confirm the original cursor, place
your cursor in a text field and confirm the insertion.

The microphone has stopped by the time the question appears. Cadence holds
the words in memory while you decide. **Copy text** writes the recognized
words to the clipboard. **Dismiss** or 90 seconds without a choice leaves
the clipboard alone and keeps the words available through the usual History
and Copy Last settings. A new recording also closes the question. Choosing
a destination never sends a spoken Return command to that app.

## Checking dictation delivery

Cadence checks the original field and cursor when an editor shares its selection range. In the Mac’s built-in TextEdit document area, ordinary dictation at an empty, confirmed cursor can send up to 64 UTF-16 units in a single keyboard event. Some characters, including emoji, take multiple units. The larger event is addressed to the verified instance of TextEdit. Selected text, commands that press Return and Compose keep their previous limits.

After each event of grouped text, or up to 16 individual Unicode scalars in a custom editor, Cadence checks the cursor when available. A line break also ends a group. If progress stalls or the cursor moves outside that group, Cadence stops typing. It cannot recall keystrokes already sent. This check reads the selection’s location and length. It does not read the editor’s words.

| What you see | What Cadence observed | What to do |
| --- | --- | --- |
| **Typing finished** | The cursor reached the expected position in the same field. Another string of the same length could give the same signal. | Read the result before sending. |
| **Keys sent** | Cadence sent all the keystrokes but couldn't see the cursor position. | If your words appeared, you're done. Check before pasting to avoid duplicates. |
| **Insertion uncertain** | The attempt may have stopped partway, or the final status was never saved. | Compare the entry with the editor. Copy only what is missing. |
| **Not inserted** | Cadence did not type this entry. | Review the destination before copying and pasting. |
| **Copied to clipboard only** | The clipboard accepted a copy. Cadence did not type into a field. | Choose where to paste. |

The sparkle beside the app name means cleanup or drafting may change the text. When the cursor advances as expected, **Polished** means formatting or spelling changed the recognized words and **Done** means no such change was observed. A final space alone does not count. **Copied** means the clipboard already holds the text.

An editor can draw a blinking cursor without sharing its position with macOS. Cadence asks for the selection range, or one range from the editor’s list if the usual answer is missing. If the position is unavailable at the start of dictation, Cadence can check the same field again once the microphone is running and before typing. A later position must be empty and stable. It cannot authorize replacing selected text or pressing Return. A timeout requires a readable position before typing. These checks never read the editor’s words.

**Not inserted** means Cadence stopped before typing. An editor can briefly report a different cursor while laying out text. Cadence can check twice more, 16 ms apart. If an editable field temporarily stops reporting a known empty cursor, Cadence can also check for it up to three times. Both paths require two consecutive confirmations of the original cursor, field, window and app. Selected text, an app switch or a spoken Return command rules out this automatic recovery.

If the cursor is still unavailable before any typing, **Your text is ready** can appear for up to 30 seconds. Click a text field in the original app, then choose **Insert here**. Cadence checks for a single empty cursor at the new location. The panel shows no transcript and cannot take keyboard focus. **Copy text** puts this recording on the clipboard. **Dismiss** keeps the clipboard unchanged. Your usual History settings apply. Starting another recording or deleting this one closes the offer.

Cadence never uses this retry after typing has started. A local diagnostic can distinguish a missing reply, a timeout and an invalid reply. It contains no cursor position, app name or text.

When the last dictation was not inserted, open the Cadence menu and choose **Copy dictation that wasn’t inserted**, then paste where you want it. The command uses the current Copy Last result and respects History and expiry settings. If the result changes while the menu is open, the old command cannot copy a different recording.

**Check editor** means a write may have stopped partway or lost confirmation. **Check field** means Cadence could no longer verify the field or cursor. **Clipboard changed** means Cadence preserved newer clipboard content. **Audio interrupted** means the transcript may be incomplete. **Return sent** means Cadence sent the Return key but cannot tell whether the editor submitted anything. Cadence never automatically repeats an uncertain insertion. When analytics are enabled, the delivery category distinguishes clipboard writes, keyboard events and cursor observations without including positions or text.

In the expanded idle bar, a review menu replaces Copy Last when
delivery is uncertain or Return was skipped. Check the original field
before pasting. **Copy full transcript** copies everything. **Copy unsent
text** appears only when Cadence knows where it stopped typing. Neither
action presses Return. If nothing was inserted, Copy Last stays one click
away. The control holds a reference to the displayed result without
retaining its words. If the result changes or expires, reopen the control.

## Editing a Compose draft

**Edit** in Compose review lets you correct an ordinary draft locally. Saving the edit creates a version in the active session without requesting another generation, writing to the clipboard, inserting text or adding a history entry. A later explicit Copy or Insert uses the current version and follows the existing history and chosen-draft memory settings. The original dictation stays separate. Apple Intelligence can refine the current draft locally. For a draft created with OpenAI Direct, **Refine** records your requested change on this Mac. You can review the exact text, model and editing instructions before choosing **Send to OpenAI**. This includes any manual edits in the current draft. **Keep draft** or Escape cancels that revision without sending it. The draft stays available for editing, copying or inserting.

In the Compose notch, choose **Show changes** or select an earlier draft
under **Earlier drafts**. When the numbers can be matched, **Review earlier
numbers** opens a local edit with the earlier figures and current wording.
If several sentences have changed numbers, expand **Choose numbers by
sentence**. Select the price, for instance, to keep the latest seat count
in another sentence. **Review selected numbers** opens the combined draft.
Numbers within a single sentence stay together.
This works on editable drafts from cloud providers too. No new writing
request is sent. Choose **Save edit** to keep the preview or **Cancel** to
discard it. The original transcript is excluded from this shortcut.

When local voice refinement is available, say “Restore figures from draft
two” to bring back the numbers from an earlier draft while keeping newer
wording. Cadence matches sentences by the text around the numbers. Each
numbered sentence must have one matching counterpart. The merge runs on
this Mac without another writing request. If you also say “use the shorter
opening,” Cadence can shorten a greeting such as “Hello Jo” to “Hi Jo”
while keeping the rest of the current sentence. Check the comparison before
inserting. Undo returns to the version you just edited.

The session retains up to eight drafts. Editing after Undo discards the
later drafts and skips their numbers. If the requested draft has been
discarded or the sentences no longer match, your current text stays intact.

Say “Compare with draft two” to review one earlier version, or say “Undo”
or “Redo” for a single step. If you name two drafts in one comparison or
combine Undo and Redo, Cadence keeps the current wording and asks for one
choice. Retrying a failed local rewrite reuses the same draft and instruction.
It does not record again. After a partial insertion, check the destination
before using **Copy unsent text**. Repeating the full insertion could duplicate
words that already reached the editor.

When History is enabled and readable, the first save precedes typing and warns that an insertion may be incomplete. This also applies when Cadence knows the starting cursor. The final observation can replace the warning or add a boundary for unsent text. A clipboard-only attempt starts as **Not inserted** until the copy succeeds. Earlier entries without a delivery status offer no confirmation. A preferences write cannot guarantee that the update has reached disk before a crash.

## Exporting dictation history

In the History filter menu, turn off **Include original Compose dictation** to hide separate originals from search, excerpts, detail and export choices in the current view. This does not delete stored originals. Opening a new view can show them again.

History exports and standard meeting Markdown use literal blocks for transcript text, meeting notes and generated content. Embedded Markdown appears as text in readers that honor these blocks. Files and clipboard copies remain readable by their recipients.

Both Markdown export choices contain saved results for the archive, including sensitive details that occur in the finished text. **Results only** omits the separate original Compose dictation. **Include original Compose dictation** adds it where available. Neither option redacts the result. If the archive changes while the save panel is open, Cadence asks you to start the export again. Choose a private folder. A sync service can copy an exported file, and deleting history in Cadence leaves exported copies in place.

## Pausing dictation history

**Settings → Privacy → Save dictation history** starts on to preserve existing behavior. Switch it off to stop adding Dictation and ordinary Compose results to the saved archive. Prior history remains visible, searchable and exportable. Turning saving off also clears the temporary original words from the last saved dictation. Enabling saving again applies to new recordings. An action started while saving was off, or interrupted by switching saving off, cannot become eligible through retry, refinement or a later change of preference.

For results that would otherwise enter history, Copy Last keeps only the latest final text in memory for up to two minutes. The temporary copy is excluded from history search and export. **Forget** in Dictation history removes that copy sooner. Expiry or forgetting disables Copy Last until a fresh eligible result arrives. Existing saved entries can still be copied individually. A reviewed Compose draft can remain in its active session independently of this temporary copy.

This setting controls the history archive. It does not clear an editor or system clipboard, change provider requests, disable separately enabled Compose memory or affect meeting storage. It does not change the exclusions for selected text and memory-backed drafts.

## When History cannot save

If Cadence finds unfamiliar entry fields, duplicate identifiers or unreadable data, it leaves the original archive alone. New eligible results are available in memory until quit. If another session changes the stored archive, Cadence refuses a stale overwrite. Cadence uses a nonblocking lock file containing no history while comparing, writing and reading back the archive. If another Cadence writer holds it, the update stays unsaved and available for retry. A readback cannot guarantee disk durability or prevent edits by other software.

The **Unsaved** filter shows entries whose last update could not be confirmed. With saving enabled and the archive readable, **Retry saving all unsaved entries** checks the displayed revision and retries the complete eligible archive, including separate Compose originals. Search filters have no effect on saving. A conflicting archive is left alone.

**Export unsaved results** includes entries whose updates could not be confirmed, independent of any search. **Export matching results** includes every match in the current search or filter, even when only the original dictation matched. Both export final results without a separate original. If the selected filter, unsaved set, archive revision or saved history bytes change while the panel is open, Cadence asks you to review the entries again. The final text itself can contain sensitive words. Choose a private destination. Temporary results from recordings with History off are excluded.

## Withdrawing access after rollback

When Compose is off, use Settings → Privacy to remove saved provider entries or forget previously enabled saved memory. Removing a provider affects its local configuration and credential. It does not revoke a remote key. Confirmed **Forget all saved facts** retires the paused draft even if Cadence cannot access the store. Failure to confirm deletion means records may remain. If removal succeeded but opening the empty store failed, use **Retry opening saved memory** in Compose settings. This action requires existing consent and uses the existing local domain and key.

## Removing a saved entry

Open a transcript in Dictation history, select the trash button and confirm **Delete entry**. This removes the selected entry from the local archive, search results and future exports. For Compose, it removes the stored draft and its original dictation together. If the entry changed while confirmation was open, review the new version before trying again.

Cadence also clears any temporary original or recovery copy tied to that entry. Removing the latest saved entry disables archive-based Copy Last for the rest of this session until another eligible result arrives. You can still copy older entries directly. A pending completion from the same Compose request cannot add the entry back.

This action leaves the active Compose editor, separate memory settings and saved facts, system clipboard, destination apps, earlier exports, backups and any provider records unchanged. It does not guarantee secure erasure from the underlying storage.

## Original words after dictation

When Cadence changes recognized words during formatting, correction, command handling or shortcut expansion, **Original words from last dictation** lets you review the speech recognizer’s text before those changes. This can include a spoken command. Copy original copies it as plain text and never executes it.

With history saving enabled, **Choose changes to undo** compares this original
with the latest saved dictation on this Mac. Select individual changes and
review the full preview before copying. The preview can include a spoken
command or text already in your editor. **Copy preview** puts the whole
preview on the clipboard as plain text. It never presses Return, edits the
history entry or types into an app. A grouping can include adjacent edits.
If the comparison exceeds its limits, Copy original remains available.

The comparison is computed only on request and expires with the original.
The preview does not extend that deadline. Switching off history saving
also removes access to the comparison.

Cadence holds one changed original in memory for up to two minutes. Forget removes that copy sooner. Replacing the latest history entry or quitting the app also removes access. The extra version stays out of saved history, Markdown exports, analytics and provider requests. When history saving is on, the usual finished transcript remains in local history. Forget does not clear text you already copied to the system clipboard.

## Audio

Cadence records audio only while you are using Dictation, Compose voice capture, or meeting capture. Audio is processed locally for transcription. Cadence does not send audio to a Compose provider or analytics.

Dictation and Compose keep up to about 800 ms of opening sound in memory after recording starts, so a quiet first word can reach the recognizer. A quick release with no detected speech leaves the editor, clipboard and History alone. If the built-in speakers are already playing through the built-in audio route when capture starts, Cadence requests macOS voice processing to reduce playback reaching the built-in microphone. It falls back to ordinary capture if unavailable. This does not activate screen or system-audio recording and cannot isolate every competing voice.

## Transcripts

With history saving enabled, Cadence stores dictation transcripts locally on your Mac so you can copy them again from the menu bar. When you successfully insert or copy an ordinary transcript-only Compose result, Cadence also stores the final composed text and its original dictation together in local Dictation history. This lets the history preview show the final result while the entry detail preserves both versions. Choosing an unpolished fallback stores it as an ordinary dictation rather than labeling it as composed. Selected-text rewrites are excluded, as described below. Meeting notes, saved meeting audio, transcripts, and summaries stay local on your Mac. Transcript text is not sent to analytics.

If Compose is still preparing a new recording, choose **Cancel recording
startup** in the menu bar. A pending editor lookup or speech model load
can finish in the background. Cadence checks cancellation before opening
the microphone. Once recording starts, the menu bar icon changes to show
that Cadence is recording.

Choose **Record words only** in the Cadence menu bar to review a local
transcript before inserting it. This option is also available when a writing
provider cannot start. Choose **Stop and review** or press the enabled
Compose shortcut to finish. The recording skips writing providers, selected
text, fact retrieval, commands and shortcut expansion. It leaves your
provider settings unchanged. The speech model must already be available
for disconnected use. Copying or inserting follows your history setting.

When encrypted saved memory is open, **Record saved memory command** in
the menu bar starts a separate local recording. The startup recovery panel
calls this option **Memory only**. Choose **Stop and review** or press the
enabled Compose shortcut to finish. This mode accepts saved fact commands for
the verified TextEdit document. You can inspect, save, correct or forget
facts. Changes still require confirmation. It skips writing provider
selection, writing defaults, selected text and shortcut expansion. Ordinary
speech and interrupted commands cannot become drafts, history entries
or insertion text through this mode.

If a draft was paused, return to the original saved document before the
deadline and say “Cadence, recover my draft” in **Memory only**. The same
document, permission and fact checks apply. You can inspect the saved
facts, edit the recovered text locally and explicitly copy or insert the
version you choose. Neither recording appears as an alternate draft.
Recovery makes no generation request and does not enable voice refinement,
screen context or history. A local speech
model is still required. The next normal Compose recording uses your usual
provider settings.

While Compose is writing a first draft from your current recording, **Use my words** stops
waiting and opens the speech transcript for review. The same action is
available if the provider is unavailable, cannot handle the request or
rejects its size. You can also review the recording if Cadence cannot parse
a spoken literal or rejects a draft that dropped a recipient restriction.
For example, you can shorten a long transcript in the local editor without
recording again. The rejected model output stays out of the editor. Retrying
the request invalidates the previous review button. Cadence cancels pending
generation when you choose your words and ignores late results. This action makes no new provider request and does not
copy or insert anything automatically. A provider may still finish processing
a request it already received. The action cannot recall anything already sent.
If a local draft used document facts, Cadence drops the draft and its fact
references from the review session. Only your recording’s transcript is
available for editing. The source facts remain saved. Selection rewrite
instructions, memory commands and recovered recordings are ineligible. Both routes require an explicit Copy or Insert before saving the
words as ordinary dictation. Record Again preserves this choice. A separate
Compose invocation uses the configured provider.

Current Compose speech, provider request, generated draft, and retry payload remain only in the active in-memory Compose session until you successfully insert or copy the result. At that point, with history saving enabled, ordinary transcript-only Compose saves only the original dictation and chosen output to local Dictation history. The selected-text preview below does not save its source or generated result to history, including after Copy or Insert. Cadence does not save failed, discarded, cancelled, or merely reviewed Compose drafts, and it does not write a separate content-bearing Compose recovery journal.

When an editor check interrupts Compose between batches, **Copy unsent**
copies only the characters Cadence never attempted to type. Earlier keystrokes
may still be missing from the editor. Check the destination before pasting.
The recovery control retains a position in the current review, rechecks any
required source permissions on use and expires when the review ends. Copying
this fragment does not create a history item or save a draft to memory.
The system clipboard receives the fragment only when you explicitly copy it.

## Optional Compose cursor protection

**Settings → Compose → Require original cursor** is off by default. Turning
it on allows Cadence to read the cursor position and selection length of the
pinned field using Accessibility. It takes the first reading when Compose
captures its destination, before microphone startup. The check reads no
editor text. The two numbers stay in the insertion service for the action
and are excluded from model requests, history, logs and analytics.

If the field does not provide a range, review shows **Copy only** and
explains why. Changing the setting clears the stored position and makes
the current draft copy-only too. This notice uses capture metadata without
querying the editor again. A cursor move after capture is checked when you
try to insert. If it moved, use Copy. While typing,
Cadence checks progress between batches and at the end. A mismatch may mean
some text already reached the editor. Inspect it before pasting. A matching
position cannot prove text equality or detect a change that was reversed
between checks. The separate selected-text preview still requires its own
permissions and checks.

## Optional Local Selected-Text Preview

Selected-text context is off by default. It requires both the local-context switch and the separate TextEdit allowance, under the current disclosure. Accessibility permission alone does not enable it. TextEdit native text fields are the first provisional adapter; real Accessibility behavior and generation quality still require controlled verification. Browsers, unknown surfaces, secure fields, and other apps are unsupported in this preview.

When enabled with Apple Intelligence selected, an explicit Compose invocation may read only the selection in its pinned TextEdit field. The microphone starts before the optional read. The read has byte, metadata, and time limits; incomplete or stale selections are discarded. A command such as “Make this shorter” may then rewrite that selection. Ordinary speech remains transcript-only, and reply context, nearby content, screenshots, and memory are not enabled by these controls.

The recognized speech determines whether a request needs a selection or a conversation. A shortcut or dictionary entry cannot turn an ordinary message into a request to rewrite selected text or reply to a conversation. If an edit would introduce that request, Cadence discards the optional capture and shows the original words locally. It does not dispatch a writing request. A spoken rewrite or reply keeps its original purpose even if the dictionary would erase or replace it.

During a selected-text replacement, Compose checks the cursor between batches of keyboard events and after the final batch. These checks read selection offsets and lengths only. If the cursor moves backward, leaves the expected range or fails to catch up, Compose stops and blocks another insertion attempt. The draft remains available for Copy while the original authorization is valid. Check the editor before pasting because some text may already have landed.

The original source remains in memory for that action. It is not put in the spoken transcript, saved to history, logged, exported in diagnostics, or sent to a cloud provider. Its generated draft is also excluded from history because this capture permission does not authorize retention. Copy and Insert are explicit user actions; insertion rechecks the original selection after restoring its exact field. Changing or disabling either setting clears dependent work and reviewed drafts. Accessibility is checked at each use and monitored while the opted-in action is active. Cancelling ends capture immediately; late results cannot restore the draft. This preview does not support refining a contextual draft in place.

A failed contextual rewrite never offers the spoken edit command as replacement
text. Retry uses the same pinned source and consent; Cancel clears the action.
An unchanged generated selection is labeled as unchanged, not as a completed
writing improvement. Neither outcome grants a new retention permission.

The selected-rewrite compiler uses an invocation-only capture identity, which
cannot identify a continuing conversation or retrieve memory. Its source and
output budgets reject oversized work rather than truncate selected text. It
checks the selection snapshot's 120-second use lifetime before dispatch, result
acceptance, Copy and insertion preflight. Expired work cannot be retried against
the old snapshot; start a new Compose request. This expiry check does not promise
immediate background erasure or retention beyond the existing action lifetime.

The source indicator can show the exact selection used by the current reviewed
draft. Opening it rechecks access. Excluding that source applies only to the
current request: the previous draft remains labeled with its original source,
can be copied explicitly, and cannot be inserted or regenerated from that
excluded selection. Source inspection adds no capture, cloud transmission or
history retention. **Record new message** discards this draft and records a new
message without reading selected text for that action. Record Again also honors
exclusion; this does not change capture preferences for later independent requests.
Disabling access still clears the source and dependent draft.

**Refresh selection** explicitly discards the old draft and reads the current
selection from the original pinned field under the current local capture setting.
It creates a new action and source snapshot while reusing the spoken edit; it does
not record audio or insert text. The prior draft and selection are not input to
the new generation. Cancellation or revocation invalidates delayed refresh work,
and a failed refresh never exposes the editing instruction as a message fallback.

Existing cloud consent covers only the transcript-only fields below. Selecting a cloud provider does not send selected text or silently substitute cloud generation for local context. Local capture, retention, and cloud transmission remain separate permissions.

## Local Document Session Memory Preview

The session-memory and TextEdit adapter controls are available by default, but
their separate Settings permissions are off by default. Earlier development
consent does not automatically activate this preview; it must be enabled again
under the current disclosure. After you enable the controls, Cadence can identify the
currently focused saved TextEdit document on an explicit Compose action. It
uses Accessibility document metadata and local file identity, without reading
document contents. Work starts after the microphone is live and is cleared
when the action ends or the preview settings change; subsequent use rechecks
Accessibility permission. Unsaved documents, other apps,
and cloud providers do not receive this preview.

An additional, default-off switch allows explicit spoken commands in that
verified TextEdit document: “Remember that …” saves the stated fact for the
current app session, “What do you remember for this document?” displays recent
facts, “Cadence, correct memory [old fact] should be [new fact]” supersedes one
matching recent fact, and “Forget this document” removes them. Facts expire within 30 minutes
and are cleared when the app session ends or identity/retention preferences
change. These commands are handled locally, without inserting text or saving a
Compose history entry. Ordinary speech and visible document text are never
mined for memory. A third, default-off switch may use relevant, explicitly
saved facts in a later draft for the same verified document. This use requires
the local Apple Intelligence provider; cloud providers receive no memory facts.
The fact set is bounded, checked again before generation, and frozen across
retries. If document access is unavailable, Compose continues with the spoken
request alone. Identity, retention, and local draft use have separate controls;
none authorizes cloud transmission. Changing local draft use preserves saved
session facts but invalidates any in-flight memory-backed draft.

A separate default-off switch can remember a reviewed local Compose draft
after a successful Copy in the same verified saved TextEdit document. After
Insert, remembering the draft additionally requires **Require original cursor**
and observed progress to the expected final position. Without that evidence,
ordinary insertion can still proceed under the existing settings. Cadence
does not read the destination text to establish receipt. It excludes a discarded draft, a
selected-text rewrite, or a draft made using memory facts. Copy and Insert do
not prove that a message was delivered or that its claims are true. These
records remain labeled as chosen drafts, appear only when the user asks to
inspect this document's session memory, and are not used as facts or added to
later generation. They remain in memory for this app session, expire within
30 minutes of inactivity, and are removed by the voice forget command.
Turning the chosen-draft switch off clears all session memory. This switch
does not authorize cloud transmission.

## Optional Cloud Compose

Compose can use spoken directions about tone, length, formatting, or wording
to draft the intended message. These directions are part of the same processed
dictation already disclosed below. This adds no screen reading, selected-text
capture, cross-session memory, or new provider input category.

Opening setup, choosing a provider and reviewing its data use make no provider requests. Cadence creates a setup-only consent receipt after you accept the disclosure. Changing the recipient, switching providers or dismissing setup clears it.

For OpenAI Direct and OpenRouter, **Search models** uses the key you entered to fetch the provider’s catalog. Cadence filters it on this Mac. OpenRouter also checks its list of routes eligible for Zero Data Retention (ZDR) filtering. Account settings and safety exceptions still matter. Connecting checks the selected model again, so discovery can precede the compatibility check. DeepSeek and Advanced skip catalog discovery.

**Connect and validate** sends a compatibility request to the chosen provider using its model and required generation controls. Its only messages are the following.

- System: `Return only OK.`
- User: `Cadence provider compatibility check.`

After successful validation, a new Compose draft can use the following data.

- Cadence's fixed writing instructions.
- Text dictated for the current Compose action, transcribed locally.
- The compiled behavior for the current writing environment, including any normalized Custom guidance you chose.
- Exact literals identified locally in the current request.
- The configured model and minimum generation controls.

Cadence does not send audio, selected text, window titles, nearby text, general clipboard contents, screen content, transcript history, meetings, or your Cadence analytics ID. It also excludes document titles, cursor-adjacent text, vocabulary or shortcut catalogs, exact shortcut keys, bundle identifiers, Accessibility signatures, device or account identifiers, and prior Compose turns.

### DeepSeek

Cadence uses the [DeepSeek Chat Completions API](https://api-docs.deepseek.com/api/create-chat-completion/) at `https://api.deepseek.com/chat/completions` with the `deepseek-flash` model and thinking disabled. DeepSeek can change which model serves that name. Its [model table](https://api-docs.deepseek.com/quick_start/pricing/) lists the earlier Flash name as a retired model now served by a replacement. The old connection remains visible for removal or replacement. Cadence requires review and validation before using the new profile.

DeepSeek’s [Open Platform Terms, section 5.5](https://cdn.deepseek.com/policies/en-US/deepseek-open-platform-terms-of-service.html) distinguish the data you provide as an account holder from information collected through a downstream application. The [general privacy policy](https://cdn.deepseek.com/policies/en-US/deepseek-privacy-policy.html) describes input collection, possible training, processing in China and privacy rights. It explicitly excludes downstream processing rules. Cadence cannot promise a retention period, training opt-out or deletion of API requests. Both documents were reviewed on 26 December 2026.

### OpenAI Direct

Approving a connection authorizes ordinary drafting. **Refine** requires a separate decision for each remote edit. Only **Send to OpenAI** sends the current draft, the transcribed change and the editing instructions shown in that review. The request uses the same provider and model with no other draft versions, original prompt, microphone audio or extra context. Local commands such as Undo stay on this Mac. Cadence checks the provider, credential, model, draft version and destination again before dispatch. A failed request keeps the previous version and cannot automatically resend it. Cancelling after sending cannot retract data already delivered to OpenAI.

OpenAI Direct sends generation requests to `https://api.openai.com/v1/responses` with the selected model and `store` set to `false`. Cadence does not use server-side conversation state. The [API data controls](https://developers.openai.com/api/docs/guides/your-data) describe training as opt-in and explain that abuse-monitoring logs can include request content. By default those logs can be kept for up to 30 days, with exceptions. Storage settings alone cannot establish that a particular account has zero retention. Reviewed on 26 December 2026.

### OpenRouter

Cadence uses `https://openrouter.ai/api/v1/chat/completions` with a single selected model. It requests [ZDR routing](https://openrouter.ai/docs/guides/features/zdr) and [denies data collection](https://openrouter.ai/docs/guides/routing/provider-selection) in every generation and validation request. OpenRouter may keep metadata, and [prompt logging](https://openrouter.ai/docs/guides/privacy/data-collection) depends on account settings. A ZDR request can still include Safety Retention endpoints if your account permits them. Content may also be retained for safety review, reporting or legal preservation. Check account settings, guardrails and any personal upstream key agreement before sending drafts. Reviewed on 26 December 2026.

New disclosures for DeepSeek and OpenRouter apply to those connections only. Old entries stay visible. Review and reconnect in Compose settings before using one again. OpenAI Direct, Advanced and on-device connections retain their existing disclosure version.

### Advanced OpenAI-compatible endpoints

Advanced setup accepts one user-entered HTTPS API base URL, model identifier, and bearer key for a narrow, non-streaming Chat Completions request. “OpenAI-compatible” describes the request format only. It does not mean OpenAI operates the endpoint or that OpenAI's privacy, security, retention, training, or deletion terms apply. Cadence cannot verify the endpoint operator. Review that operator's policies before connecting.

## Provider Credentials and Consent

- Searching a remote catalog sends an authenticated request to the disclosed provider. Choosing a model and connecting are separate actions. The discovery session clears its temporary credential when it finishes. The setup form can retain the entered key while you continue configuring the connection.
- Search and connection each have a 15-second network allowance. Cancelling cannot recall an already transmitted request. Keychain operations and local cleanup may finish later.
- A failed validation leaves the candidate key unsaved. After validation, Cadence stages the key before saving the provider library. Cancellation after that save can leave a connected provider. If cleanup fails or the library cannot be read safely, a staged key may remain in Keychain until reconciliation.
- After validation succeeds, Cadence stores the key as an app-scoped, non-synchronizing generic-password item in macOS Keychain. Non-secret provider configuration and the accepted disclosure version are stored separately.
- Replacing a key or endpoint validates the candidate before swapping the working configuration.
- Disabling a provider stops new Compose requests but retains its configuration and Keychain item.
- **Remove {provider} from Cadence** stops new requests, cancels and suppresses in-flight work, and removes the local key, provider configuration, acceptance record, and current Compose buffers. It preserves Dictation history, meetings, audio, writing preferences, permissions, and shortcuts.
- Local removal does not revoke a key at the provider, retract requests already sent, or delete data the provider holds. Use the provider's own key-management and privacy routes for those actions.
- A recipient-origin change or material egress-contract change requires a new local acknowledgment before another provider request.

## Permissions

Cadence asks macOS for:

- Microphone access, so it can record while you dictate.
- Accessibility access, so it can insert text into the focused app.
- Input Monitoring access, so global shortcuts work when other apps are active.
- Screen Recording access, so meeting capture can capture system audio. Cadence excludes its own process audio from system-audio capture.

## Analytics

Analytics are optional and off by default. If enabled, Cadence sends privacy-safe product events such as:

- App launch.
- Permission setup status.
- Settings changes.
- Dictation started, completed, or failed.
- Meeting capture started, stopped, completed, or failed.
- Coarse duration and character-count buckets.

Analytics do not include:

- Audio.
- Transcript text.
- Vocabulary terms.
- Exact shortcut keys.
- Dictated app names.
- Raw error messages.
- Saved meeting audio.

Events include a timestamp and a random installation identifier stored in preferences. Cadence creates that identifier on the first eligible analytics send after opt-in and can reuse an existing identifier. Only allowlisted event names and coarse properties are sent. Session IDs and exact measurements are excluded. The analytics client rejects redirects, ignores cached responses and disables cookies, URL caching and shared credential storage. It only reuses an identifier with the exact expected prefix and UUID length.

Turning analytics off in Settings cancels tracked requests and removes the installation identifier from preferences. Starting with analytics disabled also clears an identifier left by an interrupted opt-out. Events already received cannot be recalled. A later opt-in creates a fresh identifier on the next eligible event.

Compose's local diagnostic ring is separate from analytics. It contains at most 200 events and seven days of minute-rounded, closed-enum setup/generation/recovery outcomes. It contains no content, app or writing-environment identity, key, endpoint/model detail, prompt/response, raw error, stable device/account ID, or exact timestamp. It is never uploaded automatically. Settings lets you inspect the disclosure, export the JSON to a location you choose, or clear the ring.

On load and export, Cadence drops out-of-window events and rounds retained timestamps down to the minute. New diagnostic files are readable and writable only by their owner. If the saved file is unreadable or uses an unfamiliar format, new events stay in memory until Cadence can read that file again or you explicitly clear it. Clearing ends any pending export and retires any older read before removing the saved file. If removal fails, Cadence reports that the disk copy may remain. An export you already saved remains in its chosen location.

Release one sends no remote Compose telemetry through the persistent PostHog identity. If a future release adds remote Compose telemetry, it must use the documented typed allowlist and a per-launch identity, and it remains subordinate to the analytics opt-in.

## Contact

For questions about Cadence privacy, contact Darsh Shah.

### Built-in on-device Compose

New installations select Apple Intelligence as the Compose provider. It uses
`SystemLanguageModel.default` on this Mac, without an API key, cloud account,
HTTP transport, or remote consent receipt. It requires macOS 26 or later and an
available Apple Intelligence model. Cadence checks availability again before
acquiring and dispatching requests. Unavailability does not select a cloud
provider automatically.

Existing cloud selections, disabled configurations, and removals are retained.
Choosing Apple Intelligence in Settings retains saved cloud configurations.
A cloud provider still requires the existing explicit setup and disclosure.
Ordinary on-device Compose receives the current processed speech, writing
guidance, and exact literals. An explicit local Refine action additionally sends
the current in-memory draft and the new voice instruction to the local model.
If local generation fails temporarily during refinement, **Retry refinement**
reuses the current draft and edit instruction in memory. It checks the original
target, provider authorization and any active fact permissions again. It does
not start the microphone, include a rejected model response or retry automatically.

**Retry drafting** uses the active request and its existing provider route. For a cloud route, choosing Retry can transmit the request again. A failed correction can change how the original words are presented to the model. Cadence keeps the decision to use the corrected wording in memory and excludes the rejected response from the repair prompt. A requested delay of up to 24 hours applies to that failed request. Expiry alone does not transmit content or start recording.

The separately enabled TextEdit selected-text preview can send its approved
selection to that same local model. With separate default-off controls, an
explicitly saved fact from the same verified TextEdit document can also enter
a local draft. These local context paths are not enabled for cloud providers.
No active provider path receives screen pixels, app identity, saved history, or
cross-session conversation memory. A fact-backed draft is excluded from ordinary
Compose history and is invalidated if its source fact changes or access is
revoked before Copy or Insert.

Choosing **Edit** on a draft that used document facts rechecks the original
document, permission and facts before opening the editor and again on **Save edit**.
The edit stays in the current review session. It does not update the source facts,
enter Compose history, call a writing model or insert text. The same restrictions
apply after Undo and Redo. On macOS 15 and later, Cadence disables system Writing
Tools in this editor for drafts that used facts.

In the draft’s fact inspector, select **Leave out of next draft** beside
one or more facts. Identical copies in saved and session memory are linked.
Changing the checkboxes makes no model request. Choose **Regenerate with**
the remaining count to replace the draft. **Regenerate without
facts** uses only the original speech and writing settings. Regeneration
discards manual edits and refinements. If several versions exist, Cadence
asks before discarding them. **Keep my drafts** and **Done** leave the
versions unchanged. Once discarded, edits cannot be restored by Undo,
even if the new generation fails.

Later exclusions accumulate and retries keep them. Cadence checks that
the draft version and the included sources are still current. Removing a
fact from a request leaves both memory stores unchanged. Information you
spoke yourself can still appear in the new draft. When all facts from one
store are excluded, the new action drops its comparison copy for that
store. A partially used store keeps its complete snapshot in memory to
detect changes. Only the included facts enter the new writing request.

The fact inspector compares tentative details with draft wording on this
Mac. The indicators are suggestions for review. An omitted detail or a
paraphrase may be flagged, and unrelated statements can share a date or
word. This comparison makes no additional provider request. Cadence reuses
only warning categories and fact positions for the current review. Changing
the draft or either fact source clears those cached warnings. The warnings
cannot authorize access, insertion or a retry.

For recognized on-device style and reply-drafting commands, Cadence separates the writing direction
from the message before requesting a rewrite. It retains the full original
transcript locally for existing history and recovery. This does not capture a new
data category, send text to a cloud provider, or add cross-session memory.

### Roadmap context and memory boundaries

The screen preview is off by default. With the context preview enabled on
macOS 15.2 or later, eligible local Compose reviews can offer **Use screen**
in the notch. **Choose window** requests Screen Recording access if needed
and opens the system picker for the original window. Cadence uses local
optical character recognition to read visible text. The window may contain
private material beyond the message you want to answer.

Inspect the recognized text before choosing **Use text for draft**. This
second approval allows the local Apple Intelligence route to receive the
recognized lines, spoken request and protected literals. The screenshot
stays out of the writing request. The result is copy-only. This path adds
no screenshot, source or draft to History or memory. A copied draft remains
on the system clipboard independently of the review.

The review has a three-minute consent limit and a two-minute source limit
from capture, whichever comes first. Screen sleep, Mac sleep, user switching
or a changed Compose revision retires the preview. Scheduling can delay
visible dismissal. Closing the review cannot recall work already dispatched.

Session facts have a separate, default-off voice retention flow for verified
saved TextEdit documents and last only for the current app session.

The encrypted persistent-memory preview has a separate default-off rollout
gate and Settings confirmation. Confirmation can create an encrypted local
store and Keychain key for verified saved TextEdit documents; activation alone
does not capture or save a fact. Exact voice phrases can prepare a fact to save,
inspect current facts, propose an exact correction, or propose forgetting facts
for the verified document. Save, correction, and forget require a visible
confirmation. These commands do not contact a writing provider, insert their
spoken text, or enter Compose history. A forget confirmation is rejected if
saved facts change after its review. A separate default-off control can allow
relevant saved facts from that same verified document into an Apple Intelligence
draft. Cloud writing providers never receive them. Local voice refinement uses the reviewed draft without appending the saved records again.
Review, refinement, Undo, Copy and Insert recheck the exact local fact set.

Open the facts control in review to see each included fact’s source
(Session or Saved), scheduled expiry in local time and whether it is a
correction. Session facts also disappear when Cadence quits. These labels
stay on this Mac. Only the authorized fact text enters the local writing
request. Removing a fact from the next generation removes its label too.

Before sending facts to the local writing model, Cadence checks the
earliest included expiry. That deadline also applies while the model is
writing, during review and while refining the draft. At expiry Cadence
requests cancellation, drops late replies and clears the draft and its
revisions. Sleep or scheduling delays can defer the visible update.
Copy and Insert independently check access.

When a notice shows facts or chosen drafts, Cadence closes it after two
minutes or when the first displayed record expires, whichever comes first.
Done and Escape close it sooner. Sleep, screen sleep and switching users
also dismiss these notices when the system delivers the notification.
Closing a notice leaves the stored facts alone. Scheduling delays can
affect when the change becomes visible.

A save, correction or deletion normally allows 60 seconds for confirmation.
An earlier record expiry can shorten this window. Both reviews show the
deadline. After it passes, repeat the request to review the current records.
Document-wide deletion checks the identities of the reviewed facts again.
If Cadence observes Accessibility permission being withdrawn, it clears
the paused draft and invalidates active document context. This does not
erase the saved memory library.

While a Cadence review control owns focus, TextEdit must still have the
original editor selected for document memory access. Cadence uses window,
editor and file metadata for this check. It does not need the document body.
If the identity cannot be established, memory may be unavailable. This
includes a new window when all 16 tracked windows are still live.

For a short correction, say “Cadence, correct saved memory Nila should be
Neela.” Cadence searches the current verified document’s explicit saved
facts locally. It proposes a replacement only if the words match one whole
fact or one isolated phrase in one fact. It shows the complete old and new
facts before saving. If the phrase is repeated, use more of the sentence.
Partial matches are case-insensitive and preserve surrounding punctuation.
Check names, numbers and abbreviations in the preview. The recognizer can
mishear spelling or supply sentence punctuation. Until you confirm, the old
fact stays active. A confirmed replacement starts a new retention period.

To remove one fact, say “Cadence, forget saved fact the client is Neela
and the pilot is tentative.” Use the entire current fact. Cadence ignores
case, surrounding sentence punctuation and repeated spaces. A name or
fragment alone cannot select a longer fact. Missing or duplicate matches
leave the document unchanged. Review the displayed fact before choosing
**Forget fact**. The encrypted store removes that fact and its linked
earlier corrections together. The separate **Forget facts** confirmation
removes all saved facts for the document. Neither operation erases backups
or recalls copies outside Cadence.

A changed or forgotten fact invalidates the draft. While typing a draft based on
session or saved facts, Cadence checks those facts before each new batch of
keyboard events and again before reporting success. If access changes, Cadence
stops posting and clears the dependent draft. Check the editor before starting
again. Previously posted text can remain in the document.

Turning the preview off stops access without erasing records. A separately confirmed Forget all action removes Cadence's current
encrypted records even while the preview is off. Older encrypted copies may
remain in device or system backups. No cloud provider receives durable facts.
Encrypted-file and key-lifecycle tests still use synthetic data and injected
key stores; no real Keychain integration has been certified.

If focus moves during local generation, Compose can hold one validated draft
in memory until the first supporting fact expires or two minutes pass,
whichever comes first. The pause notice shows the deadline. **Keep for
recovery** closes the notice without extending the deadline. **Discard
draft** immediately removes the temporary copy and keeps the saved facts.
Recovery requires a still-verifiable original TextEdit window and saved
document, access permission and local saved-fact use.
The temporary copy includes the processed request, draft and fact snapshot.
It never goes to disk, history or the clipboard automatically. A later
interruption replaces it. Selected text, mixed session facts and drafts with
excluded facts are ineligible.

Focus the original saved document and choose **Review here** on the pause
notice. This opens the existing result without recording audio or starting
a writing model. If another document has focus, switch back and try again
before the same deadline. Copy and Insert each require a separate action.
If you closed the notice, focus the original document and open Cadence’s
menu bar icon. Choose **Paused Compose draft → Review in original document**.
The menu also offers **Discard draft**. It displays the deadline without
showing the document name, facts or draft text. It is available between
Compose sessions until the draft is used, discarded, replaced or expires.
You can also say “Cadence, recover my draft” in Compose. All recovery paths
check document identity, permissions, consent revision and exact facts again
before restoring review. A different document receives
no draft or source details. Recovery consumes the temporary copy and binds
review to the new capture. In the Compose notch, **Edit** creates a local
version. **Show changes**, Undo and Redo work with the recovered draft and
its edits. Saving checks the document and supporting facts again. Editing
a name in the draft leaves the saved fact unchanged. Regenerating without facts keeps the prior recording
out of transcript recovery, screen context and history. You can still review
and explicitly copy or insert the regenerated draft. Disabling saved-fact
use, forgetting the facts, quitting or reaching the time limit ends recovery.

A content-free namespace owner preserves the identifiers needed to reopen the
encrypted store. Reading it grants no capture or retention permission; explicit
creation does not provision a Keychain key by itself. Missing or corrupt
identity metadata cannot silently replace an existing encrypted store. See
[memory storage ownership](scribe-memory-storage.md).
The implementation ledger records which user-facing integrations remain open.

### Explicit global writing defaults

Global tone and concision choices are saved only through the Settings Save action
and remain until Reset. They start disabled and are not inferred from drafts.
Their local versioned payload contains only fixed style choices, without content
or app/account identities. Compose snapshots them for a new recording and sends
only their compiled writing guidance to the selected provider under its existing
setup boundary. They do not activate screen capture, memory, or cloud providers.
Malformed or newer records are preserved and not applied; an explicit recovery
action can remove the unreadable global-default record.


### Dictionary input

The dictionary button reads the current selection only. If there is no selection
or Accessibility cannot read it, Cadence leaves the dictionary unchanged.
To import copied text, choose **Add Clipboard Text to Dictionary** from the
button’s context menu or VoiceOver actions. This explicit command reads the
current clipboard text and adds it to vocabulary.

### Automatic dictation backup

Cadence prepares the text item before clearing the clipboard and checks
ownership again before writing. Clearing and writing are separate macOS
operations. A competing copy can still race a write, and a failed write
after clearing can leave the old contents unavailable. Cadence does not
read or restore the old contents to repair this.

At the start of dictation, Cadence records the macOS clipboard change counter
for that session. This check reads no clipboard content. If there is no external
target or the target is noneditable, Cadence normally copies the result.
An unknown editor normally gets a clipboard backup before a typing attempt.
If the counter has changed, Cadence skips both the automatic copy and any
typing that required the backup. You can retrieve the transcript from local
history with **Copy Last**. Confirmed editable fields can still receive text
directly. Explicit copy actions replace the clipboard at your request.

The counter check and the system write are separate operations. Another app
could still change the clipboard during the write itself.

When macOS identifies a secure text field or secure editable ancestor before
recording, Cadence stops before opening the microphone. If the target becomes
secure during dictation, the final check blocks automatic copying, typing and
Return. The completed dictation follows the normal local history policy.
Some apps do not expose secure field metadata. Avoid dictating passwords.

### Spoken Return and field identity

When available, Dictation holds temporary Accessibility references to the
focused field and its window for the current action. It compares those
references before typing. If the field or window has changed, retrieve the
transcript from local history. When the field exposes a cursor position and
selection length, Cadence holds those two numbers in memory and checks
them before typing or backing up the transcript to the clipboard. If either
number changes or becomes unavailable, use Copy Last. The comparison
reads no editor text. The offsets are never saved, logged or sent to a provider.

The optional spoken Return command can send a message in some apps. It
requires the same configured phrase at the beginning and end of capture.
Cadence checks the transcript before vocabulary corrections and shortcut
expansion. It treats common English negations, examples and questions as
literal speech. Speech recognition and this phrase check can still make
mistakes. Leave Return disabled when accidental submission would be costly.

Cadence verifies the app, window, editable field and command setting again
after typing. If it cannot verify them, it skips Return. Check the original
field before trying again because some or all of the text may already be
there. A matching Accessibility reference cannot confirm the content of the
field. Spoken Return requires an initial cursor range and a final cursor
at the expected end of the inserted text with no remaining selection. A
standalone command requires an unchanged, collapsed cursor. These checks
cannot detect incorrect text of the same length. Editors without cursor
information still support ordinary typing. Check the text and press Return
yourself in those editors.

### Interrupted typing

For recovery, enter the last words you see in the editor. History searches
the transcript locally, including overlapping matches. If two to eight
matches exist, choose one by comparing the surrounding words. More matches
require a longer phrase. The choice is temporary. Copy checks the transcript
again and copies only the remainder. This step reads no editor text. With
history off, recovery depends on the temporary transcript still being available.

Cadence checks the destination again after speech recognition loads. Failed
field identity or security reads can stop recording or delivery. Unsupported
attributes may leave only application-level evidence. Returning to the
original app does not force a particular window or field into focus.

If you copy a full Compose draft after an uncertain insertion, its eligible
History entry or temporary copy keeps the warning. Only the attempted version
can carry a known stopping point. This is a count within Cadence’s own draft,
not the cursor position in the external app. Copying only the unsent ending
creates no additional History entry. Context exclusions still apply.

During a long Unicode insertion, Dictation and Compose recheck the destination
after each group of up to 16 Unicode scalars and after a line break if more
text remains. Cadence checks early to keep joined emoji and accented letters
together. For a single character longer than the limit or a paired carriage
return and line feed, the focus check still takes priority. If a stop falls
inside a character, History withholds the separate unsent remainder. If focus, permissions or the captured target fail verification,
Cadence stops posting further events. Dictation keeps the complete transcript
in history. Compose keeps an uncertain draft for review when its source
permissions still allow it. Check what arrived before copying or pasting.

These are periodic checks. Focus can change between checks and the system
may still deliver queued keystrokes. The checks cannot recall an event or
confirm what another app accepted.

### Interrupted speech

When the microphone engine reports a configuration change or is found stopped
at release, Dictation can still transcribe audio it already received. The
partial text follows the ordinary Copy Last and transcript history settings.
Cadence skips automatic typing, clipboard writes and spoken Return. Compose
keeps recoverable words in the local session for explicit review or copying.
It does not send the partial request to a writing provider or apply memory
commands. An interrupted spoken revision leaves the previous draft intact.

If the recognition queue fills, Cadence stops the recording at the first
buffer it cannot accept. It transcribes only the continuous audio already
accepted, using the same interrupted-recording safeguards. Later audio is
excluded even if space becomes available. Review the ending carefully.
Words after the cutoff can be missing, including a correction or negation.
If the local decoder cannot produce text, you will need to record again.
This path adds no audio file or second archive.

For an interrupted dictation, the tray warns that words may be missing
before offering **Copy partial transcript**. To finish the sentence, open
the entry in History or choose **Review** for a temporary result. Select
**Finish a copy…**. Type a correction or choose **Record ending** to speak
only the missing words. **Stop** shows the new words separately. Review
them and choose **Append** or **Discard ending**. Appending uses the latest
edits in the copy and keeps the recognized words literal. For example,
“press enter” stays in the text. If the ending itself was interrupted,
Cadence flags it as partial. You can edit the combined text before copying.

The ending uses the local speech engine. It shares microphone access with
other Cadence recordings and cannot interrupt a meeting. Stop and Cancel are also available in the status menu. Switching away
during capture, opening a saved entry over a temporary review, sleep or
switching users cancels the active take. Leaving the review discards any pending
ending. Expired or removed recordings cannot accept a late transcription.
The new recording does not create a separate history item.

Choose **Copy edited text** to place only the reviewed version on the clipboard. The original transcript
and the dictionary stay unchanged. Cadence does not send edits to a writing
provider, type them into another app or run spoken commands.

Edits live in that review until you discard them or leave it. Hiding the
temporary review also clears its edits. Editing never extends the original
two-minute deadline. Cadence rechecks the source when you copy. A deleted,
replaced or expired source cannot authorize the copy. A copy already on the
system clipboard stays there when the original expires.

### Meeting follow-up previews

In the optional meeting workspace, **Draft follow-up** builds a confirmation
question on this Mac from a selected transcript passage. The preview is
temporary. It does not generate a new stored summary, call a writing provider,
add to Compose memory, or send a message. **Copy draft** places the question,
quote, source block range and available attribution on the system clipboard.
A speaker label comes from the meeting's editable speaker list. A microphone
or system audio label alone does not identify who spoke.

**Add to follow-up** collects up to six passages from the same meeting
in selection order. Expand the follow-up to write an opening message of up
to 4,096 UTF-8 bytes or choose **Restore question** for the suggested text.
Use the arrows to move a quote with its attribution and timing. The quotes
are read-only. The opening and selection stay in this workspace while you
search or change tabs. Switching meetings clears both. Removing the last
quote also clears your opening after confirmation. **Copy follow-up** rechecks all sources
against the currently selected note and copies the whole reviewed draft.
If a speaker label changes, compare the previous label with the new
citation and choose **Use updated speaker** for each affected quote. This
keeps your opening and quote order. Copy stays unavailable until every
source is current. A changed transcript, timing or recording, or an
unresolved speaker change, requires removing and reselecting the quote.
Cadence compares the meeting, ordered quote selections and exact preview
again before claiming the clipboard. A different recording file, source,
duration or known loss of audio invalidates the old selection even if
the recording ID stayed the same. A new selection from a recording with
a known gap identifies the incomplete audio and uses the transcript
block range. It cannot offer precise playback for that quote.
Cadence never silently omits a changed qualification. **Copy this only** copies just
the individual draft above that button. Neither action sends the message.

When available, a final meeting transcript also stores the text byte offsets
and playback ranges of the audio chunks used to transcribe it. These numbers
stay in the existing meeting note. The timing index adds no second copy of
speech or audio. Follow-ups use the covering chunk range when available and
the full transcript block otherwise. These are approximate listening ranges.

**Play cited audio** uses the existing local recording and starts only
when selected. A window may include other remarks around the quote.
Playback is unavailable without a verified window or while a voice session
is active. Closing the preview, leaving Cadence or starting capture stops
the player. Listening does not create another recording or send the audio
to a provider.

### Quoting spoken shortcuts

Dictation and Compose skip shortcut expansion in recognized literal
passages, including quoted examples, inline code, email addresses and
links. Ordinary uses of a shortcut can still insert its saved text into
a Compose provider request. If the shortcut contains sensitive content,
disable spoken shortcuts before using a remote writing provider. Recognition
errors can omit the words or punctuation that mark a literal passage.

## Compose speed on this Mac

Open **Settings → Privacy → Local diagnostics → Compose speed on this Mac**
to see the latest 200 ended Compose requests in this app session. Each
sample holds an action identifier, elapsed times and an outcome in memory.
The report combines providers and draft types. It contains no transcript,
audio, editor identity or wall-clock timestamps. Cadence excludes these
samples from the diagnostics export. The existing local startup debug
message separately reports milliseconds to listening.

**Clear timings** removes the finished samples without changing the
diagnostic event history. **Clear** in Compose diagnostics clears both.
An ongoing request can appear after it ends. Quitting clears the buffer.

## Dictation speed on this Mac

Open **Settings → Privacy → Local diagnostics → Dictation speed on this Mac**
to see the latest 200 dictations that reached Stop and finished processing.
Cadence keeps elapsed intervals, an outcome and a flag for 3–10 second
recordings with the model ready at finalization. This in-memory report
contains no audio, words, app names, session IDs or wall-clock times. It
stays out of exports and analytics. Existing analytics settings still
govern the separate dictation events.

Separate shortcut rows measure elapsed time from the OS event to recognized
Dictation press or release. A modifier hold can contribute to this delay.
No key identity or event timestamp is retained in the report. Preview
agreement counts whether the complete confirmed prefix survived formatting
at a word boundary. A cached decode cannot confirm its own opening.
Excerpts are excluded. The report separates fresh final recognition from
reuse of an identical decoder input and keeps the outcome without storing
either version of the text.

Start timing begins when the coordinator accepts a request, after shortcut
recognition. The capture row ends when capture startup returns. The first
audio row ends when the first nonempty converted buffer reaches the level
gate, even if it contains only quiet input. These events can arrive in either
order. First signal to meter measures the time from crossing the level
threshold to submitting the first live waveform update. The threshold can
also detect noise. Dictation and Compose separately measure the first signal
to the first live waveform drawing by the app. An entrance animation cannot
supply that measurement. Physical key travel, display refresh and whether
the person actually saw the waveform are outside this measurement.
Only elapsed differences enter the report. A missing measurement contributes
no sample to its row.

Startup and transcript rows include attempts that reached each milestone
even if delivery later failed. Cursor rows require observed progress to the expected
position in the original field. They exclude unverified typing, clipboard
copies, command-only results, failures and cancellations. A cursor movement
cannot prove that every character arrived. P95 appears at 20 samples per row.

**Clear dictation timings** clears this report independently of Compose
diagnostics and transcript history. Ongoing work can add a sample when it
ends. Quitting clears the report.

## Teaching a spelling from history

Open an ordinary dictation in History and select **Teach Cadence a spelling**.
A short, whole-word search match can fill **What Cadence wrote** with the
spelling from the transcript. Check both fields and choose an app if the
rule should apply only there. The default applies to all apps and Compose.
Only **Save spelling** writes the dictionary entry. The transcript stays
unchanged. Removing the history entry leaves the separate dictionary rule
in place.

To move an existing rule, open Settings → Dictation → Dictionary → **Where
spellings apply**. Search by preferred spelling, spoken form or app. Choose
**Change…**, pick a single app or **Use everywhere**, review the destination
and select **Save destination**. The entire line moves, including all spoken
forms. An app-only rule stays out of Compose’s global dictionary. Moving it
to all apps also makes it available to Compose. A conflicting spelling at the
destination blocks the move. Existing app-specific rules keep priority over
global rules. Other rules for the same words can still apply in the old app.

Use **Undo** beside the saved spelling in History or Settings → Dictation →
Dictionary. For a selection or clipboard addition, you can also right-click
the tray’s dictionary button and choose **Undo Last Spelling Added Here**.
The tray receives only an identifier for undo. It never displays the saved
words. Undo restores the dictionary exactly as it was before the addition or move,
including any global rule an app-specific spelling overrode. Already written
text stays as it was.

Cadence keeps one undo step in memory until you change the dictionary,
reset preferences or quit. To remove an older spelling, edit the corresponding
line in **Custom words**.

Cadence does not infer an app from history or provide these spellings as
decoder hints. Future corrected text can be included in a writing request
under the existing provider settings.

**Preview correction** applies only the proposed spelling locally to the
full saved dictation. It skips protected passages such as links and quoted
text. When several mentions would change, each starts selected. Clear the
checkbox beside any mention to keep its original spelling, or use **Clear
all** and select just one. For example, if “Nila called Nila” refers to two
people, selecting only the second mention can produce “Nila called Neela”.
The selection applies only to the copy. A saved rule applies to every
eligible match in its scope, so skip saving if both spellings are valid.

The preview accepts transcripts up to 32,768 UTF-8 bytes and spelling fields
up to 256 bytes each. **Copy corrected text** checks that the recording is
still current before replacing the clipboard. It neither edits the original
destination nor saves the spelling. Check for partial delivery before pasting.
