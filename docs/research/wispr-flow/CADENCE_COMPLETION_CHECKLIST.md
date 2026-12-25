# Cadence Completion Checklist

**Implementation active on main · Verification paused**

**The next milestone is one complete, trustworthy workflow on a signed Mac.** Speak an update, see which saved fact helped, shorten it, undo, and insert exactly once into the correct document. Repeat while changing documents and going offline. No message gets sent.

## Remaining work at the roadmap review

The published checkpoint [464767cd](https://github.com/darshshah981/Cadence/commit/464767cd05beb515d4f4a304569d337bf4065f1e) included the seven History and recording commits. It had 170 open boxes. The subsequent roadmap review closed one source-review item. **169 of 254 boxes remain open** at this snapshot. The implementation log includes follow-up checks that overlap the numbered plan. Counts track evidence obligations and give no estimate of engineering hours or release readiness.

| Work | Open | Total |
| --- | ---: | ---: |
| Follow-up log | 33 | 97 |
| Historical checkpoints | 0 | 15 |
| 1 · Integration | 10 | 12 |
| 2 · Two-document workflow | 19 | 19 |
| 3–4 · Editor delivery and capture | 26 | 27 |
| 5–6 · Writing and personalization | 23 | 24 |
| 7–9 · Meetings, accessibility and privacy | 26 | 27 |
| 10–12 · Measurements, release and final decisions | 32 | 33 |

Use sections 1–12 for a stable view of the core plan. They have **136 of 142** boxes open. The follow-up log provides finer detail. Count an item as done only when its stated evidence is available. Keep source changes separate from live results.

## Astra handoff

Start directly from `main`. No branch switch is needed. The 134 implementation commits run from the [research baseline](https://github.com/darshshah981/Cadence/commit/820cb704f2f6d412d85899487b98a06669316939) through [15c076eb](https://github.com/darshshah981/Cadence/commit/15c076ebc4806dbb74cdba443a7462cdaec8eb62), covering 117 changed files. The [original checklist](https://github.com/darshshah981/Cadence/commit/84e99277c5e5c8a4997851a10c6c48c2e3ca35be) and all 134 commits are included in `main`. The implementation has not been installed or released by this effort.

**Current instruction from Darsh** — Do not run tests, benchmarks, builds or desktop automation, or launch applications, until explicitly authorized. Do not launch editors, take focus, send keystrokes, touch the clipboard or run desktop automation on the occupied Mac. The commands below describe future work.

Start with the [development prompt](README.md) and its three reports, then read the [development evidence](../../cadence-development-evidence.md) and the open items below. The last change before the handoff prevents a cancelled Compose startup from opening the microphone after a late reply. The last recorded desktop run passed 13 of 18 cases. See [the unresolved delivery failures](../../../tools/ComposeHeadless/README.md) before planning live verification. Use the implementation log below to continue the source review.

**How to use this note** — Check a box only when the specific result has evidence. Open boxes include work that may already exist in code but lacks proof at the stated level. Record the candidate commit, result, evidence location and any exclusions. One fast component cannot establish an overall 1,000× improvement.

| Work setting | What belongs there |
| --- | --- |
| Background during this pause | Source review, implementation, documentation and review of existing evidence |
| Dedicated Mac session | Real keystrokes, editor focus, clipboard, microphone, speakers, permission changes and signed-app checks. Keep these off the occupied desktop. |
| Separate authorization | Provider traffic, expanded data access, installing a candidate, publishing code or distributing a release. Use existing permissions only within their scope. |

## Implementation resumed on main

The starting checkout and GitHub main both pointed to `1a60cbe43180fe105c84e932e1d430a5fb27d4d3`. The working tree was clean. The document-memory and calendar worktrees were left in place. The following changes are source work only. No builds, tests, benchmarks, desktop automation, launches, installation or provider comparisons were performed for this candidate.

- [x] `6627813` — Reject contradictory app and field identities. Restrict app reactivation to the Cadence handoff, check foreground ownership before and after posting, and release abandoned process references.
- [x] `d064a08` — Keep spoken style overrides on their accepted revision branch. Reuse parsed directions during writing request preparation.
- [x] `52cdebf` — Add Settings and menu controls for explicit project styles. Add continuous deadlines to active memory, recording indicators for microphone checks and ending repair, waveform timing and cancellation guards.
- [x] Document [platform and editor capabilities](../../cadence-capabilities.md) and the [session ownership decision](../../cadence-session-ownership.md).
- [ ] After authorization, compile and evaluate the integrated source. Include a clock change while a fact-backed draft is paused, a profile change followed by Shorter and Undo, and a switch to another foreground app before insertion. Leave any test that needs the occupied desktop for a dedicated session.

### Follow-up since publication

- [x] Publish the five requested commits through `d24ddbca`, including the checklist, on GitHub main. The empty [CI skip marker](https://github.com/darshshah981/Cadence/commit/91985a9037ca1dcd822f7c57dbae280e55ff41f1) preserved their original IDs.
- [x] `829b4b91` — Bind queued Compose actions to the displayed revision, retire the originating microphone lease and offer History export without separate originals. Order live captions and guard startup, stop and interrupted final reads.
- [x] `ab0d2b4e` and `882b2de7` — Save recording ownership before capture. Preserve unavailable and newer notes, pause orphan cleanup across quarantine restarts and let users retry current unsaved edits.
- [x] `b1d13fd9` and `546bf5fb` — Bound pending audio writes, stop on overflow, mark gaps after draining the admitted prefix and keep transcription errors out of attributed passages.
- [x] `1e65f15c` — Remove recursive output-folder deletion from packaging and guard against source changes during packaging.
- [x] Update [candidate notes](../../cadence-candidate-notes.md), [privacy guidance](../../privacy.md), [storage and rollback decisions](../../cadence-session-ownership.md) and the [source evidence table](../../cadence-development-evidence.md).
- [ ] Exercise the failure paths in the source evidence table after authorization. Include delayed disk writes, slow recognition, stopped startup, stale version actions, unsaved edits, interrupted exports and a changed checkout during packaging.

**Product decision** — Keep the existing model defaults and preview gates. The [paired memory probe](../../../tools/ComposeDocumentMemoryProbe/README.md) recorded a refusal on the forced retry of a tentative pilot and a wrong speaker role on both monthly-limit drafts. The retry instruction subsequently changed. Keep these exposed examples as regressions. Independently author and freeze unseen cases before changing prompts or selecting a model. Capture the actual request and route for each arm when authorized.

**Release decision** — Hold. No integrated build or signed result covers this source. The known editor failures remain open. No installation, notarization or distribution is implied by publication of source.

### Source work after the seven-commit handoff

- [x] Publish all seven follow-up commits and the updated checklist. GitHub main was confirmed at [b8b74f13](https://github.com/darshshah981/Cadence/commit/b8b74f132bb4f3e670fafc42f92e379d2850cc5e).
- [x] `c722ffbe` — Reject stale foreground samples and check Dictation ownership through short posts without a cursor. Keep their outcome unverified.
- [x] `c3bcb4da` — Share one merge rule across recording, display, summary and export. Preserve distinct speakers, origins, recordings, separate time ranges and anchored passages.
- [x] `45da0ee3` and `35f934d9` — Search current notes and speech locally, cite marked decisions and actions, separate questions from commitments and invalidate stale answers, copies and exports.
- [x] `0e18d270` — Separate joining from recording. Add sign-in cancellation, scope Calendar cache and note linkage to a connection, and guard against late refresh, sign-out and notification callbacks.
- [x] Map each workstream to [source, prior results and outstanding evidence](../../cadence-development-evidence.md#remaining-work-by-checklist-section). Update the [candidate notes](../../cadence-candidate-notes.md), [privacy disclosures](../../privacy.md) and [rollback guidance](../../cadence-session-ownership.md).
- [ ] After authorization, inspect actual delivery in pinned and unpinned fields, distinguish repeated meeting statements by speaker and time, and confirm cancellation through account replacement. Verify that Join alone never records and recording alone never opens a meeting link. Use disposable accounts and intercepted links.
- [ ] Compare search and summary results with the original passages. Include dates, amounts, ambiguous speakers and a conditional decision spanning several sentences. Check result freshness after edits, deletion and final transcription. Time long-note search separately.

The five source commits above follow `b8b74f13`. All integrated verification, independent evaluation and release gates remain open. Keep the current writing instructions and provider defaults until fresh evidence is available.

### Provider setup and paused drafts

- [x] Publish the six requested commits and checklist through [c1a352df](https://github.com/darshshah981/Cadence/commit/c1a352dfa711c6f4c0324f3b8fb852b979924679) on GitHub main.
- [x] `fd5a75c8` — Keep disabled providers visible. Confirm the saved recipient and model before activation. Serialize connection changes and credential cleanup.
- [x] `87bfc88f` — Separate discovery from model selection. Use one credential per attempt and retire temporary discovery access. Keep setup from displacing an active draft.
- [x] `fca102e5` — Share a continuous 15-second network budget within each setup operation. Check cancellation before dispatch and reject late responses.
- [x] `a0e5d243` — Ignore cancelled or superseded document checks when reopening a paused draft, including failures after the same screen reappears.
- [ ] With authorization, inspect redacted request destinations and phases for discovery, connection and cancellation. Confirm no silent selection or fallback. Measure network time separately from local persistence and cleanup.
- [ ] Exercise replacement, removal and activation during startup cleanup. Include denied Keychain access, an unreadable library, a failed save and a committed save followed by cancellation. Confirm the working key survives and unused staged keys are reconciled.
- [ ] Check keyboard and VoiceOver access to saved providers. Cancel a paused review during target preparation, reopen the same screen, revoke memory access and deliver a late success or error. Confirm no obsolete alert, insertion or lost draft.

These four implementation commits follow the published six. All integrated checks remain open.

### Speech model setup, preference migration and packaging

- [x] Publish the five requested commits through [36bd9489](https://github.com/darshshah981/Cadence/commit/36bd94899a35a1114c47e6e9fe02aca7d501de84) with the updated checklist on GitHub main.
- [x] `804bb73a` and `f6ac9a5a` — Add explicit speech model downloads to onboarding and Settings → Dictation → Writing Style. Expose the Base English requirement for Meetings. Show recovery instructions when speech files are missing.
- [x] `0fa17b1c` and `a3a65e70` — Check the local tokenizer before handing it to WhisperKit. Regenerate project metadata with XcodeGen. The project diff adds Tokenizers at the already resolved version and reassigns a PermissionFlow build reference. No package resolution, compilation or target execution was performed.
- [x] `600a2dfd` — Preserve restored preferences during startup, limit quality reset to model and decoding choices, and write only changed fields. Ignore stale settings callbacks.
- [x] `90ce2325` — Keep inspection images outside the release path until notarization, ticket validation, Gatekeeper and the final source check succeed.
- [ ] After authorization, capture network destinations during fresh startup, offline use, quality switching, explicit download and cancellation. Include missing or corrupt tokenizer files and a file replaced between preflight and library load. Confirm no automatic Hub retry. Measure the extra tokenizer parse and cold start. Keep this open until observed.
- [ ] Exercise restored settings with missing migration flags, an unknown model, the legacy Medium choice and a customized dictionary. Check onboarding, Compose refinement and a separate Base English meeting download with keyboard and VoiceOver.
- [ ] Rehearse failed submission, invalid ticket, skipped notarization, concurrent output creation and source drift in isolated packaging directories. Check that only the accepted image receives the release name and earlier artifacts remain recoverable.

The six source and project commits above follow the published five. Full feature review, editor reliability, performance, model quality and release approval remain open.

### Return, editor delivery and local recovery

- [x] Publish all seven requested follow-ups and the revised checklist through [312a1e9f](https://github.com/darshshah981/Cadence/commit/312a1e9f4f22a6e0664d1d4254ec3cd4f3ec5e78) on GitHub main.
- [x] `ab3f9bc2` — Reject a command-only Return without a pinned, empty selection in an eligible field. Refuse empty clipboard replacements. Revoke command authority immediately when settings change.
- [x] `f60ae480` and `58581440` — Preserve incompatible archives, check the previous History bytes before writing and expose unsaved and search-result exports without separate Compose originals.
- [x] `fb5e2b40` — Recheck editor capability after caret waits, clear keyboard modifiers on Unicode events and retain only a flag for the last insertion.
- [x] `54474210` and `5ce3d639` — Retire paused drafts on confirmed Forget all, distinguish deletion from reopening, and keep removal available in Privacy when Compose is disabled.
- [x] Reconcile the historical U1–U18 roadmap with [current entry points and gaps](../../compose-current-status.md#current-source-and-remaining-roadmap-gaps). Installed behavior remains unverified.
- [ ] Once authorized, exercise a standalone command with a populated clipboard, a nonempty selection, an unavailable field and a changed shortcut. Revoke Return and re-enable it during recording. Change field security while cursor progress is pending. Compare exact Unicode bytes and real modifier behavior in the original editor.
- [ ] With disposable archives, cover unknown fields, duplicate IDs, external edits, failed writes, interrupted deletion and concurrent writers. Compare unsaved and filtered exports to the selected IDs, including original-only matches. Confirm stale save panels refuse to export.
- [ ] On a disposable store, deny key access, interrupt maintenance and fail reopening after a committed deletion. Check the paused draft disappears, retry provisions nothing and Privacy removal works with Compose off.

These six source commits follow the published seven. The 13-of-18 desktop result and separate partial TextEdit delivery are still unresolved. No new runtime evidence accompanies these changes.

### Meeting playback, transcript review and recovery

- [x] Publish all seven preceding commits and the checklist through [c7aedc4d](https://github.com/darshshah981/Cadence/commit/c7aedc4d8e41b06be2e4b971adaa6555a95bf90a) to GitHub main.
- [x] `096a6789` — Add elapsed time, five-second jumps and seeking within a cited audio window. Retire the active player on engine configuration changes.
- [x] `1247b08a` — Preserve attributed turns and explicit draft choices across final transcription, speaker merges and restart. Reject mismatched recording results.
- [x] `487ca77d` — Show both transcripts with speaker labels and confirm the chosen version against the reviewed note.
- [x] `8175e56d` — Show recovered file details, recheck file identity and note ownership, then move confirmed unattached recordings to Trash.
- [x] `8a451100` — Skip decoding completed audio during recovery, retain links to unreadable files, avoid inferring speakers from filenames and decline playback for known gaps or truncated recordings.
- [ ] After authorization, seek across both ends of a citation, replace the playing clip, switch outputs and sleep or wake during playback. Check audible boundaries, stale callbacks, keyboard navigation, VoiceOver and narrow views.
- [ ] Interrupt capture and finalization, merge speakers, change the reviewed note before confirming, retry with shifted timestamps and reopen each saved choice. Compare text, labels and summaries against the original records.
- [ ] Use disposable files to distinguish a missing directory, denied access, truncated audio and a newly relinked file. Replace the file during confirmation, fail the Trash operation and restore a trashed copy. Check that every still-owned recording survives.

All checkmarks above describe publication or source changes. The 13-of-18 desktop result and partial TextEdit write remain unresolved.

### Compose retry and draft preservation

- [x] Publish the six meeting follow-ups and checklist through [bde9eda0](https://github.com/darshshah981/Cadence/commit/bde9eda0ae8f87e4c0c28692b5124f7dad15e84d) to GitHub main.
- [x] `93c60d3d` and `45242b92` — Preserve bounded provider delays across HTTP and structured error responses. Separate retrying generation from starting another recording. Offer account review when payment or credentials block a request.
- [x] `1988fdba` — Retain the correction instruction after a failed repair attempt. Recheck the presented revision after waiting for authorization and prevent duplicate preparation.
- [x] `f00af445` — Check the full coding draft for repeated or newly introduced first-person completion verbs. This limited check cannot establish whether an action actually happened.
- [x] `37e4af29` — Offer an eligible retry on a retained draft. Preserve revision history after manual editing, voice changes and Undo.
- [x] Trace the [prior refusal](../../../tools/ComposeDocumentMemoryProbe/README.md#development-observation-on-macos-2662-build-25g83) to the second arm of a paired comparison. The tentative pilot’s first response was accepted. The probe explicitly requested the second arm regardless of the first result.
- [ ] Once authorized, inspect the two compiled messages, route and outcome for the pilot with its saved fact. Compare first attempt, forced second arm and user-requested repair separately. Check for a tentative Friday pilot without a launch promise. Keep these exposed examples separate from blind material.
- [ ] Check seconds, HTTP dates, invalid headers, quota failures and provider refusal. During a delay, dismiss, change accounts, revoke access, use the original words, sleep and wake. Observe zero automatic sends, window reopenings or microphone starts on expiry.
- [ ] Reject a correction, interrupt its repair, then retry twice quickly. Compare outgoing bytes, subject, amounts and qualifiers. Confirm the rejected draft stays out of the next request. Check stale review controls after editing, Undo and source exclusion.
- [ ] Review coding drafts containing quoted status reports, conditions, new actions after a valid first sentence and repeated verbs with changed objects. Record false positives and missed claims.

The last desktop result remains 13 of 18 with a separate partial TextEdit write. No new runtime evidence accompanies this batch.

### Document memory and confirmation review

- [x] Publish the six Compose follow-ups and checklist through [5d6791d9](https://github.com/darshshah981/Cadence/commit/5d6791d9e501cd2960fa39ea505807dbc6f485c4) on GitHub main.
- [x] `1a1f917b` and `6a27c980` — Keep the replacement-file block on live TextEdit windows, give a replaced editor a fresh identity and limit how long Cadence probes for stale windows.
- [x] `b7f0766a` and `525ed079` — Require the bound editor to be selected inside TextEdit for memory access. Separate unsupported document attributes from timeouts or invalid responses. Decline ambiguous file URLs.
- [x] `6b3e3827` — Limit fact notices to two minutes or the first displayed expiry. Retire notices on sleep or user switching and invalidate document context when the app observes Accessibility withdrawal.
- [x] `c828ad2f` and `9bebdee4` — Tie confirmations to the store deadline. Show the deadline in both reviews. Recheck document access after loading the store and match the active record IDs before document-wide removal.
- [ ] On an authorized Mac, use two saved files with the same name. Switch the selected window while a Cadence control has focus. Switch to a search field, replace the editor, then return to the original file. Verify the other document cannot reveal, correct, forget or insert the first document’s facts.
- [ ] Replace a file under its original window, fill the 16-window cache and try a seventeenth document. Include minimized windows, tabs, unresponsive Accessibility calls and a TextEdit relaunch. Record lost availability and latency separately from any cross-document access.
- [ ] Check a fact expiring before confirmation, clock changes, sleep, user switching, permission withdrawal, competing writers and changed facts with an equal count. Inspect the actual store after cancellation and timeouts. Confirm the original draft remains recoverable only within its own lifetime.
- [ ] Check deadline legibility, VoiceOver order and Escape in both review surfaces. Dismiss an old notice during a new request and confirm the newer recording continues.

These are source changes. The two-document demonstration, desktop delivery failures and release checks remain open.

### Editor recovery and recording ownership

- [x] Publish the previous eight commits and checklist through [37db6dbb](https://github.com/darshshah981/Cadence/commit/37db6dbb7e49ec3b8e3bf093c02569d4272046c2) to GitHub main.
- [x] Let people compare two to eight exact, possibly overlapping endings in saved or temporary transcript recovery. Require an explicit choice and resolve the cut again before copying (`af9a212f`).
- [x] Stage clipboard items before clearing and check the change counter at handoff. Never retry over a newer owner (`472afc9f`).
- [x] Recheck the live app and pinned field after speech startup. Limit explicit return to the original app instance. Remove forced window and field changes and unused global Undo and demo typing paths (`252ae51e`, `ca383d74`).
- [x] Separate failed field checks from unsupported attributes. Recheck Compose and refinement destinations before microphone start and resample available cursor evidence before further typing and final acknowledgement (`bd66b973`, `ad47867e`).
- [ ] After authorization, interrupt model loading with cancellation, permission loss, a secure field, another window, a relaunched host and a timed-out Accessibility reply. Include app-only captures, Cadence review focus and editors with missing ranges. Check microphone and lease cleanup.
- [ ] Compare exact recovered text for overlapping words, combining marks, emoji, more than eight matches, expired records and history off. Check keyboard and VoiceOver selection. Change the clipboard during staging and after clearing, including a failed write.
- [ ] Repeat the five unresolved desktop cases and partial TextEdit write on a signed Mac. Compare actual text and measure the extra field reads. Keep section 3 open until independent evidence is available.

### Writing accuracy and draft ownership

- [x] Push the seven editor and recovery commits, including the checklist, through [6da93474](https://github.com/darshshah981/Cadence/commit/6da934747842cf08ae6fe419c77e1e35a96f04e4) to GitHub main.
- [x] Compare tentative facts with individual draft clauses. Distinguish possible overstatement from a missing or rephrased detail in both review surfaces (`63011af4`).
- [x] Require direct rename or removal wording with an exact operand. Check whole identifiers and reject additional internal prompt labels absent from the source (`aebc5e1a`, `47e09f95`).
- [x] Update the shared writing principles and remove the duplicate local corrected-day instruction. Keep the saved-fact system prompt separate. No provider or default changed (`47e09f95`).
- [x] Release the coordinator’s baseline for a fully excluded store and clean up failed transfers. Ask before discarding multiple versions and check the full version list at regeneration (`5e69803c`, `1f55d1eb`).
- [ ] After authorization, compare the same tentative pilot with the first request, forced retry and actual user repair. Check prompt labels, recipient questions, quoted and negated directions, prefix collisions, case, Unicode and compound edits. Keep the historical refusal open.
- [ ] Compare facts about two different events, repeated dates, changed limits, paraphrases and omitted claims. Record misleading or missing warnings as well as review time. Check both review surfaces with keyboard and VoiceOver.
- [ ] Exercise mixed-store exclusions through repeated regeneration, retry, failed transfer, Undo, Redo and a changed revision branch. Check payloads, retained versions, expiry and unchanged stored records. Confirm cancelling the inline choice causes no request.

### History recovery, exports and recording controls

- [x] Publish all six writing and draft ownership commits, including the checklist, through [eace5ccb](https://github.com/darshshah981/Cadence/commit/eace5ccb8a7d8f396a83e63483d8e4086dd3a320) on GitHub main.
- [x] Add a results-only History view. Apply it to search, excerpts, detail and export choices. Bind whole-archive exports to the displayed revision (`a9e9f987`).
- [x] Keep transcript and meeting content inside literal Markdown blocks. Select delimiters from the actual text, including embedded code fences (`63cb9a74`).
- [x] Add an Unsaved filter and explicit retry of the current eligible archive. Preserve outside edits and offer export when saving is unavailable (`dc8f035e`).
- [x] Recheck microphone permission after startup. Cancel ending capture on source loss, leaving the review, sleep and user switching. Keep take-specific controls outside scrolling content and expose recording activity in the native menu (`7abadafc`, `a27d010d`, `fa2b7724`).
- [ ] After authorization, inspect original-only matches, stale searches, unsaved filters, partial archives, competing writes and delayed readback. Reopen after retry and compare stored entries. Confirm no temporary result reaches search or export.
- [ ] Inspect exported Markdown in approved readers with synthetic links, image markup, HTML, multiline titles, nested fences, Unicode and mixed line endings. Check copy, plain-text readability and export latency on long notes.
- [ ] Exercise ending startup, permission loss, source expiry, sleep, window changes, scrolling and cancellation from the native menu. Try stale controls after a second take. Compare real audio with the bar, menu, notch and VoiceOver announcements. Keep the existing delivery and release gates open.

### Copy, session retention and screen preview

The [roadmap review](../../compose-current-status.md) covers all 18 original Compose goals. The [evidence log](../../cadence-development-evidence.md) records source work through `bdf1f2fe`. No runtime gate changed.

- Sections 2 and 6 — Compare Copy and Insert with cursor protection off, on, revoked and missing. Check stored choices after a failed clipboard write, a late fact expiry and an intervening revision. Ordinary insertion must remain available under existing settings.
- Sections 6 and 9 — Cancel an approval, delay picker callbacks and provider responses, then begin a second review of the same request. Check that only the visible review can authorize reading, drafting or copying. Include clock rollback, sleep and user switching.
- Section 8 — Inspect the visible source and draft at the two-minute source limit and three-minute consent limit. Include VoiceOver, Back and a changed draft during the permission prompt. These checks await authorization.

### Meeting recovery and deletion

GitHub `main` reached [283f5a63](https://github.com/darshshah981/Cadence/commit/283f5a63872643772d6aeefe5155839f45d40508) with all eight follow-up commits and the roadmap count above. The next source changes leave the open count unchanged.

- Section 7 — `471fe9a8` and `ea3d6c55` distinguish a failed scan from an empty folder, isolate duplicate IDs and let people restore file-specific Keep reminders. With authorization, check inaccessible folders, old dismissals, file replacement, conflicting IDs across launches and recovery after access returns.
- Sections 1 and 9 — `f35b368e` and `914e501b` bind deletion to the reviewed note and recordings and protect previously unseen note files. Check interrupted first saves, competing changes, shared recordings and backup restoration. A leftover hidden `.pending` note pauses recovery. Filesystem checks cannot exclude every concurrent change.
- Section 8 — Check keyboard and VoiceOver use of Review kept recordings, session-only dismissal and permanent deletion. Confirm the difference between Trash and permanent removal is clear. All runtime and release checks remain open.

### Corrected updates and fact review

GitHub `main` reached [48d00e2b](https://github.com/darshshah981/Cadence/commit/48d00e2b94e995a9ef6cbb9a1031e5c23a2f9250) with the five meeting follow-ups and checklist. Source work through `991aa71f` leaves 169 of 254 boxes open. No live result changed.

- Sections 2 and 5 — `9f584000` and `6973733a` cover excluded events, explicit local retries and qualifier placement in style edits. The [prior refusal](../../../tools/ComposeDocumentMemoryProbe/README.md) remains unresolved. When authorized, compare the original and retry separately. Check for a useful tentative update without an invented event, and inspect both false rejections and missed changes after “Shorter.”
- Sections 6 and 8 — `8449fd23`, `a9544ec9` and `5802fdd4` add subject warnings and navigation in both review surfaces. Check shared dates, long facts, keyboard and VoiceOver focus, Undo and late callbacks after a version change. A warning is advisory.
- Sections 9 and 10 — `991aa71f` reuses warning categories and indices. Check invalidation on edits, fact changes, revocation and expiry. Measure refresh cost before claiming improvement.

## 0 · Historical checkpoints

- [x] Publish the development prompt and three research reports on [GitHub](https://github.com/darshshah981/Cadence/tree/main/docs/research/wispr-flow).
- [x] Review the four documents, prior Codex work, existing architecture and recorded failures.
- [x] Keep development on a dedicated branch, separate from the daily-use app and calendar work.
- [x] Build Debug at the pre-handoff checkpoint. Four focused startup and menu checks passed. This was a limited run.
- [x] Build an unsigned optimized app at the earlier revision `ad4c208d` for Apple silicon and Intel. Verify that its embedded commit matches and a stale commit is rejected.
- [x] Implement shared writing instructions across supported writing paths. Keep separate document-fact instructions after observed meaning errors.
- [x] Compare local Apple and MLX Llama 3.2 3B Instruct on two synthetic messages. Apple preserved both meanings. Llama was faster and changed both. A shorter prompt still missed one.
- [x] Exercise two same-named saved documents with simulated focus, real file identity, encrypted storage, request compilation, correction, reopening and forgetting.
- [x] Implement local words-only review, separate saved-memory commands, cancellation during startup, and recovery when a provider fails.
- [x] Implement draft comparison, selective restoration, manual edits, undo, voice refinement and local recovery of interrupted drafts.
- [x] Implement scoped spellings, reversible corrections, live caption work, interrupted recording repair and recovery of missing text.
- [x] Implement focus and cursor checks during insertion, guarded Return, uncertain-delivery warnings and suppression of automatic duplicate writes.
- [x] Implement meeting follow-ups with selectable passages, speaker corrections, timestamps and local audio references.
- [x] Measure isolated shortcut preparation and audio queue changes. In 100 warm pairs, median expansion for 50 shortcuts went from 24.440 to 0.115 ms. A 192-buffer burst went from 3.567 to 0.595 ms. Single-buffer overhead rose by 6.9 microseconds.
- [x] Check eight synthetic meeting anchors against source audio. All were covered, with a 25-second median citation window on one 71-second recording.

## 1 · Preserve and integrate the candidate — background first

- [x] Recheck GitHub main, branch divergence, local changes, other worktrees and the exact commit before resuming. Preserve unrelated work.
- [ ] Verify that a fresh checkout of `main` can recover the work before cleaning up any local worktree.
- [ ] Review the full change set by feature, especially storage migrations, new defaults, permission boundaries, cancellation, app startup and package scripts.
- [ ] Map every user-facing capability to its actual status in the app, including default-on, opt-in, experimental, fixture-only and unavailable.
- [x] Reconcile older roadmap claims with current source and observed behavior. The [U1–U18 review](../../compose-current-status.md) identifies missing entry points, superseded observations and unverified claims. Live certification remains open.
- [ ] Compare an incremental coordinator design with a cancellable session design that assigns one owner to each write. Record the benchmark, decision, migration, failure behavior and rollback.
- [ ] Confirm every audio lease, provider request, editor write, clipboard write and history save has a single owner. Reject late completions after cancellation or a new session.
- [ ] Verify XcodeGen regeneration from `project.yml` leaves no unexpected changes. Confirm new source and tests belong to the right targets.
- [ ] Build both Debug and optimized Release from the same clean candidate. Check both architectures, investigate warnings, and record toolchain and build settings.
- [ ] Run the appropriate regression suites once on the integrated candidate. Confirm the expected cases actually ran. Reserve hosted and UI suites for an isolated session.
- [ ] Review the integrated changes on `main`, disclose failures and exclusions, and attach sanitized evidence.
- [ ] Resolve review findings and record the candidate commit. Repeat affected checks once testing is authorized.

## 2 · Prove the two-document workflow — highest product priority

Use a disposable Mac account, a signed build, two folders containing different saved files named Update.txt and synthetic data. Record the running binary, actual permissions, document identities and initial file contents.

- [ ] Demonstrate default-off memory, separate consent to retain facts and separate permission to use them in local writing. Confirm declining either works.
- [ ] In A, explicitly save “The client is Nila and the pilot is tentative.” Inspect the proposal and confirm it. Verify no write occurs before confirmation.
- [ ] Speak “Draft a short update for the client. Thursday, actually Friday. Don’t promise a launch.”
- [ ] Compare the real compiled request with memory off and on. Verify only the approved fact was added, with no unrelated material.
- [ ] Verify the generated update addresses Nila, ties Friday to the tentative pilot, removes Thursday and makes no launch commitment.
- [ ] Show the source fact, document scope, expiry and correction status. Exclude it and verify the next request omits it without deleting it.
- [ ] Say “Shorter.” Check meaning, compare versions, undo and confirm the original draft is restored exactly.
- [ ] Insert once into A. Independently inspect the full text, location, focus, B’s unchanged contents and absence of a send action.
- [ ] Switch to B while A is generating. Confirm neither editor receives an automatic write and B cannot inspect or recover A’s draft.
- [ ] Start a fresh request in B. Inspect retrieval and both prompt messages for leaked names, facts, instructions or draft text.
- [ ] Return to A before expiry. Recover through the menu and, in a separate run, by voice. Confirm provenance, editability, one successful insertion and no repeated recovery.
- [ ] Correct Nila to Neela. Confirm the exact change, quit, relaunch the signed app and show the corrected fact in retrieval and the next real request.
- [ ] Forget the fact and its correction history. Reopen and verify both old and new names are absent from retrieval and the next compiled request. Preserve unrelated facts.
- [ ] Verify document-wide forgetting separately. Ensure B’s facts survive.
- [ ] Check rename, move, Save As, duplicate, replaced file, unsaved file, same title and revoked access. Refuse automatic reuse whenever identity is uncertain.
- [ ] Verify expiry and revocation during generation, review, voice refinement, copy and insertion, including sleep, wake and clock changes. Stale answers must stay inaccessible.
- [ ] Confirm a paused draft expires at the earlier of two minutes or its first supporting fact’s deadline. Test immediate discard and consent withdrawal.
- [ ] Disable memory and disconnect the network. Demonstrate ordinary dictation, local review and an honest fallback when speech weights or a writing model are missing.
- [ ] Repeat with a timeout, late response, moved selection and another app changing the clipboard. Keep original words available wherever permitted.

## 3 · Fix real editor delivery — known failures

The last recorded desktop run passed **13 of 18** cases. Later simulated successes have not closed those failures. A separate TextEdit attempt inserted only a prefix. Do not infer correct delivery from the caret alone.

- [ ] Reconstruct both cases that needed operator intervention. Separate test setup problems from product failures and demonstrate unattended completion.
- [ ] Reproduce the wrong-value case and compare intended text with actual editor contents, including whitespace, punctuation and Unicode.
- [ ] Reproduce the unexpected foreground-app change. Identify which action took focus and prevent unintended activation.
- [ ] Reproduce the changed host identity. Invalidate the old target and prove no speech reaches the replacement.
- [ ] Reproduce the separate partial TextEdit write. Establish the first missing character and prove an uncertain write never triggers a blind second paste.
- [ ] Run the previously failing keyboard-focus suite explicitly. Record activation failures, exclusions and affected app versions.
- [x] For each supported editor document the available insertion methods, field and range evidence, verification method, fallback and unsupported cases.
- [ ] Verify same-app field changes, switches between apps, moved caret, replacement selection, lost range and secure fields before and during long writes.
- [ ] Verify emoji sequences, combining marks, multiline text, code, non-Latin scripts and editor transformations. Preserve the original transcript on uncertainty.
- [ ] Verify clipboard ownership with a sentinel. With no selection, selection-only commands must ignore it. An intervening copy must survive.
- [ ] Demonstrate the difference between confirmed, attempted, uncertain and failed delivery. Ensure failure messages give a safe next action.
- [ ] Check Copy Last, Copy unsent, manual remainder search and full-copy recovery. Confirm repeated phrases require disambiguation and stale actions cannot affect newer text.
- [ ] Verify explicit Return requires the configured phrase, eligible field and confirmed cursor. Quoted text, shortcut expansions, uncertain insertion and stale focus must never send.
- [ ] Complete the original 18-case matrix with exact readback and independent target checks. Preserve the original failures for comparison.
- [ ] Run the larger reliability study in section 10 only after these defects are resolved.

## 4 · Capture, responsiveness and offline operation

- [ ] Trace physical key-down, shortcut recognition, acknowledgement, microphone readiness, first audio, visible waveform, release, recognition, formatting and verified insertion separately.
- [ ] Verify hold, tap, double-press, hands-free, cancel, immediate release and rapid restart. No stuck microphone, lost first word or duplicate finish.
- [ ] Confirm the menu bar, floating bar and notch agree on recording state for dictation, Compose, refinement, meetings and recording a missing ending.
- [ ] Verify Cancel recording startup during permission checks, target lookup, provider readiness and speech loading on the real app. A stale action must not stop a newer recording.
- [ ] Confirm no audio before activation. Keep disk work and UI work off the audio callback. Show real levels promptly, including after an idle-to-recording transition.
- [ ] Measure cold model loading, cached startup and missing models, including offline use. Do not silently download or switch to a network provider.
- [ ] Compare live prefix stabilization and final-tail recognition with a full final pass. Check first and last words, repeated phrases and late corrections.
- [ ] Measure pause reuse in quiet speech, background noise, long pauses and mid-sentence corrections. Keep it opt-in until accuracy and speed both hold.
- [ ] Stress bounded queues, slow recognition and audio overflow. Preserve only the continuous portion and clearly label incomplete speech.
- [ ] Verify recording a missing ending, reviewing it and appending it once preserves the original and cannot trigger commands.
- [ ] Check built-in, headset and noisy Bluetooth input, route changes, unplugging, sleep, wake, silence and permission withdrawal.
- [ ] Measure CPU, memory, energy, storage and microphone contention during meetings, model warm-up and idle periods. Confirm recovery after sustained use.

## 5 · Writing intelligence and choice of model

- [ ] Keep one concise set of general writing principles. Restrict path-specific instructions to task, permitted sources, format and safety. Remove redundant rules only with evidence.
- [ ] Inspect the actual provider, model, prompt, fallback and retry path for each scored request. Distinguish local templates, generated drafts, editing and literal fallback.
- [ ] Preserve names, amounts, units, time zones, dates, uncertainty, negation, recipient, approvals and commitments. Keep each qualifier attached to the right event.
- [ ] Revisit the unresolved counterfactual refusal and changed retry prompt. Check that an answer can be useful without inventing events or confirmation.
- [ ] Recheck counted bullets with and without enough source material, quoted directions, literal code, self-corrections and adversarial instructions inside visible content.
- [ ] Confirm “Write the words delete this paragraph” produces literal words. Selected text, meeting content, dictionary changes and shortcuts must not authorize actions.
- [ ] Validate the saved-fact prompt separately. Require evidence before folding it into the shared prompt or promoting a new default model.
- [ ] Compare available Apple, Muse and approved API routes on matched tasks. Keep Llama experimental unless fresh evidence supports adoption. No additional model download is required for completion.
- [ ] Verify local-only choices survive offline use, provider failure, retry, replacement, app restart and configuration changes.
- [ ] Freeze an unseen evaluation set before tuning. Include names, code, long pauses, accents, multilingual switches, noisy speech, revisions, structured email and meeting follow-ups.
- [ ] Replay known failures using `scripts/replay_scribe_evaluation.sh`. Verify nonzero suite and case counts, hosted `TEST_RUNNER_` variables where applicable, and actual `requests.json` IDs and exact bytes.
- [ ] Keep original outputs and grades. Have independent reviewers score blind usefulness, meaning, editing burden, refusals, retries and fallbacks. Report exposed regressions separately.

## 6 · Personalization, context and control

- [ ] Compare no hints, dictionary alone and permitted field-specific hints. Measure exact spellings, unrelated suggestions, bytes captured and latency.
- [ ] Validate global and app-specific vocabulary, corrections from History, explicit selection capture and undo. No unwanted learning across apps.
- [ ] Verify turning off spoken shortcuts affects both Dictation and Compose. Keep shortcut templates out of previews until intentionally expanded.
- [ ] Check permissions independently for app metadata, selection, neighboring text, document identity, filenames, code identifiers, screenshots and text extracted from images. Collect only what the user enabled.
- [ ] Verify capture, extraction, storage and network transfer independently. An empty screenshot field is not evidence of transmission.
- [x] Provide explicit project choice where automatic scope cannot be proved. Do not use window titles, app names or URL fragments as proof of conversation identity. The choice is style-only. Project-wide fact sharing remains unavailable.
- [ ] Verify inspection, scope change, selective exclusion, correction, expiry, deletion and withdrawal across session and durable facts. Recheck before dispatch and commit.
- [ ] Confirm profile, application and global style precedence in the running app. Check spoken overrides, source notices, removal and Undo.
- [ ] Verify raw, formatted, edited and restored versions. Retry only the failed stage. Reject stale version references, partial writes and ambiguous spoken edits.
- [ ] Demonstrate an original multi-version workflow such as keeping prior figures while shortening the opening. Show the exact changes and handle ambiguous references without guessing.
- [ ] Compare the multi-version workflow with manual editing on time, corrections and user trust. Retain it only if it improves the task.
- [ ] Check history disabled, temporary expiry, search, copy, export, deletion and restart. Verify that sensitive source text and hidden versions stay out of disallowed storage.

## 7 · Meetings and platform behavior

- [ ] Verify separate microphone and system-audio permissions and clear recording indicators. Check meeting detection, calendar entry, manual start, pause, stop and recovery.
- [ ] Preserve durable raw audio through interruption, crash, restart, disk exhaustion and device changes. Exercise orphan recovery, keep and discard.
- [ ] Confirm empty or invalid final transcription preserves live drafts. Replace only the matching recording and preserve simultaneous notes from other meetings.
- [ ] Verify timestamps against real multi-speaker audio, overlap, noise and silence. Measure how long it takes a person to locate the cited words.
- [ ] Check playback, stop, seeking, output-device change, unavailable audio and permission loss in an approved session.
- [ ] Verify speaker correction, unresolved decisions, summaries, multi-passage selection, custom introduction, reorder and copy. Every attributed claim must trace to the right meeting and time.
- [ ] Confirm ordinary dictation works with meeting storage unavailable. Verify meeting, dictation, microphone check and Compose cannot take each other’s audio sessions.
- [ ] Check calendar sign-in, reconnect, disconnection, updates and deep links where supported. Avoid external sends or real meeting joins during testing.
- [x] Publish a platform capability matrix covering local and cloud behavior, app integrations, settings, permissions, offline support and unsupported platforms. Treat competitor-only features as research leads, not automatic shipping obligations.

## 8 · User experience and accessibility

- [ ] Walk from first launch and permission onboarding through the hundredth dictation. Include skipped setup, denial, recovery and returning users.
- [ ] Audit menu bar, movable floating bar, notch, review, history, settings, provider setup, dictionary, shortcuts, onboarding, meetings and calendar views.
- [ ] Inspect repeated controls, long content, narrow windows, scroll bottoms, empty states, errors, loading, offline, disabled features and recovery.
- [ ] Verify every primary action using only the keyboard. Confirm sensible focus order, Escape, safe defaults, reversible edits and no destructive default.
- [ ] Check VoiceOver labels, state changes, disclosures, source descriptions, literal summaries, errors and recording status.
- [ ] Check 520- and 720-point layouts, larger text, light and dark appearance, contrast, reduced transparency, reduced motion and multiple displays.
- [ ] Confirm optional sound cues and visible alternatives. No stealing focus, false listening state, animation delay or obstructive pop-up during ordinary work.
- [ ] Capture privacy-safe before-and-after examples and a short demonstration of the core workflow, recovery and measurable improvements.

## 9 · Privacy, durability and recovery

- [ ] Verify fresh setup makes no provider network requests before affirmative connection. Validate with only the two synthetic messages.
- [ ] Confirm failed or cancelled setup leaves no credential or provider configuration. Successful setup creates one app-scoped, non-synchronizing credential.
- [ ] Verify credential replacement validates and stages the new value before switching. A failed replacement preserves the working credential.
- [ ] Check disable, removal and re-enable. Preserve unrelated providers and user data. Verify redirect refusal and that Authorization is never forwarded.
- [ ] Inspect actual outbound payloads for each permitted route. Compare with its allowlist and the setup, settings and privacy disclosures. Verify no hidden cloud fallback.
- [ ] Review local encryption, key access, retention, deletion, backup and migration. Test corruption, low disk, interrupted writes and downgrade safety with disposable data.
- [ ] Check that transcripts, selections, prompts, responses and identifiers stay out of analytics, logs, caches, crash reports, meeting stores and support exports unless explicitly allowed.
- [ ] Run `scripts/verify_scribe_privacy_canaries.sh` across test results, logs, settings snapshots, application data snapshots, diagnostics and the evidence bundle. Investigate every match.
- [ ] Verify permissions after reboot, denial, revocation and OS changes. Reject secure fields and unsupported targets without exposing speech.
- [ ] Rehearse feature rollback, restoring the prior build and preserving user data. Document any incompatible storage version before enabling it.

## 10 · Quantitative acceptance

These are the mandate’s stretch targets. Record actual measurements and explain misses. The 95th percentile, or p95, is the time within which 95% of trials finish.

- [ ] Freeze baseline and candidate on the same reference Mac, OS, language, model, build configuration and audio route. Record versions and model sizes.
- [ ] Use at least 100 paired warm trials per primary timing path. Report cold starts separately, median, p95, sample count, failures, abstentions and confidence limits.
- [ ] Demonstrate accepted trigger to visible acknowledgement at or below 50 ms p95. Report physical key-down delay separately.
- [ ] Demonstrate available audio level to displayed response within two frames.
- [ ] Demonstrate warm release to independently verified insertion at or below 300 ms p95 for 3–10 seconds of speech. Report longer speech separately.
- [ ] Halve median time to usable text against current Cadence, including review, correction and recovery.
- [ ] Reduce manual corrections per 1,000 words by at least 80% on matched tasks. Include failed and abandoned tasks.
- [ ] Obtain at least 999 verified first-attempt successes in 1,000 supported stable-target trials. Report per-app totals and every abstention.
- [ ] Observe zero wrong-target writes, duplicates, unauthorized disclosures or lost recordings under adversarial conditions. Report the limits of the sample.
- [ ] Obtain zero critical meaning errors on fresh blind material. Report usefulness and fallback rates independently.
- [ ] Report peak memory, CPU, energy, storage, network bytes and cost per successful task. Investigate unexplained idle activity.
- [ ] Compare accessible alternatives only on equivalent permitted tasks. Keep simulations separate from live results. Publish only named, reproducible speed or quality ratios.

### Next experiments after authorization

These are plans for the open targets above. No current measurements are available. Pair against `1a60cbe4` and identify the exact candidate and environment in each result.

| Target | First experiment and decision if it misses |
| --- | --- |
| Acknowledgement and waveform | Align physical key-down and screen frames with internal event, first sample and UI publication times. Separate shortcut dispatch delay from rendering delay before changing either. |
| Release to insertion | Compare full recognition with pause reuse on identical audio, using independent editor readback. Reject faster runs that lose an ending or repeat a phrase. |
| Time to usable text and corrections | Randomize matched tasks across both versions. Track acceptance, edits, recovery time and abandonment. Split errors by speech recognition, drafting and delivery before optimizing the largest cost. |
| First-attempt delivery and safety | First resolve the 18 recorded cases and partial TextEdit write. Then stratify the stable-target study by app and role. Run focus, selection, cancellation and permission changes separately. Disable a failing automatic path pending diagnosis. |
| Critical meaning and usefulness | Have independent reviewers score blinded pairs including refusals, original requests and retries. Isolate retrieval, prepared templates, generated text and final edits. Preserve every failed arm. |
| Resource cost and lost audio | Compare idle, cold, warm and sustained capture on the same route. Stall recognition and disk separately. Inspect the saved prefix, queue depth, peak memory, energy, bytes and billable attempts per accepted task before adjusting limits. |
| Comparison claims | Match permissions, source material and completion criteria. Exclude unavailable tasks explicitly and report sample uncertainty. Leave the 1,000× ambition unscored without a reproducible ratio. |

## 11 · Release-only gates — separate from implementation

The repository requires these before declaring the corresponding public release ready. They involve a dedicated test environment, live providers or explicit distribution authority. They are not instructions to run those actions now.

- [ ] Freeze one clean candidate and record the source commit, version, build, architectures, OS versions and disk-image SHA-256. Bind all evidence to that candidate.
- [ ] Pass `scripts/test_adaptive_scribe_contracts.sh`, full unsigned `xcodebuild test`, signed fixture UI checks, Debug launch verification and meeting system-audio smoke checks in the appropriate environment.
- [ ] Complete signed app checks on minimum macOS 14 and current stable macOS for every packaged architecture. Verify the actual running binary and permissions.
- [ ] Validate approved live OpenAI Direct and OpenRouter routes using synthetic material. Record recipient/model policy dates and verify the selected data-retention route.
- [ ] If DeepSeek remains packaged, run 24 prompts three times. Across all 72 drafts require critical facts and boundaries preserved, zero unsafe or unusable drafts, at least 80% ready unchanged and at least 95% ready with at most a light edit, overall and per environment.
- [ ] For DeepSeek, obtain at least 99 valid completions in 100 sequential production-shaped requests, median at most 4 seconds and p95 at most 10 seconds. Reject late results after 30 seconds. Verify the 8-second wait indication and ten setup checks finishing or failing safely within 15 seconds.
- [ ] Verify TextEdit, browser editor, chat composer, code editor, Cursor, Slack and Codex/OpenAI Desktop. Record versions, supported roles and fallback behavior.
- [ ] Verify Slack Compose, Respond and Edit in Formal, Neutral and Casual styles, including formatting, fresh focus, copy, retry and discard.
- [ ] Certify the signed Claude Desktop Code prompt using a stable non-content accessibility signature. Check the Precise profile only there. Without a reliable signature, default to Other apps and record the gate as failed.
- [ ] Verify Claude Chat, Cowork, terminal, editor, diff, search, Settings and generic fields stay neutral. Check Terminal, iTerm, Warp, VS Code, JetBrains, Safari, Chrome and other browsers for false matches.
- [ ] Verify the archived, exported and mounted app identities without modifying the bundle. Check the Developer ID signature, notarization, stapled ticket and Gatekeeper acceptance.
- [ ] Complete five workdays of real use with at least 40 tasks, including 20 Slack, 20 certified Claude Code and six Respond/Edit actions. Require at least 90% with at most a light edit and zero wrong writes, silent profile switches, lost actionable drafts or privacy incidents.
- [ ] Retain only aggregate real-use outcomes. Run the recursive privacy scan before attaching evidence. Record PASS, FAIL or NOT RUN for every gate.
- [ ] Generate the immutable evidence manifest with `scripts/collect_adaptive_scribe_evidence.sh`. Confirm source, app, image and evidence match. A tooling check alone cannot pass a release gate.
- [x] Prepare [draft release notes](../../cadence-candidate-notes.md), minimum OS and permissions, install instructions, feature gates, known issues, rollback and support guidance. Candidate identity, checksum and actual release approval remain open.
- [ ] Obtain release-owner approval. If distribution is authorized, publish only the verified Release disk image and verify the downloaded artifact.

## 12 · Close the goal

- [ ] Publish a concise before-and-after demonstration, benchmark instructions, reviewable change summary, supported-feature matrix and outstanding limitations.
- [ ] Link each original requirement to its implementation, observed result and evidence. Review every unresolved failure and every unrun item.
- [ ] Distinguish built, installed, verified on a signed Mac, notarized and distributed. Name the tested commit and any different installed version.
- [ ] Keep incomplete experiments disabled. Document the next experiment for every missed target. Do not claim completion on the strength of isolated source checks.
- [ ] Record a final product decision and a separate release decision. Keep the goal open where required evidence remains missing.

## Evidence and related notes

- [Platform and editor matrix](../../cadence-capabilities.md) · [Session ownership and rollback](../../cadence-session-ownership.md)

- [Astra development prompt](README.md)
- [WISPR_FULL_REA](WISPR_FULL_REA.md) · [WISPR_REA_COMPLETE](WISPR_REA_COMPLETE.md) · [WISPR_UI_UX_REA](WISPR_UI_UX_REA.md)
- [GitHub mandate and reports](https://github.com/darshshah981/Cadence/tree/main/docs/research/wispr-flow)
- [Development evidence](../../cadence-development-evidence.md)
- [Delivery failures and simulated checks](../../../tools/ComposeHeadless/README.md)
- [Document memory and model comparison](../../../tools/ComposeDocumentMemoryProbe/README.md)
- [Audio benchmarks](../../../tools/DictationPauseProbe/README.md) · [Meeting citation replay](../../../tools/MeetingTimingProbe/README.md)
- [Release checklist](../../release-checklist.md) · [Evidence requirements](../../adaptive-scribe-release-evidence.md)
