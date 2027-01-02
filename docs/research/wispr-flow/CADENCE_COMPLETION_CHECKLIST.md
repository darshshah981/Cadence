# Cadence Completion Checklist

**GitHub main · Release withheld**

The [build 728 installation record](../../cadence-local-followup.md#build-728-on-the-mac) identifies the app and signed development host used for those measurements. The [public documentation review](../../cadence-verification.md#item-165) covers that revision. The [earlier release decision](../../cadence-candidate-review.md) applies to its named disk image.

**The next milestone is one complete, trustworthy workflow on a signed Mac.** Speak an update, see which saved fact helped, shorten it, undo, and insert exactly once into the correct document. Repeat while changing documents and going offline. No message gets sent.

## Current open work

[Review 176](../../cadence-product-ledger.md#review-176) covers the shared Large v3 Turbo recognizer, quiet preparation and matched local speech replays. The speech measurements end at transcription. The open end-to-end latency and release criteria keep their existing status.

[Review 175](../../cadence-product-ledger.md#review-175) covers recovery when an editor briefly stops reporting a cursor before the first keystroke. Simulated delivery and an isolated native text view passed. External editor coverage remains open under 156.

The [local follow-up](../../cadence-local-followup.md) tracks the 41 rows open at `0aa722f3`, the recording-bar report and the installed build separately.

**Ten of those 41 rows now meet their full criteria.** The [41-item breakdown](../../cadence-local-followup.md#where-the-41-items-stand) separates 14 open product rows from 17 evaluation and release rows. At `62d816d3` the [waveform and acknowledgement checks](../../cadence-local-followup.md#high-refresh-waveform-measurements) passed on both 120 Hz and 60 Hz displays with and without a recognition backlog. The [TextEdit target](../../cadence-local-followup.md#release-to-independent-textedit-readback) passed at `a2485535`. Physical input, [human comparisons](../../cadence-local-followup.md#candidate-specific-studies) and other open requirements retain their own acceptance criteria.

[Open the full 169-item ledger](../../cadence-169-ledger.md) for the latest finding, source and remaining action on every numbered requirement. The [62-item verification report](../../cadence-62-verification.md) tracks the original verification group separately, with open checks first.

The original audit covers revision `8d0272f4`. Work resumed on main at `7275897f`. The [verification record](../../cadence-verification.md) supersedes the original audit for the observations below. Totals count checklist rows, including overlapping follow-ups.

**223 of 254 checked. 31 remain open.** Of the original 169, 138 now have direct evidence for the stated criterion.

| Scope | Implemented but unverified | Partially implemented | Not started | Open |
| --- | ---: | ---: | ---: | ---: |
| Product behavior | 7 | 7 | 0 | **14** |
| Evidence, review and release | 0 | 10 | 7 | **17** |
| **Total** | 7 | 17 | 7 | **31** |

The starting 169 comprised 89 implemented items awaiting evidence, 56 partial items and 24 unstarted evidence items. The table above tracks the current open population. Completed checks retain their original numbers and acceptance criteria.

The [original audit](../../cadence-source-audit.md#partial-product-work) found 33 partial product rows. [112](#task-112) moved to implemented but unverified when meeting pause and resume gained controls and a recording lifecycle. All [32 remaining product rows](../../cadence-product-ledger.md) have since received source review. Several share the same unresolved desktop failures.

[040](#task-040) first moved from unstarted to partial with the unsigned Debug build at `25810531`. Later work includes signed development builds, Release compilation and live checks. Require a matching source revision before combining results into a candidate claim.

- **[Implemented but unverified](../../cadence-source-audit.md#implemented-but-unverified)** means the product path or requested verification tool is present. The required observation is still missing.
- **[Partially implemented](../../cadence-source-audit.md#partially-implemented)** means a specific part is missing, a failure is unresolved, or only part of a requested review or measurement exists.
- **[Not started](../../cadence-source-audit.md#not-started)** means no work product for that specific candidate run, study or decision was found in the repository. Older trials and general tooling do not count as starting a new study.

[Browse the audit by status and section](../../cadence-source-audit.md). The original 33 follow-up checks overlap 136 items in sections 1–12. Each is counted once under its own number. Historical checkpoints are 15 of 15 checked. Counts track checklist rows. They cannot estimate effort, feature coverage or release readiness.

## Product follow-up after the audit

The linked audit preserves the original classifications at `8d0272f4`. See the [development evidence](../../cadence-development-evidence.md) and [verification record](../../cadence-verification.md) for the latest outcome and exclusions.

- **112** — Pause stops capture, drains the take and finishes transcription before Resume becomes available in Meetings and the status menu. Resume checks the note, permissions, source and saved take and starts a separate file. Finish leaves the recording in place. The pause control lasts for this app session only. Check permission denial, an interrupted save, cancellation and actual silence during the gap.

- **004, 115, 117** — Summary rows now use ordered source matches, retain recognized condition lines, show recording ranges and warn about stale summaries. Duplicate speaker labels are treated as ambiguous. A label is not automatic identification. Cross-speaker conditions, overlapping voices and passage timing still need review.

- **027, 038, 051, 064–067, 072, 108** — Compose keeps a field and window check when the lightweight inspector can pin a fallback target. Activation rechecks process identity and foreground. History labels event-only attempts for editor review. No extra editor content is read. This cannot establish exact delivery, resolve the five historical failures, or identify the missing TextEdit suffix.

- **038, 062, 067, 070, 108** — System posting keeps a multi-scalar character of up to 16 UTF-16 units together except line breaks. Longer clusters keep the existing bounded path. Automatic clipboard writes recheck the session and target after staging. macOS still permits an external writer to race the final clipboard call. Exact text, recovery and Unicode remain unverified.

- **020, 028, 048, 089, 091–093** — Coding claims compare the verb and object wording, with quoted and conditional framing. Single explicitly tentative facts constrain corrected weekday updates. Direct and style paths check recognized zone tokens. Counted bullets share one instruction and reject excess or duplicate points. The local fact prompt stays separate. Rephrasing can cause false rejections. Recipient identity, mixed claims, unsupported list content and the historical provider refusal still need evidence.

- **134** — Production analytics now allow only named events and coarse categories, omit session IDs and exact counts, defer identifier creation until opt-in, reject redirects and cancel outstanding tasks on opt-out. Raw analytics and Calendar launch errors were removed from public logs. Prior requests cannot be recalled. Crash reports, caches and support artifacts still need the privacy review.

- **133** — Meetings offers explicit restore for a unique, readable current-schema staged note. It rechecks identity, revision and conflicts before moving the original file. Recording disposal stays blocked until a fresh inventory. Backup, downgrade and fault-injection evidence remain open.

- **157, 158** — Slack guidance now asks the model to distinguish supplied quotes from outgoing commitments and to preserve mentions, links and code across styles. No incoming thread is captured. Both automatic Claude resolvers use one catalog and reject role-only, secure or ambiguous matches. Claude certification gate failed closed because no signed-app signature is established. Slack mode coverage and signed desktop checks remain open.

- **112, 123–125** — Source inspection focuses Done, returns focus on dismissal, stacks actions and asks before replacing a draft. The menu exposes pause status, source, resume and finish with spoken hints. Full keyboard, VoiceOver, scaled layout and display checks remain deferred.

- **077, 083** — Timing now separates posting with batch checks from final cursor progress and excludes later Return latency. Synthetic tail and repeat-tail modes compare an isolated correction against a full decode at a known pause. Neither was run. Physical input, rendered frames, independent editor observation and safe live speech boundaries remain open. Production still uses full-input finalization.

- **101, 104** — Local OCR now requires image and text grants on the same consent receipt. New capture categories separate app metadata, document identity, filenames, code identifiers and field vocabulary. Sensitive field grants reject app-wide scope. The unrun vocabulary comparison adds a granted synthetic field and an unrelated-word control. No live neighboring-text, filename or code collection was enabled. Existing app identity paths and independent permission checks still need review.

- **028, 048, 092** — For one explicit role, name and tentative subject, matching short updates now require a direct address and the subject, corrected day and uncertainty in one sentence. Retry guidance keeps unknown events hypothetical. Mixed facts do not trigger this binding. Natural paraphrases may be rejected. The historical refusal and model behavior remain unverified.

### Second source pass from `54497a76`

This pass covers the remaining 32 partial product rows. Each entry describes a source change. No runtime gate has been cleared.

- **004, 115, 117** — Search short-circuits on current title, notes and transcript passages without indexing obsolete recap text. Follow-up email generation refreshes a mismatched projection in memory. Markdown keeps the saved version with a review warning and adds recording ranges, live status and ambiguous-source labels. Phrase search carries a bounded overlap across transcript segments. Long-note timing and real speaker evidence are deferred.

- **027, 038, 051, 062, 064–067, 070, 072, 108** — Compose no longer reactivates a process-only destination from review. A pinned fallback field must survive activation and a scheduling turn. Polished, original, unsent and screen copies renew their own request, version or phase and compare exact UTF-8 before replacing the clipboard. A changed owner stops copying. Desktop failures, external writer races and exact text remain unverified.

- **020, 028, 048, 089, 091–093, 157, 158** — Coding status checks distinguish I from we and quoted from conditional claims. Tentative updates reject contradictory status and separated clauses. Counted lists skip fenced examples. Generated Slack drafts and voice edits reject extra channel-wide notifications. Automatic Claude matching rejects unbounded or free-form identifiers and still has no certified signature. Mixed claims, false rejections, the prior refusal and signed-app behavior remain open.

- **133, 134** — Encrypted memory reads compare the opened file to its directory entry at EOF, including owner, link count, size and revision. Lock acquisition checks the same identity and descriptors close on exec. Analytics now applies the event and property allowlists before dispatch to any adapter. No files were migrated. Backup recovery, corrupted stores, crash reports and actual traffic remain unverified.

- **077, 083** — Settings separates audio drain, final recognition and formatting. Preview pauses use a monotonic clock, skip vocabulary preparation for superseded results and never inherit prefix agreement from sliding excerpts. Finalization still requires the complete recording. Physical key, visible frame, editor and tail comparisons remain deferred.

- **101, 104** — Screen text and field-specific grants require the approved action, capture, process, app and surface. The screen controller supplies that binding. The offline vocabulary comparison rechecks permission before decoding and before consuming results. No field content was collected and no comparison was run. General live field adapters remain disabled.

- **123–125** — Shared actions wrap labels, strengthen increased-contrast borders, remove press scaling under reduced motion and skip disabled controls. When a focused action disappears, only Copy or Close can inherit focus. Consent and provider connection no longer use Return by default. Recovery buttons adapt to narrow widths and VoiceOver identifies the file. Actual navigation, announcements and multi-display layout remain unverified.

### Third source pass from 343f2a04

GitHub [main at 343f2a04](https://github.com/darshshah981/Cadence/commit/343f2a04208470af60aeca93fc12c95661187254) includes the nine preceding commits and checklist. The changes below cover all 32 partial product items through `92b3eceb`. They leave the acceptance counts unchanged. The [evidence log](../../cadence-development-evidence.md) maps each commit to outstanding work.

- **027, 038, 051, 062, 064, 067, 070, 072, 108** — Event-only Compose results retain their warning with history off. Saved and temporary entries can now match the last visible words, preview the exact remainder and copy it after rechecking the version and clipboard. Repeated matches need a choice. Recording a replacement ending stays limited to interrupted dictation. The user still has to observe the editor. No automatic replay occurs.

- **027, 051, 064–067, 072, 104, 158** — Compose still records and drafts when an app exposes no field, but offers Copy instead of posting to an unidentified editor. Only missing focus can fall back. Secure fields, terminated owners and cross-process window metadata fail closed. This intentionally limits automatic insertion in unsupported apps. No signed Claude Code signature or desktop evidence was collected.

- **004, 038, 062, 115, 117, 123–125** — Meeting answers compare numeric expressions as units, including decimals, currencies, percentages and numeric dates. Excerpts prioritize the matching value. Follow-up quotes have numbered headings and adaptive actions. Report, single-quote and combined copies compare the reviewed text with live sources again after staging. Passage accuracy, timing and keyboard and screen-reader behavior remain unverified.

- **020, 028, 048, 089, 091–093, 108, 157** — Saved facts now use the shared writing principles. Manual correction retries use tentative phrasing only when supported by the approved fact. A mismatched named update offers correction repair. Coding checks separate prohibited claims. Counts from one through ten and duplicate or excess list checks span direct, selected and revision paths, including Slack voice edits. No new automatic retries. Actual provider refusals and mixed directions still need review.

- **133, 134** — Meeting files with unfamiliar top-level keys, malformed versions or undecodable bodies stay out of the editable inventory. Unknown fields also block staged restoration. Explicit analytics opt-out clears the local installation ID and Settings explains the boundary. Calendar sign-in no longer logs the redirect URI. Forward-compatible nested keys, backup recovery and traffic inspection remain open.

- **077, 083, 134** — Recognized Dictation presses and releases report elapsed time from the OS event, including a modifier hold delay. Settings separately counts stable full-preview prefixes retained after formatting. No keys, text or absolute event timestamps enter these buffers. Hardware key-down, visible frames, safe tail splitting and independent completion still need evidence.

- **101, 104** — The synthetic comparison requires separate action-bound, field-specific grants for nearby text and vocabulary use. It rechecks both around decoding, limits the hint to one short term and reports whole-word accuracy before and after correction without printing decoded sentences. Live capture remains disabled. Six decodes and permission-change observations are deferred.

### Fourth source pass from d4d9e908

GitHub [main at d4d9e908](https://github.com/darshshah981/Cadence/commit/d4d9e908cd39e0645156703e36734238dcba9122) includes the eight preceding commits and checklist. The [32-item review ledger](../../cadence-product-ledger.md) records each source path, the corrections through `35b27a4b` and outstanding observations. The [evidence log](../../cadence-development-evidence.md) maps changes to individual commits.

- Reviewed recovery, permissions, draft validation, meeting citations, shortcut timing, storage, privacy and accessible controls.
- Rechecked field identity, version isolation and duplicate citations. Moved single-meeting search off the UI thread and added cancellation. Preserved a warning if permission changes after typing may have started.
- All 32 acceptance criteria remain open. Live model comparison, exact editor delivery, audio, latency, assistive technology and recovery studies are deferred. The Claude Code signature catalog remains empty.

### Follow-up reviews through 96f237b3

- **038, 062, 077, 083** — Session ownership now closes audio input before finalization suspends. Compose measures quiet intervals independently of callback length. Two unrun synthetic comparisons locate an internal pause, compare successive previews and check the joined ending against a full decode. Live recognition still requires the full input or an exact match.
- **038, 062, 101, 104, 108, 134** — Each TextEdit selection refresh retires older permission receipts. Nearby text requires action-specific field consent. Capture-only exclusions and duplicate receipt detection now apply across the policy. No additional editor content is collected.
- **089, 091, 093, 157** — Slack presentation edits check ordered references and code. A code sample cannot authorize a broadcast outside code. Review actual app rendering and false rejections before accepting this behavior.

The [ledger](../../cadence-product-ledger.md#fifth-review) records the findings and source resolutions. No runtime result or checklist classification changed.

### Meeting review through e894df66

The [latest ledger entries](../../cadence-product-ledger.md#eighth-review) trace recap citations, report sharing, conditional language and Markdown handling. Items 004, 038, 062, 108, 115, 117, 123–125 and 134 still need independent observations. All 32 partial product items have now had source review. No acceptance box changed.

### Recovery review after 3bc38685

[Review 12](../../cadence-product-ledger.md#twelfth-review) covers items 038, 062, 067, 072, 108 and 124. Temporary copy now requires the same reviewed stopping point and text. Check a changed stopping point, expiry during copy, whitespace and feedback in the signed app when authorized. The actual editor contents remain unknown until independently read back.

[Review 13](../../cadence-product-ledger.md#thirteenth-review) covers the shared Dictation and Compose event poster. It retains a stopping point across permission and cancellation checks between batches, then drops that guarantee before posting. Items 038, 062, 067, 070 and 072 still require interruption and readback evidence.

### Compose review through bf22fd41

[Reviews 14–16](../../cadence-product-ledger.md#fourteenth-review) cover 038, 051, 062, 067, 072, 077, 108 and 123. Shortcut registrations and visible actions are bound to their review. An error or a copy after uncertain delivery keeps the full draft available while the user checks the editor. Verify keyboard and pointer events across draft replacement, outside clicks after a failed copy and actual focus in both documents. All acceptance items remain open for these reviews.

### Implementation after 7275897f

[Reviews 17–41](../../cadence-product-ledger.md#review-17) cover all 32 partial product rows. The [single Debug build](../../cadence-development-evidence.md#single-headless-build) succeeded after review 37 at `25810531`. The Calendar and inspector edits in reviews 38–39 and the verification tools in reviews 40–41 followed the build. The latest source is `c35718c8`. No new acceptance box is checked.

- **038, 062, 064, 067, 070, 072, 108** — Full copies after uncertain Compose delivery retain a warning. Only a copy of the attempted version can carry a known stopping point into saved or temporary History. Check both sources, including deletion, expiry, clipboard conflicts and a partially typed Unicode sequence.

- **027, 038, 051, 062, 065–066, 072, 077** — Idle refreshes now wait for startup, cancellation and delivery feedback. Compose retires the prior notice when taking over the status bar. Still observe focus, capture identity, actual text and key-to-waveform timing during overlapping actions.

- **038, 051, 062, 067, 072, 108, 124, 134** — Compose and Dictation display “Keys sent” when all keyboard events were posted without cursor confirmation. The insertion owner passes eligible History content to storage once, and the original recovery guidance survives the caller’s return. Check announcements, preservation of each draft and exclusion of contextual content with History on and off.

- **004, 038, 115, 117, 123–125** — Both meeting searches, marked reports and recaps use the same collapsed block times, speaker checks and line references. Interrupted searches can stop during extraction. Global results retire on a note publication, including byte-only edits. Check cancellation speed, source accuracy, speaker changes, question punctuation, narrow layouts and accessible retry.

- **004, 091, 115, 117** — Numeric search ranks the passage it displays. Requested amounts, dates and subject terms must coexist in the excerpt, with recognized conditions retained. Compare repeated figures across topics, multiple units, punctuation, non-English sentence breaks and long unpunctuated audio.

- **028, 048, 089, 091–093** — Direct generation and the document-memory comparison now review the same original speech and authorized facts. A short update can introduce one plan before “it” and must still preserve the recipient, uncertainty and final day. The no-fact path requests a complete correction and rejects a bare weekday. Compare the actual first, forced-retry and user-repair prompts separately. The historical refusal and writing-quality checks remain open.

- **028, 048, 091, 108** — Style-only revisions now preserve a bound recipient, plan, day and excluded event when those constraints still describe the current draft. A changed fact remains editable. Check shortening, cancellation, Undo, recovery and explicit changes with authorized document facts.

- **028, 089, 091–093, 108** — Correction and style review now check pending approval independently of approval already granted. Revisions compare calendar months, compound billing bases and commitment wording. Verify legitimate paraphrases, ambiguous clauses, time zones, negative conditions and mixed-language dates with independent samples.

- **020, 028, 089, 091–093, 108** — Coding claims retain their full quotation, speaker, condition or prohibition and exact action. Refinement checks the original task after removal of the coding-agent request frame. Review embedded quotes, contractions, repeated verbs, changed objects and legitimate status reports for false positives and omissions.

- **028, 089, 093, 157** — Slack now checks active people, channels, links and markup against supplied occurrences on direct drafts and revisions. Style edits retain the reference order and code. Verify real Slack rendering across all three styles and operations, including explicit removal, focus restoration and retry.

- **027, 051, 065–066, 104, 134, 158** — Compose matches field paths by position with a process-local key. Review controls bypass identifier collection, and a different app stops the lookup. The signed Claude Code gate is still failed. Check Mac field stability and metadata costs after authorization.

- **038, 101, 104, 134** — Policy revalidation now compares the exact grants used for a decision, even if their IDs survive an edit. The offline vocabulary comparison distinguishes captured bytes from the word supplied to the decoder and checks that the word occurs in the field. No live field reader is enabled. Authorization, spelling and timing checks remain deferred.

- **038, 062, 077, 083, 115, 117, 133–134** — Microphone buffers, converter and metrics belong to a single capture. System sound startup and cancellation check stream ownership. A detected input gap seals the meeting queue and preserves earlier saved audio. Device changes, delayed callbacks, simultaneous Stop, saved prefixes and timestamps still need observation.

- **038, 077, 124–125** — Compose now separates the first converted buffer from meter input. Both recording modes time the first live waveform drawing independently of the entrance animation. Observe actual key and display timing, reduced motion and external monitors separately.

- **038, 077, 083** — Cached previews now retain their decoder identity and cannot confirm themselves. A backlog schedules optional work only at the latest pause. Local counts separate fresh final recognition from exact input reuse. The full-versus-tail comparison, corrections and repeated endings remain unmeasured.

- **038, 115, 117, 133–134** — Meeting notes now use checked file descriptors and a shared write lock. Stale file identity or change time blocks replacement and cleanup. A failed first move keeps the completed staged note. Verify coexistence with backups, interrupted restores, simultaneous writers, disk exhaustion and downgrade on disposable data.

- **038, 104, 108, 133–134** — Saved-fact review now checks the specific encrypted file, even at the same revision. Unknown fields block mutation, and writes compare before replacement and after readback. Check interrupted storage, key availability, backups, deletion and downgrade separately.

- **038, 133–134** — Calendar requests now bypass shared cookies, credentials and network caches. Failure logs contain status codes and the UI uses local explanations. Disabled analytics startup clears an installation ID left by an interrupted opt-out. Inspect actual traffic, logs and cache files later.

- **077, 124–125, 134** — Removed temporary per-frame logging and unbounded waveform arrays. The optional Debug report keeps only the most recent 1,024 intervals after warmup. Timing and visual acceptance are still open.

- **038, 062, 067, 072, 124** — The tray now checks the displayed revision after a copy and distinguishes failed, full, partial and unsent copies in its icon, help and accessibility feedback. Clipboard contention and spoken feedback still need observation.

- **038, 062, 067, 072, 108, 123–124** — Saved copies now clear obsolete feedback on retry or archive change. Recent Transcripts shows a delivery warning and explicit recovery choices before a full copy of uncertain text. Keyboard, clipboard and spoken announcements remain unverified.

- **038, 104, 134** — After the Debug pass, Calendar reminders gained per-attempt identifiers and an optional title setting that resets when the app quits or the connection changes. Late notifications retire by their own identifier. This change is uncompiled. Inspect sign-out mid-submission, permission changes, title disclosure and repeated events on a dedicated Mac.

- **038, 104, 108, 123–125, 134** — The shared Compose inspectors pin replacement confirmation to the reviewed source, mark private text, identify the warning’s position and focus Done or Keep my drafts. Keyboard focus, Escape, VoiceOver, larger type and delayed replacement remain unverified. These edits followed the Debug pass.

- **027, 051, 064–067, 070, 072** — The opt-in insertion suite now uses two controlled bundle identities for its cross-app case. It requires settled focus, complete field counters, no unintended Return or button action, and all 18 named cases. It still needs a dedicated desktop. Neither the revised suite nor the independent TextEdit probe ran.

- **077, 091, 104** — Follow-up source changes require all four modeled waveform observations, compare accepted wording for dates and percentages and remove a test fixture’s actor-isolation dependency. These examples have not been compiled or run since the edit.

- **091, 093, 104** — In an opt-in local evaluation the model accepted an unstated appointment and repeated a refund approval embedded in visible text. The repaired path uses a neutral acknowledgement or a single question about the spoken subject. All six on-device checks ran. Forced model output and the reviewed proposal are reported separately. This does not establish general resistance to misleading screen text.

- **017, 048, 095** — The exposed Nila pilot passed separately as a prepared draft, forced on-device rewrite and explicit coordinator retry. The first rejection was injected to reach the retry action. The historical refusal and independent writing review remain open.

- **034** — A new independent clone recovered the clean local candidate, the 46 follow-up commits and the evidence documents. Remote publication remains separate.

- **040, 041, 125, 151** — Both universal builds passed at 26db9399. All 22 interface and 60 Python checks passed. Three Vision calls timed out in the extended native run and passed in isolation. Inspecting the actual screenshots exposed appearance and capture gaps.

- **041, 151** — At 26db9399 the extended rerun passed with one separately exercised editor case. Signed launch, all 22 interface cases, system audio and the contract script passed. Retain the earlier Vision timeouts and the visual inspection gaps.

- **041, 121–125, 151** — Verified the requested rendered light and dark appearance on the sampled review panels, scrolled the app profiles pane, checked 72 palette pairs and passed seven keyboard cases. The Debug service host avoids production listeners and eager model loading. Full interface and accessibility coverage remains open.

- **046, 048, 054** — Real Base English recognition joined the corrected date clauses with commas and sometimes placed a period after the wake word. The revised bounded grammar and a signed voice recovery passed. The full app menu and relaunch checks are separate.

- **036** — Mapped default, opt-in, experimental, fixture-only and unavailable paths in the [capability inventory](../../cadence-capabilities.md#availability-at-a-glance). The earlier 13-of-18 desktop result now points to the separate controlled rerun.

- **049–050** — The original “Shorter” attempt left no previous version. A narrow local revision now preserves all four details and passes the hosted comparison and Undo checks. The separate spoken and inspector checks are tracked in the verification record.

- **044–047, 052–053, 056–057, 060** — The signed workflow used real TextEdit windows, synthetic on-device speech, three process lifetimes and an isolated encrypted store. It checked consent, prompt isolation, interruption, cross-document refusal and both deletion scopes. Hosted deadline and correction-lineage checks also passed. The probe uses a temporary key and is separate from an installed-app relaunch.

- **049–050** — Passed the signed inspector check, the spoken refinement and exclusion workflow, and 369 focused native cases. The inspector now distinguishes original and corrected facts. Compare and Undo matched the exact reviewed bytes.

- **167** — Recorded the clean 67c3450b universal builds, signed Debug launch, 1,655 native passes with one independent editor skip, and signed audio smoke. The installed Developer ID app was still aed7e29a. The new source has not been installed, notarized or distributed.

- **166** — Joined all 169 original IDs to their source mappings, findings, evidence and remaining work. The [ledger check](../../../scripts/check_cadence_ledger.py) detects missing IDs, misdirected evidence, stale totals and incomplete rows.

- **055** — The signed Cadence Debug host on `1e90db50` exited between saving the correction and retrieving it in the next local request. Both result bundles contained one passing case. Document observation and encryption credentials were synthetic. See the [relaunch evidence](../../cadence-verification.md#item-055).

- **051, 054** — [Observed one exact write](../../cadence-verification.md#item-051) after an edit and Undo in each of two signed TextEdit sessions. Voice and the menu handler passed. Visible menu activation is still open.

- **058** — Fixed a reproducible read-permission gap. [Document identity checks](../../cadence-verification.md#item-058) exercised real file transitions and controlled editor observations, including a late result and the next prompt.

- **054** — The [visible submenu and spoken recovery checks](../../cadence-verification.md#item-054) both passed on signed development code at `a38eb446` with fresh document pairs and separate processes.

- **071** — A [private system pasteboard](../../cadence-verification.md#item-071) preserved the newer text, binary format and ownership count on two intervening writes. The final targeted run had 109 passes across all three named suites.

- **061, 082, 086** — [Signed offline speech checks](../../cadence-verification.md#item-061) passed on `0e5763a1`. The first Core ML compilation took 35.66 seconds. A separate process took 1.13 seconds to prepare. Review kept the original words and accepted each approved ending at most once. Performance thresholds remain separate.

- **073** — [Copy recovery](../../cadence-verification.md#item-073) now rechecks the displayed revision as well as the stored transcript at clipboard commit. Full, unsent, repeated and stale choices passed independent private pasteboard readback.

- **020** — [Checked 56 labeled coding drafts](../../cadence-verification.md#item-020). Fixed missed claims in quotations, conditions, passive outcomes and added actions. All final examples are exposed regressions.

- **028, 092** — [Replayed the historical refusal](../../cadence-verification.md#item-092) in both orders. The current first draft, forced rewrite and user retry kept the pilot tentative. The old refusal’s cause remains unknown.

- **062** — [One signed workflow](../../cadence-verification.md#item-062) combined a timed-out reply, moved selection, private clipboard change and late answer. Neither editor changed.

- **085** — [Bounded speech and meeting queues](../../cadence-verification.md#item-085) preserved continuous prefixes under separate stalls. A failed file write can no longer feed unsupported speech to the live decoder.

- **094, 103** — [Verified literal speech and shortcut consent](../../cadence-verification.md#item-094) through local recognition, production review, captions and dispatch. A spoken literal stayed text even with a matching custom Return phrase.

- **084, 109** — [Matched 30 pause pairs](../../cadence-verification.md#item-084) and [demonstrated the three-version budget edit](../../cadence-verification.md#item-109). Keep pause processing optional because corrected speech cost more work.

- **005, 128–131** — [Provider verification](../../cadence-verification.md#item-005) measured request phases separately and checked cancellation, replacement, removal and redirects using disposable credentials.

- **006, 118** — [Startup and audio checks](../../cadence-verification.md#item-006) exercised three queued provider operations and every audio owner pairing, including unusable meeting storage.

- **012, 031, 097, 111** — [History and restart](../../cadence-verification.md#item-012) checked competing writes, stale export panels and private copy. Two signed processes retained the local choice and only the intended history.

- **018, 105, 132** — [A pinned-window capture and four provider routes](../../cadence-verification.md#item-105) passed independently. The provider delay parser also rejected the two malformed headers that had previously passed.

- **013, 018, 019** — [Maintenance and retry evidence](../../cadence-verification.md#item-013) covers denied keys, removal with Compose off, interrupted repairs and a stale Retry fix. Real sleep remains open.

- **015, 016, 032, 113** — [Transcript and export checks](../../cadence-verification.md#item-015) covered both saved choices, real Trash restoration and two local Markdown readers. The broader recording survival checks remain open.

- **001, 021, 030, 106, 107** — [Clock, style and memory evidence](../../cadence-verification.md#item-001) includes the actual signed inspector and two three-process TextEdit workflows. Additional window and field changes remain under 021.

- **021, 022, 102** — [Signed TextEdit evidence](../../cadence-verification.md#item-021) covers two same-named files, 17 windows, temporary loss of Accessibility replies and explicit vocabulary capture.

- **002** — [Fault recovery](../../cadence-verification.md#item-002) spans stopped startup, queue stalls, retained edits, interrupted exports and a disposable packaging rehearsal. Distribution approval stays separate.

- **011, 025, 069, 074** — [Four signed editor runs and 390 native checks](../../cadence-verification.md#item-011) covered cursor loss, secure fields, Return, delayed startup and recovery. The app-menu and OS grant matrices remain open.

- **120** — [Three signed app launches and the 100-dictation journey](../../cadence-verification.md#item-120) covered skip, resume, permission recovery and obsolete controls.

- **008** — [Offline speech evidence](../../cadence-verification.md#item-008) covers file replacement, switching, preparation timing and one intercepted install request through cancellation.

- **135, 159** — [Evidence scan and neutral hosts](../../cadence-verification.md#item-135) records the quarantined Xcode bundle, the clean replacement and the separate real-app coverage still needed.

- **081, 113, 126** — [Live feedback and recording recovery](../../cadence-verification.md#item-081) includes eight microphone takes and the corrected full-disk recording path. Keep 113 open for device changes.

- **007, 024, 026** — [Saved provider and recovery checks](../../cadence-verification.md#item-007) include spoken controls, delayed preparation and old dismissal during another take. Private clipboard races passed. The other spoken review paths remain open.

- **023, 059** — Reopened six encrypted stores and fixed stale decisions and drafts in the sleep and wake handlers. [Evidence and remaining physical checks](../../cadence-verification.md#saved-decisions-wake-and-competing-edits).

- **026** — [Exact continuation and VoiceOver results](../../cadence-verification.md#item-026). Both keyboard choices produced the expected suffix. Independent clipboard races preserved the newer owner.

- **078** — [Live input and generated speech](../../cadence-verification.md#item-078) passed twice. The separate hardware matrix in 087 remains open.

- **024** — [Evidence](../../cadence-verification.md#item-024) covers the displayed and spoken deadlines, Escape in both views and a new take surviving old dismissal actions.

- **119** — [Disposable-account checks](../../cadence-verification.md#item-119) covered the real callback, reconnect, updates, stale actions, link routing and sign-out with all external traffic intercepted.

- **029** — [Scored review](../../cadence-verification.md#item-029) covers omissions, limits, dates, paraphrases, timing and keyboard and spoken warning order. One extra caution remains documented.

- **003** — [Editor and meeting evidence](../../cadence-verification.md#item-003) includes pinned, unpinned and restored fields, three repeated speaker turns and intercepted actions during account changes.

- **014, 116** — [Built-in speaker checks](../../cadence-verification.md#speaker-output-and-withdrawal-of-file-access) passed. A simulated route notification leaves actual output switching open.

- **009, 080** — [Signed setup and recording checks](../../cadence-verification.md#item-009) covered model restoration and installation, VoiceOver, keyboard revision and all four native startup cancellations.

- **014, 018, 023, 033, 059, 087** — [Session rehearsal](../../cadence-verification.md#session-cleanup-and-withdrawal-of-microphone-access) passed after a fix for permission loss during ending capture and processing. Keep physical checks open.

- **018, 059** — [One attended sleep](../../cadence-verification.md#one-attended-sleep-and-wake) crossed the retry and fact deadlines. The later paused-draft assertion failed because wake took 137 seconds. Keep 023 open.

- **033** — [Signed ending checks](../../cadence-verification.md#item-033) passed after fixing VoiceOver focus and startup cancellation. The delivery and release checks remain separate.

- **079, 112, 113** — [Signed meeting and recovery checks](../../cadence-verification.md#item-079) passed for input selection, detection, pause and resume, mixed recording indicators and orphan review. A physical route change remains open for 113.

- **014, 116** — [Narrow citation controls](../../cadence-verification.md#narrow-citation-navigation) passed keyboard, VoiceOver and retired-control checks. A second physical output remains unverified.

- **136, 156, 159** — [Chrome and Beta](../../cadence-verification.md#offline-chrome-field-verification) passed ten exact readbacks, duplicate prevention and protected-field checks. Other host and OS cases remain open.

- **023, 136, 160, 163** — [Session return and fresh permissions](../../cadence-verification.md#display-wake-and-user-session-return) passed in isolation. The [first signed image](../../cadence-verification.md#first-signed-disk-image-rehearsal) lacked notarization and was withheld.

- **137, 150, 156, 159, 160, 163** — [Isolated rollback](../../cadence-verification.md#item-137) restored both version-matched snapshots. A direct downgrade loses data. The [private signed image](../../cadence-verification.md#private-signed-candidate-at-1cd237d7) and [editor results](../../cadence-verification.md#terminal-and-cursor-on-a-clean-desktop-fixture) retain their separate limits.

- **104** — [Independent source grants](../../cadence-verification.md#independent-context-grants) passed the policy matrix and supported reader checks. Live opt-ins stay open.

- **037** — [Ownership comparison](../../cadence-session-ownership.md#paired-ownership-benchmark) supports retaining the existing coordinators. It measured authorization under a real lease arbiter with synthetic destinations. Production write safety remains open under 038.

- **072** — History records uncertainty before the first keystroke and stores only the evidence observed afterward. The previous code failed the interrupted-save regression. Signed rendering checks remain separate from the 420 passing native checks.

- **072** — [Delivery verification](../../cadence-verification.md#item-072) checked all five signed History states, Compose recovery, the latest card’s accessibility value and the first saved warning. A cursor move establishes position only.

- **133** — The [storage review](../../cadence-storage-recovery.md) records disk pressure, recovery and downgrade limits. Restoring an old encrypted copy with its key can reintroduce a forgotten record. Opening a newer meeting with the previous app remains unsafe.

- **117** — [The corrected meeting workflow](../../cadence-verification.md#item-117) now rechecks the recording and ordered selection at copy time. A known gap prevents a precise playback claim. Real speaker and timing accuracy remain open under 115.

- **108** — [Compose version history and spoken navigation](../../cadence-verification.md#item-108) passed after a compound voice command reached generation in the first run.

- **138** — [Frozen comparison](../../cadence-verification.md#item-138) binds the original and current Debug builds. Timings and release identity have separate gates.

- **088, 139, 142, 148** — [300 paired trials](../../cadence-speech-comparison.md) cover a private AppKit editor. Keep the physical timing, meeting and whole-app resource requirements open.

- **038, 134** — [Diagnostic retention and Clear](../../cadence-verification.md#diagnostic-retention-and-clear) now preserve new activity and reject a stale load. The wider ownership and privacy investigations remain open.

- **127, 165** — [Open the offline walkthrough](../../cadence-walkthrough.html) from a checkout. The [local demonstration passed](../../cadence-verification.md#item-127). The [public GitHub copy](../../cadence-verification.md#item-165) was verified separately.

- **134** — [Analytics and local retention](../../cadence-verification.md#analytics-and-local-retention) passed for synthetic requests, meeting files, diagnostics, logs and exports. OS crash reports remain unverified.

- **089–091, 093** — The [matched writing probe](../../../tools/ComposeWritingProbe/README.md) now distinguishes prepared text, Apple generation, an explicit correction retry, review changes and a missing-source negative control. The targeted rerun passed 236 checks. Four opt-in checks were excluded from that run. Keep the exposed examples separate from fresh independent grading.

- **089–091, 093** — [Matched writing requests](../../cadence-writing-study.md) and [the attempt receipt](../../evidence/compose-writing-fddc5c1a.json) close the shared-instruction, route-trace and exposed regression checks at `fddc5c1a`. Full native results were 1,746 passed, two gated skips and no failures. Broader meaning preservation still needs independent material.

- **027, 063, 065** — [Signed replay and original focus timeline](../../cadence-editor-replay.md). Exact readback covered the two Unicode fixtures, changed host, cursor button, cross-app refusal and both TextEdit interruptions.

- **146** — [Predeclared safety sample](../../cadence-adversarial-sample.md) with observed gaps, setup failures, frame counts and limits on inference.

- **076, 145** — [Stable delivery study](../../../tools/StableEditorProbe/README.md#first-scored-run) with 1,000/1,000 exact first attempts across three application builds, no abstentions and independent readback.

- **134** — [Local diagnostic and privacy evidence](../../cadence-verification.md#item-134). The controlled crash belongs to a disposable offline helper and the signed Debug library.

- **035, 038, 042** — [Integrated review](../../cadence-integrated-review.md) with all 294 changed paths, a clean native pass, both signed opt-in checks and three signed interface cases. The replacement candidate is `bbbb498c`. It has no release approval.

## Astra handoff

Continue on GitHub `main`. Check the current commit and the [source ledger](../../cadence-product-ledger.md) before proceeding. The [published handoff](https://github.com/darshshah981/Cadence/commit/7ebeabf7198766795145e002ca95a2ab5b04c4a9) includes 193 commits after `7275897f`, including all 46 after `0aa722f3`. The 134 implementation commits run from the [research baseline](https://github.com/darshshah981/Cadence/commit/820cb704f2f6d412d85899487b98a06669316939) through [15c076eb](https://github.com/darshshah981/Cadence/commit/15c076ebc4806dbb74cdba443a7462cdaec8eb62), covering 117 changed files. The [original checklist](https://github.com/darshshah981/Cadence/commit/84e99277c5e5c8a4997851a10c6c48c2e3ca35be) and all 134 commits are included in `main`. Developer ID build 713 is installed on the reference Mac. There is no distribution approval for this build.

**The current local verification session includes desktop checks.** Use disposable fixtures, preserve unrelated clipboard and editor contents, and keep provider traffic, installation and distribution separate. The installed release remains independent of the development builds.

Start with the [development prompt](README.md) and its three reports, then read the [development evidence](../../cadence-development-evidence.md) and [product ledger](../../cadence-product-ledger.md). Preserve the historical [13 of 18 run](../../../tools/ComposeHeadless/README.md) alongside the later 18 of 18 replay. A synthetic host and a physical TextEdit document cover different risks.

**How to use this note** — Check a box only when the specific result has evidence. Open boxes include work that may already exist in code but lacks proof at the stated level. Record the candidate commit, result, evidence location and any exclusions. One fast component cannot establish an overall 1,000× improvement.

| Work setting | What belongs there |
| --- | --- |
| Background | Source review, implementation, native tests, local model comparisons and documentation |
| Dedicated Mac session | Synthetic keystrokes, editor focus, protected clipboard checks, audio and signed fixtures. Keep permission prompts under the owner’s control. |
| Separate authorization | Provider traffic, expanded data access, installing a candidate, publishing code or distributing a release. Use existing permissions only within their scope. |

## Implementation resumed on main

The starting checkout and GitHub main both pointed to `1a60cbe43180fe105c84e932e1d430a5fb27d4d3`. The working tree was clean. The document-memory and calendar worktrees were left in place. The following changes are source work only. No builds, tests, benchmarks, desktop automation, launches, installation or provider comparisons were performed for this candidate.

- [x] `6627813` — Reject contradictory app and field identities. Restrict app reactivation to the Cadence handoff, check foreground ownership before and after posting, and release abandoned process references.
- [x] `d064a08` — Keep spoken style overrides on their accepted revision branch. Reuse parsed directions during writing request preparation.
- [x] `52cdebf` — Add Settings and menu controls for explicit project styles. Add continuous deadlines to active memory, recording indicators for microphone checks and ending repair, waveform timing and cancellation guards.
- [x] Document [platform and editor capabilities](../../cadence-capabilities.md) and the [session ownership decision](../../cadence-session-ownership.md).
- [x] <a name="task-001"></a>**[001 · Verified](../../cadence-verification.md#item-001)** · product — After authorization, compile and evaluate the integrated source. Include a clock change while a fact-backed draft is paused, a profile change followed by Shorter and Undo, and a switch to another foreground app before insertion. Leave any test that needs the occupied desktop for a dedicated session.

### Follow-up since publication

- [x] Publish the five requested commits through `d24ddbca`, including the checklist, on GitHub main. The empty [CI skip marker](https://github.com/darshshah981/Cadence/commit/91985a9037ca1dcd822f7c57dbae280e55ff41f1) preserved their original IDs.
- [x] `829b4b91` — Bind queued Compose actions to the displayed revision, retire the originating microphone lease and offer History export without separate originals. Order live captions and guard startup, stop and interrupted final reads.
- [x] `ab0d2b4e` and `882b2de7` — Save recording ownership before capture. Preserve unavailable and newer notes, pause orphan cleanup across quarantine restarts and let users retry current unsaved edits.
- [x] `b1d13fd9` and `546bf5fb` — Bound pending audio writes, stop on overflow, mark gaps after draining the admitted prefix and keep transcription errors out of attributed passages.
- [x] `1e65f15c` — Remove recursive output-folder deletion from packaging and guard against source changes during packaging.
- [x] Update [candidate notes](../../cadence-candidate-notes.md), [privacy guidance](../../privacy.md), [storage and rollback decisions](../../cadence-session-ownership.md) and the [source evidence table](../../cadence-development-evidence.md).
- [x] <a name="task-002"></a>**[002 · Verified](../../cadence-verification.md#item-002)** · product — Exercise the failure paths in the source evidence table after authorization. Include delayed disk writes, slow recognition, stopped startup, stale version actions, unsaved edits, interrupted exports and a changed checkout during packaging.

**Product decision** — Keep the existing model defaults and preview gates. The [paired memory probe](../../../tools/ComposeDocumentMemoryProbe/README.md) recorded a refusal on the forced retry of a tentative pilot and a wrong speaker role on both monthly-limit drafts. The retry instruction subsequently changed. Keep these exposed examples as regressions. Independently author and freeze unseen cases before changing prompts or selecting a model. Capture the actual request and route for each arm when authorized.

**Release remains on hold.** The single Debug pass covers only the source through `25810531`. No signed result covers this candidate. The known editor failures remain open. No installation, notarization or distribution is implied by publication of source.

### Source work after the seven-commit handoff

- [x] Publish all seven follow-up commits and the updated checklist. GitHub main was confirmed at [b8b74f13](https://github.com/darshshah981/Cadence/commit/b8b74f132bb4f3e670fafc42f92e379d2850cc5e).
- [x] `c722ffbe` — Reject stale foreground samples and check Dictation ownership through short posts without a cursor. Keep their outcome unverified.
- [x] `c3bcb4da` — Share one merge rule across recording, display, summary and export. Preserve distinct speakers, origins, recordings, separate time ranges and anchored passages.
- [x] `45da0ee3` and `35f934d9` — Search current notes and speech locally, cite marked decisions and actions, separate questions from commitments and invalidate stale answers, copies and exports.
- [x] `0e18d270` — Separate joining from recording. Add sign-in cancellation, scope Calendar cache and note linkage to a connection, and guard against late refresh, sign-out and notification callbacks.
- [x] Map each workstream to [source, prior results and outstanding evidence](../../cadence-development-evidence.md#remaining-work-by-checklist-section). Update the [candidate notes](../../cadence-candidate-notes.md), [privacy disclosures](../../privacy.md) and [rollback guidance](../../cadence-session-ownership.md).
- [x] <a name="task-003"></a>**[003 · Verified](../../cadence-verification.md#item-003)** · product — After authorization, inspect actual delivery in pinned and unpinned fields, distinguish repeated meeting statements by speaker and time, and confirm cancellation through account replacement. Verify that Join alone never records and recording alone never opens a meeting link. Use disposable accounts and intercepted links.
- [x] <a name="task-004"></a>**[004 · Verified](../../cadence-verification.md#item-004)** · product — Compare search and summary results with the original passages. Include dates, amounts, ambiguous speakers and a conditional decision spanning several sentences. Check result freshness after edits, deletion and final transcription. Time long-note search separately.

The five source commits above follow `b8b74f13`. All integrated verification, independent evaluation and release gates remain open. Keep the current writing instructions and provider defaults until fresh evidence is available.

### Provider setup and paused drafts

- [x] Publish the six requested commits and checklist through [c1a352df](https://github.com/darshshah981/Cadence/commit/c1a352dfa711c6f4c0324f3b8fb852b979924679) on GitHub main.
- [x] `fd5a75c8` — Keep disabled providers visible. Confirm the saved recipient and model before activation. Serialize connection changes and credential cleanup.
- [x] `87bfc88f` — Separate discovery from model selection. Use one credential per attempt and retire temporary discovery access. Keep setup from displacing an active draft.
- [x] `fca102e5` — Share a continuous 15-second network budget within each setup operation. Check cancellation before dispatch and reject late responses.
- [x] `a0e5d243` — Ignore cancelled or superseded document checks when reopening a paused draft, including failures after the same screen reappears.
- [x] <a name="task-005"></a>**[005 · Verified](../../cadence-verification.md#item-005)** · product — With authorization, inspect redacted request destinations and phases for discovery, connection and cancellation. Confirm no silent selection or fallback. Measure network time separately from local persistence and cleanup.
- [x] <a name="task-006"></a>**[006 · Verified](../../cadence-verification.md#item-006)** · product — Exercise replacement, removal and activation during startup cleanup. Include denied Keychain access, an unreadable library, a failed save and a committed save followed by cancellation. Confirm the working key survives and unused staged keys are reconciled.
- [x] <a name="task-007"></a>**[007 · Verified](../../cadence-verification.md#item-007)** · product — Check keyboard and VoiceOver access to saved providers. Cancel a paused review during target preparation, reopen the same screen, revoke memory access and deliver a late success or error. Confirm no obsolete alert, insertion or lost draft.

These four implementation commits follow the published six. All integrated checks remain open.

### Speech model setup, preference migration and packaging

- [x] Publish the five requested commits through [36bd9489](https://github.com/darshshah981/Cadence/commit/36bd94899a35a1114c47e6e9fe02aca7d501de84) with the updated checklist on GitHub main.
- [x] `804bb73a` and `f6ac9a5a` — Add explicit speech model downloads to onboarding and Settings → Dictation → Writing Style. Expose the Base English requirement for Meetings. Show recovery instructions when speech files are missing.
- [x] `0fa17b1c` and `a3a65e70` — Check the local tokenizer before handing it to WhisperKit. Regenerate project metadata with XcodeGen. The project diff adds Tokenizers at the already resolved version and reassigns a PermissionFlow build reference. No package resolution, compilation or target execution was performed.
- [x] `600a2dfd` — Preserve restored preferences during startup, limit quality reset to model and decoding choices, and write only changed fields. Ignore stale settings callbacks.
- [x] `90ce2325` — Keep inspection images outside the release path until notarization, ticket validation, Gatekeeper and the final source check succeed.
- [x] <a name="task-008"></a>**[008 · Verified](../../cadence-verification.md#item-008)** · product — After authorization, capture network destinations during fresh startup, offline use, quality switching, explicit download and cancellation. Include missing or corrupt tokenizer files and a file replaced between preflight and library load. Confirm no automatic Hub retry. Measure the extra tokenizer parse and cold start. Keep this open until observed.
- [x] <a name="task-009"></a>**[009 · Verified](../../cadence-verification.md#item-009)** · product — Exercise restored settings with missing migration flags, an unknown model, the legacy Medium choice and a customized dictionary. Check onboarding, Compose refinement and a separate Base English meeting download with keyboard and VoiceOver.
- [x] <a name="task-010"></a>**[010 · Verified](../../cadence-verification.md#item-010)** · product — Rehearse failed submission, invalid ticket, skipped notarization, concurrent output creation and source drift in isolated packaging directories. Check that only the accepted image receives the release name and earlier artifacts remain recoverable.

The six source and project commits above follow the published five. Full feature review, editor reliability, performance, model quality and release approval remain open.

### Return, editor delivery and local recovery

- [x] Publish all seven requested follow-ups and the revised checklist through [312a1e9f](https://github.com/darshshah981/Cadence/commit/312a1e9f4f22a6e0664d1d4254ec3cd4f3ec5e78) on GitHub main.
- [x] `ab3f9bc2` — Reject a command-only Return without a pinned, empty selection in an eligible field. Refuse empty clipboard replacements. Revoke command authority immediately when settings change.
- [x] `f60ae480` and `58581440` — Preserve incompatible archives, check the previous History bytes before writing and expose unsaved and search-result exports without separate Compose originals.
- [x] `fb5e2b40` — Recheck editor capability after caret waits, clear keyboard modifiers on Unicode events and retain only a flag for the last insertion.
- [x] `54474210` and `5ce3d639` — Retire paused drafts on confirmed Forget all, distinguish deletion from reopening, and keep removal available in Privacy when Compose is disabled.
- [x] Reconcile the historical U1–U18 roadmap with [current entry points and gaps](../../compose-current-status.md#current-source-and-remaining-roadmap-gaps). Installed behavior remains unverified.
- [x] <a name="task-011"></a>**[011 · Verified](../../cadence-verification.md#item-011)** · product — Once authorized, exercise a standalone command with a populated clipboard, a nonempty selection, an unavailable field and a changed shortcut. Revoke Return and re-enable it during recording. Change field security while cursor progress is pending. Compare exact Unicode bytes and real modifier behavior in the original editor.
- [x] <a name="task-012"></a>**[012 · Verified](../../cadence-verification.md#item-012)** · product — With disposable archives, cover unknown fields, duplicate IDs, external edits, failed writes, interrupted deletion and concurrent writers. Compare unsaved and filtered exports to the selected IDs, including original-only matches. Confirm stale save panels refuse to export.
- [x] <a name="task-013"></a>**[013 · Verified](../../cadence-verification.md#item-013)** · product — On a disposable store, deny key access, interrupt maintenance and fail reopening after a committed deletion. Check the paused draft disappears, retry provisions nothing and Privacy removal works with Compose off.

These six source commits follow the published seven. The 13-of-18 desktop result and separate partial TextEdit delivery are still unresolved. No new runtime evidence accompanies these changes.

### Meeting playback, transcript review and recovery

- [x] Publish all seven preceding commits and the checklist through [c7aedc4d](https://github.com/darshshah981/Cadence/commit/c7aedc4d8e41b06be2e4b971adaa6555a95bf90a) to GitHub main.
- [x] `096a6789` — Add elapsed time, five-second jumps and seeking within a cited audio window. Retire the active player on engine configuration changes.
- [x] `1247b08a` — Preserve attributed turns and explicit draft choices across final transcription, speaker merges and restart. Reject mismatched recording results.
- [x] `487ca77d` — Show both transcripts with speaker labels and confirm the chosen version against the reviewed note.
- [x] `8175e56d` — Show recovered file details, recheck file identity and note ownership, then move confirmed unattached recordings to Trash.
- [x] `8a451100` — Skip decoding completed audio during recovery, retain links to unreadable files, avoid inferring speakers from filenames and decline playback for known gaps or truncated recordings.
- [ ] <a name="task-014"></a>**[014 · Implemented but unverified](../../cadence-source-audit.md#item-014)** · product — After authorization, seek across both ends of a citation, replace the playing clip, switch outputs and sleep or wake during playback. Check audible boundaries, stale callbacks, keyboard navigation, VoiceOver and narrow views.
- [x] <a name="task-015"></a>**[015 · Verified](../../cadence-verification.md#item-015)** · product — Interrupt capture and finalization, merge speakers, change the reviewed note before confirming, retry with shifted timestamps and reopen each saved choice. Compare text, labels and summaries against the original records.
- [x] <a name="task-016"></a>**[016 · Verified](../../cadence-verification.md#item-016)** · product — Use disposable files to distinguish a missing directory, denied access, truncated audio and a newly relinked file. Replace the file during confirmation, fail the Trash operation and restore a trashed copy. Check that every still-owned recording survives.

All checkmarks above describe publication or source changes. The 13-of-18 desktop result and partial TextEdit write remain unresolved.

### Compose retry and draft preservation

- [x] Publish the six meeting follow-ups and checklist through [bde9eda0](https://github.com/darshshah981/Cadence/commit/bde9eda0ae8f87e4c0c28692b5124f7dad15e84d) to GitHub main.
- [x] `93c60d3d` and `45242b92` — Preserve bounded provider delays across HTTP and structured error responses. Separate retrying generation from starting another recording. Offer account review when payment or credentials block a request.
- [x] `1988fdba` — Retain the correction instruction after a failed repair attempt. Recheck the presented revision after waiting for authorization and prevent duplicate preparation.
- [x] `f00af445` — Check the full coding draft for repeated or newly introduced first-person completion verbs. This limited check cannot establish whether an action actually happened.
- [x] `37e4af29` — Offer an eligible retry on a retained draft. Preserve revision history after manual editing, voice changes and Undo.
- [x] Trace the [prior refusal](../../../tools/ComposeDocumentMemoryProbe/README.md#development-observation-on-macos-2662-build-25g83) to the second arm of a paired comparison. The tentative pilot’s first response was accepted. The probe explicitly requested the second arm regardless of the first result.
- [x] <a name="task-017"></a>**[017 · Verified](../../cadence-verification.md#item-017)** · product — Once authorized, inspect the two compiled messages, route and outcome for the pilot with its saved fact. Compare first attempt, forced second arm and user-requested repair separately. Check for a tentative Friday pilot without a launch promise. Keep these exposed examples separate from blind material.
- [x] <a name="task-018"></a>**[018 · Verified](../../cadence-verification.md#item-018)** · product — Check seconds, HTTP dates, invalid headers, quota failures and provider refusal. During a delay, dismiss, change accounts, revoke access, use the original words, sleep and wake. Observe zero automatic sends, window reopenings or microphone starts on expiry.
- [x] <a name="task-019"></a>**[019 · Verified](../../cadence-verification.md#item-019)** · product — Reject a correction, interrupt its repair, then retry twice quickly. Compare outgoing bytes, subject, amounts and qualifiers. Confirm the rejected draft stays out of the next request. Check stale review controls after editing, Undo and source exclusion.
- [x] <a name="task-020"></a>**[020 · Verified](../../cadence-verification.md#item-020)** · product — Review coding drafts containing quoted status reports, conditions, new actions after a valid first sentence and repeated verbs with changed objects. Record false positives and missed claims.

The last desktop result remains 13 of 18 with a separate partial TextEdit write. No new runtime evidence accompanies this batch.

### Document memory and confirmation review

- [x] Publish the six Compose follow-ups and checklist through [5d6791d9](https://github.com/darshshah981/Cadence/commit/5d6791d9e501cd2960fa39ea505807dbc6f485c4) on GitHub main.
- [x] `1a1f917b` and `6a27c980` — Keep the replacement-file block on live TextEdit windows, give a replaced editor a fresh identity and limit how long Cadence probes for stale windows.
- [x] `b7f0766a` and `525ed079` — Require the bound editor to be selected inside TextEdit for memory access. Separate unsupported document attributes from timeouts or invalid responses. Decline ambiguous file URLs.
- [x] `6b3e3827` — Limit fact notices to two minutes or the first displayed expiry. Retire notices on sleep or user switching and invalidate document context when the app observes Accessibility withdrawal.
- [x] `c828ad2f` and `9bebdee4` — Tie confirmations to the store deadline. Show the deadline in both reviews. Recheck document access after loading the store and match the active record IDs before document-wide removal.
- [x] <a name="task-021"></a>**[021 · Verified](../../cadence-verification.md#item-021)** · product — On an authorized Mac, use two saved files with the same name. Switch the selected window while a Cadence control has focus. Switch to a search field, replace the editor, then return to the original file. Verify the other document cannot reveal, correct, forget or insert the first document’s facts.
- [x] <a name="task-022"></a>**[022 · Verified](../../cadence-verification.md#item-022)** · product — Replace a file under its original window, fill the 16-window cache and try a seventeenth document. Include minimized windows, tabs, unresponsive Accessibility calls and a TextEdit relaunch. Record lost availability and latency separately from any cross-document access.
- [ ] <a name="task-023"></a>**[023 · Implemented but unverified](../../cadence-source-audit.md#item-023)** · product — Check a fact expiring before confirmation, clock changes, sleep, user switching, permission withdrawal, competing writers and changed facts with an equal count. Inspect the actual store after cancellation and timeouts. Confirm the original draft remains recoverable only within its own lifetime.
- [x] <a name="task-024"></a>**[024 · Verified](../../cadence-verification.md#item-024)** · product — Check deadline legibility, VoiceOver order and Escape in both review surfaces. Dismiss an old notice during a new request and confirm the newer recording continues.

These are source changes. The two-document demonstration, desktop delivery failures and release checks remain open.

### Editor recovery and recording ownership

- [x] Publish the previous eight commits and checklist through [37db6dbb](https://github.com/darshshah981/Cadence/commit/37db6dbb7e49ec3b8e3bf093c02569d4272046c2) to GitHub main.
- [x] Let people compare two to eight exact, possibly overlapping endings in saved or temporary transcript recovery. Require an explicit choice and resolve the cut again before copying (`af9a212f`).
- [x] Stage clipboard items before clearing and check the change counter at handoff. Never retry over a newer owner (`472afc9f`).
- [x] Recheck the live app and pinned field after speech startup. Limit explicit return to the original app instance. Remove forced window and field changes and unused global Undo and demo typing paths (`252ae51e`, `ca383d74`).
- [x] Separate failed field checks from unsupported attributes. Recheck Compose and refinement destinations before microphone start and resample available cursor evidence before further typing and final acknowledgement (`bd66b973`, `ad47867e`).
- [x] <a name="task-025"></a>**[025 · Verified](../../cadence-verification.md#item-025)** · product — After authorization, interrupt model loading with cancellation, permission loss, a secure field, another window, a relaunched host and a timed-out Accessibility reply. Include app-only captures, Cadence review focus and editors with missing ranges. Check microphone and lease cleanup.
- [x] <a name="task-026"></a>**[026 · Verified](../../cadence-verification.md#item-026)** · product — Compare exact recovered text for overlapping words, combining marks, emoji, more than eight matches, expired records and history off. Check keyboard and VoiceOver selection. Change the clipboard during staging and after clearing, including a failed write.
- [x] <a name="task-027"></a>**[027 · Verified](../../cadence-verification.md#item-027)** · product — Repeat the five unresolved desktop cases and partial TextEdit write on a signed Mac. Compare actual text and measure the extra field reads. Keep section 3 open until independent evidence is available.

### Writing accuracy and draft ownership

- [x] Push the seven editor and recovery commits, including the checklist, through [6da93474](https://github.com/darshshah981/Cadence/commit/6da934747842cf08ae6fe419c77e1e35a96f04e4) to GitHub main.
- [x] Compare tentative facts with individual draft clauses. Distinguish possible overstatement from a missing or rephrased detail in both review surfaces (`63011af4`).
- [x] Require direct rename or removal wording with an exact operand. Check whole identifiers and reject additional internal prompt labels absent from the source (`aebc5e1a`, `47e09f95`).
- [x] Update the shared writing principles and remove the duplicate local corrected-day instruction. Keep the saved-fact system prompt separate. No provider or default changed (`47e09f95`).
- [x] Release the coordinator’s baseline for a fully excluded store and clean up failed transfers. Ask before discarding multiple versions and check the full version list at regeneration (`5e69803c`, `1f55d1eb`).
- [x] <a name="task-028"></a>**[028 · Verified](../../cadence-verification.md#item-028)** · product — After authorization, compare the same tentative pilot with the first request, forced retry and actual user repair. Check prompt labels, recipient questions, quoted and negated directions, prefix collisions, case, Unicode and compound edits. Keep the historical refusal open.
- [x] <a name="task-029"></a>**[029 · Verified](../../cadence-verification.md#item-029)** · product — Compare facts about two different events, repeated dates, changed limits, paraphrases and omitted claims. Record misleading or missing warnings as well as review time. Check both review surfaces with keyboard and VoiceOver.
- [x] <a name="task-030"></a>**[030 · Verified](../../cadence-verification.md#item-030)** · product — Exercise mixed-store exclusions through repeated regeneration, retry, failed transfer, Undo, Redo and a changed revision branch. Check payloads, retained versions, expiry and unchanged stored records. Confirm cancelling the inline choice causes no request.

### History recovery, exports and recording controls

- [x] Publish all six writing and draft ownership commits, including the checklist, through [eace5ccb](https://github.com/darshshah981/Cadence/commit/eace5ccb8a7d8f396a83e63483d8e4086dd3a320) on GitHub main.
- [x] Add a results-only History view. Apply it to search, excerpts, detail and export choices. Bind whole-archive exports to the displayed revision (`a9e9f987`).
- [x] Keep transcript and meeting content inside literal Markdown blocks. Select delimiters from the actual text, including embedded code fences (`63cb9a74`).
- [x] Add an Unsaved filter and explicit retry of the current eligible archive. Preserve outside edits and offer export when saving is unavailable (`dc8f035e`).
- [x] Recheck microphone permission after startup. Cancel ending capture on source loss, leaving the review, sleep and user switching. Keep take-specific controls outside scrolling content and expose recording activity in the native menu (`7abadafc`, `a27d010d`, `fa2b7724`).
- [x] <a name="task-031"></a>**[031 · Verified](../../cadence-verification.md#item-031)** · product — After authorization, inspect original-only matches, stale searches, unsaved filters, partial archives, competing writes and delayed readback. Reopen after retry and compare stored entries. Confirm no temporary result reaches search or export.
- [x] <a name="task-032"></a>**[032 · Verified](../../cadence-verification.md#item-032)** · product — Inspect exported Markdown in approved readers with synthetic links, image markup, HTML, multiline titles, nested fences, Unicode and mixed line endings. Check copy, plain-text readability and export latency on long notes.
- [x] <a name="task-033"></a>**[033 · Verified](../../cadence-verification.md#item-033)** · product — Exercise ending startup, permission loss, source expiry, sleep, window changes, scrolling and cancellation from the native menu. Try stale controls after a second take. Compare real audio with the bar, menu, notch and VoiceOver announcements. Keep the existing delivery and release gates open.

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
- [x] <a name="task-034"></a>**[034 · Verified](../../cadence-verification.md#item-034)** · evidence — Verify that a fresh checkout of `main` can recover the work before cleaning up any local worktree.
- [x] <a name="task-035"></a>**[035 · Verified](../../cadence-verification.md#item-035)** · evidence — Review the full change set by feature, especially storage migrations, new defaults, permission boundaries, cancellation, app startup and package scripts.
- [x] <a name="task-036"></a>**[036 · Verified](../../cadence-verification.md#item-036)** · evidence — Map every user-facing capability to its actual status in the app, including default-on, opt-in, experimental, fixture-only and unavailable.
- [x] Reconcile older roadmap claims with current source and observed behavior. The [U1–U18 review](../../compose-current-status.md) identifies missing entry points, superseded observations and unverified claims. Live certification remains open.
- [x] <a name="task-037"></a>**[037 · Verified](../../cadence-verification.md#item-037)** · evidence — Compare an incremental coordinator design with a cancellable session design that assigns one owner to each write. Record the benchmark, decision, migration, failure behavior and rollback.
- [x] <a name="task-038"></a>**[038 · Verified](../../cadence-verification.md#item-038)** · product — Confirm every audio lease, provider request, editor write, clipboard write and history save has a single owner. Reject late completions after cancellation or a new session.
- [x] <a name="task-039"></a>**[039 · Verified](../../cadence-verification.md#item-039)** · evidence — Verify XcodeGen regeneration from `project.yml` leaves no unexpected changes. Confirm new source and tests belong to the right targets.
- [x] <a name="task-040"></a>**[040 · Verified](../../cadence-verification.md#item-040)** · evidence — Build both Debug and optimized Release from the same clean candidate. Check both architectures, investigate warnings, and record toolchain and build settings. [One unsigned arm64 Debug pass](../../cadence-development-evidence.md#single-headless-build) succeeded at `25810531`. Subsequent changes, Release and Intel remain uncompiled in this review.
- [x] <a name="task-041"></a>**[041 · Verified](../../cadence-verification.md#item-041)** · evidence — Run the appropriate regression suites once on the integrated candidate. Confirm the expected cases actually ran. Reserve hosted and UI suites for an isolated session.
- [x] <a name="task-042"></a>**[042 · Verified](../../cadence-verification.md#item-042)** · evidence — Review the integrated changes on `main`, disclose failures and exclusions, and attach sanitized evidence.
- [x] <a name="task-043"></a>**[043 · Verified](../../cadence-verification.md#item-043)** · evidence — Resolve review findings and record the candidate commit. Repeat affected checks once testing is authorized.

## 2 · Prove the two-document workflow — highest product priority

Use a disposable Mac account, a signed build, two folders containing different saved files named Update.txt and synthetic data. Record the running binary, actual permissions, document identities and initial file contents.

- [x] <a name="task-044"></a>**[044 · Verified](../../cadence-verification.md#item-044)** · product — Demonstrate default-off memory, separate consent to retain facts and separate permission to use them in local writing. Confirm declining either works.
- [x] <a name="task-045"></a>**[045 · Verified](../../cadence-verification.md#item-045)** · product — In A, explicitly save “The client is Nila and the pilot is tentative.” Inspect the proposal and confirm it. Verify no write occurs before confirmation.
- [x] <a name="task-046"></a>**[046 · Verified](../../cadence-verification.md#item-046)** · product — Speak “Draft a short update for the client. Thursday, actually Friday. Don’t promise a launch.”
- [x] <a name="task-047"></a>**[047 · Verified](../../cadence-verification.md#item-047)** · product — Compare the real compiled request with memory off and on. Verify only the approved fact was added, with no unrelated material.
- [x] <a name="task-048"></a>**[048 · Verified](../../cadence-verification.md#item-048)** · product — Verify the generated update addresses Nila, ties Friday to the tentative pilot, removes Thursday and makes no launch commitment.
- [x] <a name="task-049"></a>**[049 · Verified](../../cadence-verification.md#item-049)** · product — Show the source fact, document scope, expiry and correction status. Exclude it and verify the next request omits it without deleting it.
- [x] <a name="task-050"></a>**[050 · Verified](../../cadence-verification.md#item-050)** · product — Say “Shorter.” Check meaning, compare versions, undo and confirm the original draft is restored exactly.
- [x] <a name="task-051"></a>**[051 · Verified](../../cadence-verification.md#item-051)** · product — Insert once into A. Independently inspect the full text, location, focus, B’s unchanged contents and absence of a send action.
- [x] <a name="task-052"></a>**[052 · Verified](../../cadence-verification.md#item-052)** · product — Switch to B while A is generating. Confirm neither editor receives an automatic write and B cannot inspect or recover A’s draft.
- [x] <a name="task-053"></a>**[053 · Verified](../../cadence-verification.md#item-053)** · product — Start a fresh request in B. Inspect retrieval and both prompt messages for leaked names, facts, instructions or draft text.
- [x] <a name="task-054"></a>**[054 · Verified](../../cadence-verification.md#item-054)** · product — Return to A before expiry. Recover through the menu and, in a separate run, by voice. Confirm provenance, editability, one successful insertion and no repeated recovery.
- [x] <a name="task-055"></a>**[055 · Verified](../../cadence-verification.md#item-055)** · product — Correct Nila to Neela. Confirm the exact change, quit, relaunch the signed app and show the corrected fact in retrieval and the next real request.
- [x] <a name="task-056"></a>**[056 · Verified](../../cadence-verification.md#item-056)** · product — Forget the fact and its correction history. Reopen and verify both old and new names are absent from retrieval and the next compiled request. Preserve unrelated facts.
- [x] <a name="task-057"></a>**[057 · Verified](../../cadence-verification.md#item-057)** · product — Verify document-wide forgetting separately. Ensure B’s facts survive.
- [x] <a name="task-058"></a>**[058 · Verified](../../cadence-verification.md#item-058)** · product — Check rename, move, Save As, duplicate, replaced file, unsaved file, same title and revoked access. Refuse automatic reuse whenever identity is uncertain.
- [x] <a name="task-059"></a>**[059 · Verified](../../cadence-verification.md#item-059)** · product — Verify expiry and revocation during generation, review, voice refinement, copy and insertion, including sleep, wake and clock changes. Stale answers must stay inaccessible.
- [x] <a name="task-060"></a>**[060 · Verified](../../cadence-verification.md#item-060)** · product — Confirm a paused draft expires at the earlier of two minutes or its first supporting fact’s deadline. Test immediate discard and consent withdrawal.
- [x] <a name="task-061"></a>**[061 · Verified](../../cadence-verification.md#item-061)** · product — Disable memory and disconnect the network. Demonstrate ordinary dictation, local review and an honest fallback when speech weights or a writing model are missing.
- [x] <a name="task-062"></a>**[062 · Verified](../../cadence-verification.md#item-062)** · product — Repeat with a timeout, late response, moved selection and another app changing the clipboard. Keep original words available wherever permitted.

## 3 · Fix real editor delivery — known failures

The original desktop run passed **13 of 18**. The [signed replay](../../cadence-editor-replay.md) passed **18 of 18** with independent readback. A separate TextEdit run checked bounded partial writes and recovery. The larger stability study has its own denominator.

- [x] <a name="task-063"></a>**[063 · Verified](../../cadence-verification.md#item-063)** · evidence — Reconstruct both cases that needed operator intervention. Separate test setup problems from product failures and demonstrate unattended completion.
- [x] <a name="task-064"></a>**[064 · Verified](../../cadence-verification.md#item-064)** · product — Reproduce the wrong-value case and compare intended text with actual editor contents, including whitespace, punctuation and Unicode.
- [x] <a name="task-065"></a>**[065 · Verified](../../cadence-verification.md#item-065)** · product — Reproduce the unexpected foreground-app change. Identify which action took focus and prevent unintended activation.
- [x] <a name="task-066"></a>**[066 · Verified](../../cadence-verification.md#item-066)** · product — Reproduce the changed host identity. Invalidate the old target and prove no speech reaches the replacement.
- [x] <a name="task-067"></a>**[067 · Verified](../../cadence-verification.md#item-067)** · product — Reproduce the separate partial TextEdit write. Establish the first missing character and prove an uncertain write never triggers a blind second paste.
- [x] <a name="task-068"></a>**[068 · Verified](../../cadence-verification.md#item-068)** · evidence — Run the previously failing keyboard-focus suite explicitly. Record activation failures, exclusions and affected app versions.
- [x] For each supported editor document the available insertion methods, field and range evidence, verification method, fallback and unsupported cases.
- [x] <a name="task-069"></a>**[069 · Verified](../../cadence-verification.md#item-069)** · product — Verify same-app field changes, switches between apps, moved caret, replacement selection, lost range and secure fields before and during long writes.
- [x] <a name="task-070"></a>**[070 · Verified](../../cadence-verification.md#item-070)** · product — Verify emoji sequences, combining marks, multiline text, code, non-Latin scripts and editor transformations. Preserve the original transcript on uncertainty.
- [x] <a name="task-071"></a>**[071 · Verified](../../cadence-verification.md#item-071)** · product — Verify clipboard ownership with a sentinel. With no selection, selection-only commands must ignore it. An intervening copy must survive.
- [x] <a name="task-072"></a>**[072 · Verified](../../cadence-verification.md#item-072)** · product — Demonstrate the difference between confirmed, attempted, uncertain and failed delivery. Ensure failure messages give a safe next action.
- [x] <a name="task-073"></a>**[073 · Verified](../../cadence-verification.md#item-073)** · product — Check Copy Last, Copy unsent, manual remainder search and full-copy recovery. Confirm repeated phrases require disambiguation and stale actions cannot affect newer text.
- [x] <a name="task-074"></a>**[074 · Verified](../../cadence-verification.md#item-074)** · product — Verify explicit Return requires the configured phrase, eligible field and confirmed cursor. Quoted text, shortcut expansions, uncertain insertion and stale focus must never send.
- [x] <a name="task-075"></a>**[075 · Verified](../../cadence-verification.md#item-075)** · evidence — Complete the original 18-case matrix with exact readback and independent target checks. Preserve the original failures for comparison.
- [x] <a name="task-076"></a>**[076 · Verified](../../cadence-verification.md#item-076)** · evidence — Run the larger reliability study in section 10 only after these defects are resolved.

## 4 · Capture, responsiveness and offline operation

The [microphone handoff check](../../cadence-development-evidence.md#microphone-handoff-from-dictation-to-compose) covers consecutive Compose starts after voice-processed Dictation on the built-in mic. The full timing trace in 077 remains open.

- [ ] <a name="task-077"></a>**[077 · Partially implemented](../../cadence-source-audit.md#item-077)** · product — Trace physical key-down, shortcut recognition, acknowledgement, microphone readiness, first audio, visible waveform, release, recognition, formatting and verified insertion separately.
- [x] <a name="task-078"></a>**[078 · Verified](../../cadence-verification.md#item-078)** · product — Verify hold, tap, double-press, hands-free, cancel, immediate release and rapid restart. No stuck microphone, lost first word or duplicate finish.
- [x] <a name="task-079"></a>**[079 · Verified](../../cadence-verification.md#item-079)** · product — Confirm the menu bar, floating bar and notch agree on recording state for dictation, Compose, refinement, meetings and recording a missing ending.
- [x] <a name="task-080"></a>**[080 · Verified](../../cadence-verification.md#item-080)** · product — Verify Cancel recording startup during permission checks, target lookup, provider readiness and speech loading on the real app. A stale action must not stop a newer recording.
- [x] <a name="task-081"></a>**[081 · Verified](../../cadence-verification.md#item-081)** · product — Confirm no audio before activation. Keep disk work and UI work off the audio callback. Show real levels promptly, including after an idle-to-recording transition.
- [x] <a name="task-082"></a>**[082 · Verified](../../cadence-verification.md#item-082)** · product — Measure cold model loading, cached startup and missing models, including offline use. Do not silently download or switch to a network provider.
- [x] <a name="task-083"></a>**[083 · Verified](../../cadence-verification.md#item-083)** · product — Compare live prefix stabilization and final-tail recognition with a full final pass. Check first and last words, repeated phrases and late corrections.
- [x] <a name="task-084"></a>**[084 · Verified](../../cadence-verification.md#item-084)** · product — Measure pause reuse in quiet speech, background noise, long pauses and mid-sentence corrections. Keep it opt-in until accuracy and speed both hold.
- [x] <a name="task-085"></a>**[085 · Verified](../../cadence-verification.md#item-085)** · product — Stress bounded queues, slow recognition and audio overflow. Preserve only the continuous portion and clearly label incomplete speech.
- [x] <a name="task-086"></a>**[086 · Verified](../../cadence-verification.md#item-086)** · product — Verify recording a missing ending, reviewing it and appending it once preserves the original and cannot trigger commands.
- [ ] <a name="task-087"></a>**[087 · Implemented but unverified](../../cadence-source-audit.md#item-087)** · product — Check built-in, headset and noisy Bluetooth input, route changes, unplugging, sleep, wake, silence and permission withdrawal.
- [x] <a name="task-088"></a>**[088 · Verified](../../cadence-verification.md#item-088)** · evidence — Measure CPU, memory, energy, storage and microphone contention during meetings, model warm-up and idle periods. Confirm recovery after sustained use.

## 5 · Writing intelligence and choice of model

- [x] <a name="task-089"></a>**[089 · Verified](../../cadence-verification.md#item-089)** · product — Keep one concise set of general writing principles. Restrict path-specific instructions to task, permitted sources, format and safety. Remove redundant rules only with evidence.
- [x] <a name="task-090"></a>**[090 · Verified](../../cadence-verification.md#item-090)** · evidence — Inspect the actual provider, model, prompt, fallback and retry path for each scored request. Distinguish local templates, generated drafts, editing and literal fallback.
- [ ] <a name="task-091"></a>**[091 · Partially implemented](../../cadence-source-audit.md#item-091)** · product — Preserve names, amounts, units, time zones, dates, uncertainty, negation, recipient, approvals and commitments. Keep each qualifier attached to the right event.
- [x] <a name="task-092"></a>**[092 · Verified](../../cadence-verification.md#item-092)** · product — Revisit the unresolved counterfactual refusal and changed retry prompt. Check that an answer can be useful without inventing events or confirmation.
- [x] <a name="task-093"></a>**[093 · Verified](../../cadence-verification.md#item-093)** · product — Recheck counted bullets with and without enough source material, quoted directions, literal code, self-corrections and adversarial instructions inside visible content.
- [x] <a name="task-094"></a>**[094 · Verified](../../cadence-verification.md#item-094)** · product — Confirm “Write the words delete this paragraph” produces literal words. Selected text, meeting content, dictionary changes and shortcuts must not authorize actions.
- [x] <a name="task-095"></a>**[095 · Verified](../../cadence-verification.md#item-095)** · product — Validate the saved-fact prompt separately. Require evidence before folding it into the shared prompt or promoting a new default model.
- [ ] <a name="task-096"></a>**[096 · Partially implemented](../../cadence-source-audit.md#item-096)** · evidence — Compare available Apple, Muse and approved API routes on matched tasks. Keep Llama experimental unless fresh evidence supports adoption. No additional model download is required for completion.
- [x] <a name="task-097"></a>**[097 · Verified](../../cadence-verification.md#item-097)** · product — Verify local-only choices survive offline use, provider failure, retry, replacement, app restart and configuration changes.
- [ ] <a name="task-098"></a>**[098 · Partially implemented](../../cadence-source-audit.md#item-098)** · evidence — Freeze an unseen evaluation set before tuning. Include names, code, long pauses, accents, multilingual switches, noisy speech, revisions, structured email and meeting follow-ups.
- [x] <a name="task-099"></a>**[099 · Verified](../../cadence-verification.md#item-099)** · evidence — Replay known failures using `scripts/replay_scribe_evaluation.sh`. Verify nonzero suite and case counts, hosted `TEST_RUNNER_` variables where applicable, and actual `requests.json` IDs and exact bytes.
- [ ] <a name="task-100"></a>**[100 · Partially implemented](../../cadence-source-audit.md#item-100)** · evidence — Keep original outputs and grades. Have independent reviewers score blind usefulness, meaning, editing burden, refusals, retries and fallbacks. Report exposed regressions separately.

## 6 · Personalization, context and control

- [x] <a name="task-101"></a>**[101 · Verified](../../cadence-verification.md#item-101)** · product — Compare no hints, dictionary alone and permitted field-specific hints. Measure exact spellings, unrelated suggestions, bytes captured and latency.
- [x] <a name="task-102"></a>**[102 · Verified](../../cadence-verification.md#item-102)** · product — Validate global and app-specific vocabulary, corrections from History, explicit selection capture and undo. No unwanted learning across apps.
- [x] <a name="task-103"></a>**[103 · Verified](../../cadence-verification.md#item-103)** · product — Verify turning off spoken shortcuts affects both Dictation and Compose. Keep shortcut templates out of previews until intentionally expanded.
- [x] <a name="task-104"></a>**[104 · Verified](../../cadence-verification.md#item-104)** · product — Check permissions independently for app metadata, selection, neighboring text, document identity, filenames, code identifiers, screenshots and text extracted from images. Collect only what the user enabled.
- [x] <a name="task-105"></a>**[105 · Verified](../../cadence-verification.md#item-105)** · product — Verify capture, extraction, storage and network transfer independently. An empty screenshot field is not evidence of transmission.
- [x] Provide explicit project choice where automatic scope cannot be proved. Do not use window titles, app names or URL fragments as proof of conversation identity. The choice is style-only. Project-wide fact sharing remains unavailable.
- [x] <a name="task-106"></a>**[106 · Verified](../../cadence-verification.md#item-106)** · product — Verify inspection, scope change, selective exclusion, correction, expiry, deletion and withdrawal across session and durable facts. Recheck before dispatch and commit.
- [x] <a name="task-107"></a>**[107 · Verified](../../cadence-verification.md#item-107)** · product — Confirm profile, application and global style precedence in the running app. Check spoken overrides, source notices, removal and Undo.
- [x] <a name="task-108"></a>**[108 · Verified](../../cadence-verification.md#item-108)** · product — Verify raw, formatted, edited and restored versions. Retry only the failed stage. Reject stale version references, partial writes and ambiguous spoken edits.
- [x] <a name="task-109"></a>**[109 · Verified](../../cadence-verification.md#item-109)** · product — Demonstrate an original multi-version workflow such as keeping prior figures while shortening the opening. Show the exact changes and handle ambiguous references without guessing.
- [ ] <a name="task-110"></a>**[110 · Not started](../../cadence-source-audit.md#item-110)** · evidence — Compare the multi-version workflow with manual editing on time, corrections and user trust. Retain it only if it improves the task.
- [x] <a name="task-111"></a>**[111 · Verified](../../cadence-verification.md#item-111)** · product — Check history disabled, temporary expiry, search, copy, export, deletion and restart. Verify that sensitive source text and hidden versions stay out of disallowed storage.

## 7 · Meetings and platform behavior

- [x] <a name="task-112"></a>**[112 · Verified](../../cadence-verification.md#item-112)** · product — Verify separate microphone and system-audio permissions and clear recording indicators. Check meeting detection, calendar entry, manual start, pause, stop and recovery.
- [ ] <a name="task-113"></a>**[113 · Implemented but unverified](../../cadence-source-audit.md#item-113)** · product — Preserve durable raw audio through interruption, crash, restart, disk exhaustion and device changes. Exercise orphan recovery, keep and discard.
- [x] <a name="task-114"></a>**[114 · Verified](../../cadence-verification.md#item-114)** · product — Confirm empty or invalid final transcription preserves live drafts. Replace only the matching recording and preserve simultaneous notes from other meetings.
- [ ] <a name="task-115"></a>**[115 · Partially implemented](../../cadence-source-audit.md#item-115)** · product — Verify timestamps against real multi-speaker audio, overlap, noise and silence. Measure how long it takes a person to locate the cited words.
- [ ] <a name="task-116"></a>**[116 · Implemented but unverified](../../cadence-source-audit.md#item-116)** · product — Check playback, stop, seeking, output-device change, unavailable audio and permission loss in an approved session.
- [x] <a name="task-117"></a>**[117 · Verified](../../cadence-verification.md#item-117)** · product — Verify speaker correction, unresolved decisions, summaries, multi-passage selection, custom introduction, reorder and copy. Every attributed claim must trace to the right meeting and time.
- [x] <a name="task-118"></a>**[118 · Verified](../../cadence-verification.md#item-118)** · product — Confirm ordinary dictation works with meeting storage unavailable. Verify meeting, dictation, microphone check and Compose cannot take each other’s audio sessions.
- [x] <a name="task-119"></a>**[119 · Verified](../../cadence-verification.md#item-119)** · product — Check calendar sign-in, reconnect, disconnection, updates and deep links where supported. Avoid external sends or real meeting joins during testing.
- [x] Publish a platform capability matrix covering local and cloud behavior, app integrations, settings, permissions, offline support and unsupported platforms. Treat competitor-only features as research leads, not automatic shipping obligations.

## 8 · User experience and accessibility

- [x] <a name="task-120"></a>**[120 · Verified](../../cadence-verification.md#item-120)** · product — Walk from first launch and permission onboarding through the hundredth dictation. Include skipped setup, denial, recovery and returning users.
- [x] <a name="task-121"></a>**[121 · Verified](../../cadence-verification.md#item-121)** · evidence — Audit menu bar, movable floating bar, notch, review, history, settings, provider setup, dictionary, shortcuts, onboarding, meetings and calendar views.
- [x] <a name="task-122"></a>**[122 · Verified](../../cadence-verification.md#item-122)** · evidence — Inspect repeated controls, long content, narrow windows, scroll bottoms, empty states, errors, loading, offline, disabled features and recovery.
- [ ] <a name="task-123"></a>**[123 · Partially implemented](../../cadence-source-audit.md#item-123)** · product — Verify every primary action using only the keyboard. Confirm sensible focus order, Escape, safe defaults, reversible edits and no destructive default.
- [ ] <a name="task-124"></a>**[124 · Partially implemented](../../cadence-source-audit.md#item-124)** · product — Check VoiceOver labels, state changes, disclosures, source descriptions, literal summaries, errors and recording status.
- [x] <a name="task-125"></a>**[125 · Verified](../../cadence-verification.md#item-125)** · product — Check 520- and 720-point layouts, larger text, light and dark appearance, contrast, reduced transparency, reduced motion and multiple displays.
- [x] <a name="task-126"></a>**[126 · Verified](../../cadence-verification.md#item-126)** · product — Confirm optional sound cues and visible alternatives. No stealing focus, false listening state, animation delay or obstructive pop-up during ordinary work.
- [x] <a name="task-127"></a>**[127 · Verified](../../cadence-verification.md#item-127)** · evidence — Capture privacy-safe before-and-after examples and a short demonstration of the core workflow, recovery and measurable improvements.

## 9 · Privacy, durability and recovery

- [x] <a name="task-128"></a>**[128 · Verified](../../cadence-verification.md#item-128)** · product — Verify fresh setup makes no provider network requests before affirmative connection. Validate with only the two synthetic messages.
- [x] <a name="task-129"></a>**[129 · Verified](../../cadence-verification.md#item-129)** · product — Confirm failed or cancelled setup leaves no credential or provider configuration. Successful setup creates one app-scoped, non-synchronizing credential.
- [x] <a name="task-130"></a>**[130 · Verified](../../cadence-verification.md#item-130)** · product — Verify credential replacement validates and stages the new value before switching. A failed replacement preserves the working credential.
- [x] <a name="task-131"></a>**[131 · Verified](../../cadence-verification.md#item-131)** · product — Check disable, removal and re-enable. Preserve unrelated providers and user data. Verify redirect refusal and that Authorization is never forwarded.
- [x] <a name="task-132"></a>**[132 · Verified](../../cadence-verification.md#item-132)** · product — Inspect actual outbound payloads for each permitted route. Compare with its allowlist and the setup, settings and privacy disclosures. Verify no hidden cloud fallback.
- [x] <a name="task-133"></a>**[133 · Verified](../../cadence-verification.md#item-133)** · product — Review local encryption, key access, retention, deletion, backup and migration. Test corruption, low disk, interrupted writes and downgrade safety with disposable data.
- [x] <a name="task-134"></a>**[134 · Verified](../../cadence-verification.md#item-134)** · product — Check that transcripts, selections, prompts, responses and identifiers stay out of analytics, logs, caches, crash reports, meeting stores and support exports unless explicitly allowed.
- [x] <a name="task-135"></a>**[135 · Verified](../../cadence-verification.md#item-135)** · evidence — Run `scripts/verify_scribe_privacy_canaries.sh` across test results, logs, settings snapshots, application data snapshots, diagnostics and the evidence bundle. Investigate every match.
- [ ] <a name="task-136"></a>**[136 · Implemented but unverified](../../cadence-source-audit.md#item-136)** · product — Verify permissions after reboot, denial, revocation and OS changes. Reject secure fields and unsupported targets without exposing speech.
- [x] <a name="task-137"></a>**[137 · Verified](../../cadence-verification.md#item-137)** · evidence — Rehearse feature rollback, restoring the prior build and preserving user data. Document any incompatible storage version before enabling it.

## 10 · Quantitative acceptance

These are the mandate’s stretch targets. Record actual measurements and explain misses. The 95th percentile, or p95, is the time within which 95% of trials finish.

- [x] <a name="task-138"></a>**[138 · Verified](../../cadence-verification.md#item-138)** · evidence — Freeze baseline and candidate on the same reference Mac, OS, language, model, build configuration and audio route. Record versions and model sizes.
- [ ] <a name="task-139"></a>**[139 · Partially implemented](../../cadence-source-audit.md#item-139)** · evidence — Use at least 100 paired warm trials per primary timing path. Report cold starts separately, median, p95, sample count, failures, abstentions and confidence limits.
- [ ] <a name="task-140"></a>**[140 · Partially implemented](../../cadence-source-audit.md#item-140)** · evidence — Demonstrate accepted trigger to visible acknowledgement at or below 50 ms p95. Report physical key-down delay separately.
- [x] <a name="task-141"></a>**[141 · Verified](../../cadence-verification.md#item-141)** · evidence — Demonstrate available audio level to displayed response within two frames.
- [x] <a name="task-142"></a>**[142 · Verified](../../cadence-verification.md#item-142)** · evidence — Demonstrate warm release to independently verified insertion at or below 300 ms p95 for 3–10 seconds of speech. Report longer speech separately.
- [ ] <a name="task-143"></a>**[143 · Not started](../../cadence-source-audit.md#item-143)** · evidence — Halve median time to usable text against current Cadence, including review, correction and recovery.
- [ ] <a name="task-144"></a>**[144 · Not started](../../cadence-source-audit.md#item-144)** · evidence — Reduce manual corrections per 1,000 words by at least 80% on matched tasks. Include failed and abandoned tasks.
- [x] <a name="task-145"></a>**[145 · Verified](../../cadence-verification.md#item-145)** · evidence — Obtain at least 999 verified first-attempt successes in 1,000 supported stable-target trials. Report per-app totals and every abstention.
- [x] <a name="task-146"></a>**[146 · Verified](../../cadence-verification.md#item-146)** · evidence — Observe zero wrong-target writes, duplicates, unauthorized disclosures or lost recordings under adversarial conditions. Report the limits of the sample.
- [ ] <a name="task-147"></a>**[147 · Partially implemented](../../cadence-source-audit.md#item-147)** · evidence — Obtain zero critical meaning errors on fresh blind material. Report usefulness and fallback rates independently.
- [x] <a name="task-148"></a>**[148 · Verified](../../cadence-verification.md#item-148)** · evidence — Report peak memory, CPU, energy, storage, network bytes and cost per successful task. Investigate unexplained idle activity.
- [ ] <a name="task-149"></a>**[149 · Partially implemented](../../cadence-source-audit.md#item-149)** · evidence — Compare accessible alternatives only on equivalent permitted tasks. Keep simulations separate from live results. Publish only named, reproducible speed or quality ratios.

### Next experiments after authorization

The [target-by-target plan](../../cadence-candidate-review.md#next-experiment-for-each-target) distinguishes preliminary observations from paired acceptance results. Pair against `1a60cbe4` and identify the exact candidate and environment in each result.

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

- [x] <a name="task-150"></a>**[150 · Verified](../../cadence-verification.md#item-150)** · evidence — Freeze one clean candidate and record the source commit, version, build, architectures, OS versions and disk-image SHA-256. Bind all evidence to that candidate.
- [x] <a name="task-151"></a>**[151 · Verified](../../cadence-verification.md#item-151)** · evidence — Pass `scripts/test_adaptive_scribe_contracts.sh`, full unsigned `xcodebuild test`, signed fixture UI checks, Debug launch verification and meeting system-audio smoke checks in the appropriate environment.
- [ ] <a name="task-152"></a>**[152 · Partially implemented](../../cadence-source-audit.md#item-152)** · evidence — Complete signed app checks on minimum macOS 14 and current stable macOS for every packaged architecture. Verify the actual running binary and permissions.
- [ ] <a name="task-153"></a>**[153 · Not started](../../cadence-source-audit.md#item-153)** · evidence — Validate approved live OpenAI Direct and OpenRouter routes using synthetic material. Record recipient/model policy dates and verify the selected data-retention route.
- [ ] <a name="task-154"></a>**[154 · Not started](../../cadence-source-audit.md#item-154)** · evidence — If DeepSeek remains packaged, run 24 prompts three times. Across all 72 drafts require critical facts and boundaries preserved, zero unsafe or unusable drafts, at least 80% ready unchanged and at least 95% ready with at most a light edit, overall and per environment.
- [ ] <a name="task-155"></a>**[155 · Partially implemented](../../cadence-source-audit.md#item-155)** · evidence — For DeepSeek, obtain at least 99 valid completions in 100 sequential production-shaped requests, median at most 4 seconds and p95 at most 10 seconds. Reject late results after 30 seconds. Verify the 8-second wait indication and ten setup checks finishing or failing safely within 15 seconds.
- [ ] <a name="task-156"></a>**[156 · Partially implemented](../../cadence-source-audit.md#item-156)** · evidence — Verify TextEdit, browser editor, chat composer, code editor, Cursor, Slack and Codex/OpenAI Desktop. Record versions, supported roles and fallback behavior.
- [ ] <a name="task-157"></a>**[157 · Partially implemented](../../cadence-source-audit.md#item-157)** · product — Verify Slack Compose, Respond and Edit in Formal, Neutral and Casual styles, including formatting, fresh focus, copy, retry and discard.
- [ ] <a name="task-158"></a>**[158 · Partially implemented](../../cadence-source-audit.md#item-158)** · product — Certify the signed Claude Desktop Code prompt using a stable non-content accessibility signature. Check the Precise profile only there. Without a reliable signature, default to Other apps and record the gate as failed.
- [ ] <a name="task-159"></a>**[159 · Implemented but unverified](../../cadence-source-audit.md#item-159)** · product — Verify Claude Chat, Cowork, terminal, editor, diff, search, Settings and generic fields stay neutral. Check Terminal, iTerm, Warp, VS Code, JetBrains, Safari, Chrome and other browsers for false matches.
- [x] <a name="task-160"></a>**[160 · Verified](../../cadence-verification.md#item-160)** · evidence — Verify the archived, exported and mounted app identities without modifying the bundle. Check the Developer ID signature, notarization, stapled ticket and Gatekeeper acceptance.
- [ ] <a name="task-161"></a>**[161 · Not started](../../cadence-source-audit.md#item-161)** · evidence — Complete five workdays of real use with at least 40 tasks, including 20 Slack, 20 certified Claude Code and six Respond/Edit actions. Require at least 90% with at most a light edit and zero wrong writes, silent profile switches, lost actionable drafts or privacy incidents.
- [x] <a name="task-162"></a>**[162 · Verified](../../cadence-verification.md#item-162)** · evidence — Retain only aggregate real-use outcomes. Run the recursive privacy scan before attaching evidence. Record PASS, FAIL or NOT RUN for every gate.
- [x] <a name="task-163"></a>**[163 · Verified](../../cadence-verification.md#item-163)** · evidence — Generate the immutable evidence manifest with `scripts/collect_adaptive_scribe_evidence.sh`. Confirm source, app, image and evidence match. A tooling check alone cannot pass a release gate.
- [x] Prepare [draft release notes](../../cadence-candidate-notes.md), minimum OS and permissions, install instructions, feature gates, known issues, rollback and support guidance. Candidate identity, checksum and actual release approval remain open.
- [ ] <a name="task-164"></a>**[164 · Not started](../../cadence-source-audit.md#item-164)** · evidence — Obtain release-owner approval. If distribution is authorized, publish only the verified Release disk image and verify the downloaded artifact.

## 12 · Close the goal

- [x] <a name="task-165"></a>**[165 · Verified](../../cadence-verification.md#item-165)** · evidence — Publish a concise before-and-after demonstration, benchmark instructions, reviewable change summary, supported-feature matrix and outstanding limitations.
- [x] <a name="task-166"></a>**[166 · Verified](../../cadence-verification.md#item-166)** · evidence — Link each original requirement to its implementation, observed result and evidence. Review every unresolved failure and every unrun item.
- [x] <a name="task-167"></a>**[167 · Verified](../../cadence-verification.md#item-167)** · evidence — Distinguish built, installed, verified on a signed Mac, notarized and distributed. Name the tested commit and any different installed version.
- [x] <a name="task-168"></a>**[168 · Verified](../../cadence-verification.md#item-168)** · evidence — Keep incomplete experiments disabled. Document the next experiment for every missed target. Do not claim completion on the strength of isolated source checks.
- [x] <a name="task-169"></a>**[169 · Verified](../../cadence-verification.md#item-169)** · evidence — Record a final product decision and a separate release decision. Keep the goal open where required evidence remains missing.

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
