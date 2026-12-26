# Cadence verification record

## Latest installation and documentation

[Build 723 is installed](cadence-local-followup.md#build-723-on-the-mac) from `a2485535`. The [running executable receipt](evidence/installed-a2485535.json) distinguishes the installed Release from the tested Debug library. Current acceptance counts are in the [169-item ledger](cadence-169-ledger.md). The [previous receipt](evidence/installed-bf63ff9e.json) remains available for build 713.

<a name="item-141"></a>
**141 · Verified on the reference display.** At `a2485535`, [all 100 normal and 100 backlogged warm pulses](cadence-local-followup.md#measured-recording-and-insertion-latency) reached the external 60 Hz display within two measured refresh periods. The maxima were 1.996 and 1.880 periods. The earlier misses remain visible. The [additional 120 Hz run](cadence-local-followup.md#built-in-display-at-120-hz) met that limit on 54 of 100 loaded pulses. Performance at 120 Hz remains open. The stop point is the first qualifying presented frame, independently of when drawing finished.

<a name="item-142"></a>
**142 · Verified on the reference editor.** At `a2485535`, [TextEdit readback](cadence-local-followup.md#measured-recording-and-insertion-latency) matched all 303 deliveries. Ordinary and correction p95 were 256.447 and 256.355 ms across 100 warm trials each. The longer clip was separate at 508.759 ms p95. The two short clips lasted 4.108 and 4.484 seconds. The 14.668-second clip was outside the 300 ms requirement.

<a name="item-165"></a>
**165 · Published on GitHub.** At [`7ebeabf7`](https://github.com/darshshah981/Cadence/tree/7ebeabf7198766795145e002ca95a2ab5b04c4a9), all 16 checked files were retrieved over HTTPS without signing in. Each returned HTTP 200 and matched the bytes in its Git tree. The [receipt](evidence/published-7ebeabf.json) lists every path, size and SHA-256. Open the [four-step walkthrough](cadence-walkthrough.html) from a checkout for synthetic speech, editing, recovery and the recording bar comparison. The [visual check](cadence-local-followup.md#private-demonstration) exercised each screen at four widths. Readers can inspect the [paired measurements](cadence-speech-comparison.md), [reproduction instructions](../tools/ReferenceComparison/README.md), [change summary](cadence-development-evidence.md), [feature matrix](cadence-capabilities.md), [limitations](cadence-candidate-notes.md) and [remaining work](cadence-169-ledger.md). This verifies public documentation. The application distribution decision in item 164 remains separate.

<a name="item-125"></a>
**125 · Passed for the requested interface checks.** The [two-display review](cadence-local-followup.md#two-display-review) used the signed Compose panel on physical 1× and 2× displays, 520 and 720 point widths, light and dark appearances, normal and larger text, and the app’s accessibility overrides. The [measurements](evidence/two-displays-1e789bfb.json) include active sidebar contrast before and after `1e789bfb`, paired opaque and translucent surfaces, and the named live transition checks. The [offscreen gallery](evidence/interface-review-1e789bfb.json) covers 518 frames including scrolled states. The Mac’s global preferences were left alone. This is source verification. Build 713 still contains the earlier active row. Full keyboard and VoiceOver coverage remain separate under 123 and 124.

## Scope

The local pass began on 25 December 2026 with main at `bb54558e`, descended from `7275897f`. All runs used a separate clone and disposable development artifacts. The machine ran macOS 26.6.2 (25G83) on Apple silicon with Xcode 27.3 (27C47) and XcodeGen 2.45.3. Compilation for Intel is separate from running on Intel. An observation below describes the named revision or working change only. The [checklist](research/wispr-flow/CADENCE_COMPLETION_CHECKLIST.md) retains the exact question for each number. The [ledger](cadence-product-ledger.md#review-42) records repairs.

The installed Developer ID release was 1.0 (1), source `aed7e29a`. It remained in place. The development builds and fixture results below make no claim about that release. No message, recording, credential, external model request, public release or user document is a test fixture. Raw test logs and screenshots stay local. An earlier failure is retained even after a successful replay.

## Delivery and focus

<a name="item-068"></a>
**068 · Passed.** All 7 cases in `ScribeNotchKeyboardInteractionTests` ran on the hosted arm64 Debug app with the change in `d587b594`. Initially the test process was inactive and its nonactivating panel could not receive keys. A secondary normal window alone did not fix it. Requesting frontmost status for the test process itself and requiring an active key window before transferring focus did. The explicit run completed in 0.602 seconds with no exclusion or external focus helper. This verifies keyboard handling in the harness. VoiceOver and other applications have separate checks.

<a name="item-075"></a>
**075 · Passed.** The earlier [13 of 18 result](../tools/ComposeHeadless/README.md) remains in the record. On `ce3e7a83`, `tools/ComposeTestHost/integration-cli-run.sh --run` ran all 18 cases in the trusted process with its separate synthetic peer bundle. The independent host read back native, multiline, Unicode, web textarea and contenteditable values. It checked ownership, selection, one copy, refusal of a repeated write, noneditable buttons, a secure field, changed field, different process and bundle, recreated window, cleared capture, partial event and terminated process. There were 18 passes, zero failures and no operator intervention. The two controlled bundle identities do not certify a third-party application.

A separate physical TextEdit run stopped partway through a selected-text replacement. A subsequent readback and selection replacement passed, as did an offline **Words** run with local Base English, no provider call, no automatic post and the same-named sibling unchanged. Keep the original interruption visible when assessing real editors.

## Speech and vocabulary

<a name="item-083"></a>
**083 · Passed for the paired comparison.** The [pause probe](../tools/DictationPauseProbe/README.md) ran `tail`, `repeat-tail`, `detect-tail` and `detect-repeat-tail`, 10 alternating pairs apiece with synthetic speech and cached Base English. In each pair a Thursday request was corrected to Friday. Two arms repeated part of the ending. All 40 split outputs matched their full decoder output byte for byte. First and last words and expected words matched in both paths. The 20 detected-boundary comparisons observed zero changed or unavailable preview prefixes. This does not justify enabling the experimental path by default. The six sets of 100 pause-reuse pairs had zero text mismatches. Silent endings reused 300 of 300 previews, late corrections 0 of 300. Other work ran concurrently, so those timings cannot certify a performance target.

<a name="item-101"></a>
**101 · Comparison completed, decoder hints rejected.** The six calls below use two synthetic recordings, reversed arm order, a fixed postprocessor and a conflicting field hint on the second clip. Times are individual decoder observations in milliseconds. The field authorized only the six bytes of the hint. No unrelated canary entered either output. An empty result is a failure to produce speech, even though it contains no unrelated terms.

| Input | Source bytes read / hint bytes / prompt bytes | First clip ms | Second clip ms | Raw exact | After correction | Unrelated words | Empty |
| --- | --- | ---: | ---: | ---: | ---: | ---: | ---: |
| No prompt | 0 / 0 / 0 | 161.0 | 107.8 | 1/2 | 1/2 | 0 | 0/2 |
| Dictionary | 0 / 0 / 15 | 40.9 | 42.4 | 0/2 | 0/2 | 0 | 2/2 |
| Dictionary plus field | 34 / 6 / 23 | 42.0 | 40.1 | 0/2 | 0/2 | 0 | 2/2 |

The ordinary decoder preserved Friday but missed the first name and compound technical spelling. The postprocessor repaired the technical spelling. The second clip preserved both the name and Thursday. A separate explicit app-scoped alias made both sentences exact and left the unrelated app unchanged. It was chosen after seeing the error. Do not promote either decoder prompt. A future comparison must include names that look similar in the same app and count empty output explicitly.

## Packaging and source provenance

<a name="item-010"></a>
**010 · Passed in a disposable packaging rehearsal.** Six tests, 22 independent temporary repositories, 66.226 seconds. Run `python3 -m unittest -v scripts.tests.test_package_release` on macOS. Each repository had its own HOME, dummy application, fake identity and previous image. Git, the actual packaging and bundle identity scripts, property-list reads, checksum and file operations ran locally. Signing, image creation, Apple submission, ticket and Gatekeeper clients were stand-ins. No profile, production credential, release artifact or Apple service was used.

- Submission exit, Invalid, In Progress, incomplete ID, invalid ID and malformed receipt all halted before stapling. Failure at stapling, ticket validation or Gatekeeper left only a pending image. Skipping submission never created the release filename.
- A dirty start, a mismatched bundle, a changed tracked file, an added file, a changed commit and a late source edit each halted promotion. A new file, directory and dangling symlink survived the destination race. Changing the checked bytes or substituting a symlink also prevented promotion.
- The successful control alone produced the checked, stapled bytes as `Cadence.dmg`. Each rehearsal left the prior image recoverable and removed the temporary OAuth configuration. This establishes the local control flow. A real archive, actual acceptance and independent mounted-image verification are separate gates.

<a name="item-039"></a>
**039 · Passed.** At `9fa81935`, XcodeGen 2.45.3 regenerated a clean checkout without a tracked diff. Parsing the generated project by target and its own Sources build phase gave exact equality to the corresponding on-disk Swift file sets. There were 187 app, 94 unit test and one UI test source files, with no duplicate filenames within each set. The target names were `Cadence`, `CadenceTests` and `CadenceUITests`.

## Editor readback and recovery

<a name="item-064"></a>
<a name="item-066"></a>
<a name="item-067"></a>
<a name="item-070"></a>
**064, 066, 067, 070 · Passed on the named surfaces.** The exact original host files for every old incident could not be recovered. These observations reproduce the failure classes. They do not establish the root cause of every earlier event.

1. Physical TextEdit originally turned repeated spaces into periods. A first change to grouped typing then gave a wrong value in the custom WebKit field, which implements a single-character key handler. The first grouped run also hit an independent host guard on the native field and lost the foreground in the changed-field refusal, leaving 15 of 18 passes. After `9fa81935`, an 18-case run passed unattended. The instrumented repeat also passed all 18. The host compared UTF-8 content digests, UTF-16 length, focused field, empty peers, Return and button counts, then checked again after 150 ms.
2. The final case now kills the owned original, waits for exit, launches the same executable at the same bundle path and requires a different instance ID with equal binary digest. With the new field focused, the original capture was refused before the posting adapter. All replacement fields stayed empty, no action fired and the new process retained focus. The simulated same-PID incarnation check also passed. macOS did not have to reuse a PID.
3. The saved, fixture-matched TextEdit result from 25 December at 13:34 local time contains 16 units of the **replacement**, ending with “revise”. The first missing character is “d” at zero-based offset 16. A distinct matching file from 23 December contains just “SYN”. The incident timestamps alone do not identify the earlier interruption’s cause. `tools/ComposeTextEditSurfaceProbe/run.sh --guarded --allow-desktop-focus` now stops after the first 16 acknowledged replacement units, verifies the precise remainder “d.” and retries the same capture. It is refused before replacement preflight. The interrupted original insert independently leaves “tentative.” unattempted. The editor, sibling and caret confirm no hidden repeat. A normal insert and selection replacement both passed.
4. Exact byte readback passed for decomposed accents, joined emoji with a skin tone, Arabic, Japanese and Devanagari, punctuation, code, newlines and spaces inside and across the 16-unit event boundary. The guarded run also checked foreground and the unchanged same-name sibling. Hosted tests separately retained the entire transcript after a partial write and refused to indicate an exact unsent suffix at an ambiguous boundary.

**027, 063, 065 · Earlier observations, superseded by the [signed replay](#item-027).** For six successful single-line or Unicode controlled cases the production reader saw one pin, one pinned snapshot, six current-focus reads and four capability assessments apiece. The multiline case required two more current-focus reads and two more assessments. These count production reader calls, not underlying AX attributes. The harness requires two consecutive matching focus snapshots before each case and no longer activates an already-frontmost host. The intentional peer switch left the peer frontmost on refusal. An unobserved historical app activation cannot be attributed retrospectively. The original two interventions and a developer-signed repetition are tracked separately.

## Meeting evidence and search

<a name="item-004"></a>
<a name="item-114"></a>
**004, 114 · Passed with synthetic records.** The [15 meeting tests](../CadenceTests/MeetingFollowUpTests.swift) exercised the same single-meeting answer path used by the view. A three-line pilot decision on 12 May 2027 remained conditional on $12.50, with an explicit deferral otherwise. The recap and searches for the date and amount matched the original three lines. The other cost and 2026 date stayed out. Two equivalent speaker labels produced “speaker unconfirmed”. A first fixture wrongly expected timing without an associated recording. The corrected pair proves “timing unavailable” first, then the 00:12–00:17 block after binding the recording.

An equal-time edit changing only the Unicode encoding made the previous answer ineligible. Removing the passage, changing the decision, deleting the note and replacing the live segment each invalidated old evidence. The final result cited 14 May 2027 and $11.25. Empty, whitespace, malformed and unrelated segment batches left live evidence in place. The valid pass replaced only its own recording and preserved the earlier recording and its citation. This is a store and presentation-logic observation. It makes no accuracy claim about a particular speaker or recording.

The [search probe](../tools/MeetingTimingProbe/README.md#long-note-search) used 1,503 lines, 123,105 UTF-8 bytes and nine iterations per operation with the Debug library. All 27 lookups returned exactly one intended source. Median / maximum milliseconds were 51.04 / 55.96 for collecting evidence, 11.99 / 16.86 for subject search, 8.68 / 9.96 for amount, 8.73 / 9.35 for date and 13.84 / 22.75 for formatting Markdown. UI work ran concurrently. Rendering, disk I/O and human time to locate words are excluded.

## Local writing and replay

<a name="item-099"></a>
**099 · Passed.** One explicit hosted export test ran with `TEST_RUNNER_CADENCE_EXPORT_ON_DEVICE_FIXTURES=1` and `TEST_RUNNER_CADENCE_SCRIBE_EVALUATION_DIRECTORY` pointing at a new empty directory. The artifact contained all 24 IDs in corpus order. Independently checking the corpus and the UTF-8 bytes of both messages, their separator and the optional prepared-draft suffix reproduced each request hash. The generator ran locally. All 24 IDs returned. The unedited results were retained separately from the review.

Each `scripts/replay_scribe_evaluation.sh` invocation executed one test in one suite and produced a fresh, hash-bound report. Both replays used the generator bytes corresponding to their inputs and the current live direct-review policy. The first table column identifies a development sample, which remains exposed. Neither sample provides independent quality grades.

| Sample | Requests / results hash prefixes | Generated / prepared | Review-ready | Rejected | Changed by review |
| --- | --- | ---: | ---: | --- | ---: |
| Archived U2 | `f3b0e5dd749560` / `078e3de29f0444` | 12 / 4 | 15 | Missing source for `holdout-ambiguous-this` | 0 |
| Current local sample | `f7afe0accc392e` / `a3496ca5ca70ca` | 17 / 7 | 23 | Missing source for `missing-context` | 1 |

The proposed decline in `no-invention` originally signed itself “Cadence”. The old replay considered it ready. The live review and replay now remove that unrequested assistant closing from a new direct message. A regression test first exposed a CRLF discrepancy, now covered alongside real names, a specifically requested signature, document facts, selected text and a sign-off inside the body. Both replay reports still say semantic quality was not evaluated. Do not relabel a prepared result, a changed draft or a missing-source refusal as model success.

## Saved facts and user-requested repair

<a name="item-017"></a>
<a name="item-048"></a>
<a name="item-095"></a>
**017, 048, 095 · Passed on the exposed pilot.** The opt-in `localPilotComparesPreparedDraftForcedGenerationAndCoordinatorRetry` case ran in 8.661 s on the local Apple model. With one approved fact and one synthetic transcript, the first local route returned its prepared draft. The forced arm sent that draft alone for proofreading. The coordinator received an intentionally wrong first candidate, rejected it, then used its real retry action with a new result binding. The system and user messages for each coordinator call matched its independently compiled arm byte for byte. The rejected text never reached the retry. Both independent model calls returned identical bytes in this run. All three reviewed results addressed Nila, kept the Friday pilot tentative and omitted Thursday and a launch promise. One recording, zero insertions, zero history drafts.

The coordinator used a controlled fact source and a transcript fixture. This isolates the saved-fact prompt and the actual on-device repair path. It does not measure speech recognition, durable storage, independent writing quality, the historical refusal or a physical click. No default or shared prompt changed from this comparison.

## Recovery of the development candidate

<a name="item-034"></a>
**034 · Passed for local main at `26db9399`.** A separate single-branch, no-tags clone with local object sharing disabled recovered 594 tracked files. Its working tree was clean, `git fsck --full --no-dangling` returned success, there was no alternate object store, and both checkouts resolved tree `b828d7058617fa0828080972b38d88e6f8291538`. The clone contained the checklist, ledger, development notes, this verification record and all 46 follow-up commits above `7275897f`. This checks local recovery. It makes no claim that unpushed commits are on GitHub. No existing worktree was removed.

## Universal builds on the reference Mac

<a name="item-040"></a>
**040 · Passed for `26db9399dd80245cd01b9d703957357d65dc9fa0`.** The clean verification clone regenerated without a diff. All 187 app, 94 native-test and one interface-test Swift files appeared exactly once in their intended source phases. The Cadence scheme built Debug with Apple Development signing and optimized Release with signing disabled. Both targeted generic macOS, set `ONLY_ACTIVE_ARCH=NO`, used three build jobs, disabled indexing and automatic package resolution, and embedded the same source revision. The toolchain was Swift 6.4.4 with the project's Swift 5.10 setting. Both Info.plists reported 1.0 (1). The executable slices for both builds and the Debug library were `x86_64` and `arm64`. Strict deep signature verification passed on Debug. The Release identity script matched the source revision, executable and bundle metadata.

Each build emitted one App Intents metadata extraction warning. The app has no AppIntents dependency or intent target. There were no Swift compiler warnings in those builds. Intel runtime, Developer ID export, notarization, installation and distribution remain outside this result.

**First integrated run on `26db9399`.** The signed fixture suite executed all 22 interface tests with zero failures and zero skips in 473.783 s. The settings router exercised five categories at each of 420, 520, 559, 560 and 720 points. Xcode emitted a main-thread warning in the runner after the first element lookup in each test. Each was reported under the corresponding XCTest method. The suite's passing assertions did not establish the requested color scheme. Inspection found a light 720-point panel in the attachment named “dark” and the application-profile image showed provider management instead. Those observations require new assertions and fresh captures. A separate launch of the signed Debug settings fixture produced 141,440 system-audio frames.

The extended native run recorded 1,647 passed, three failed and one skipped in the result bundle. Three synthetic Vision recognition calls hit the ten-second deadline. Re-running all ten Vision checks on the same binary passed in 0.667 s. The cause of the earlier timeout is unresolved. The deadline was left intact. All seven explicitly enabled local writing checks ran. A fresh export matched all 24 ordered case identifiers, corpus digest and individual request digests. All 24 generated or prepared a result. Production review admitted 16 of 17 generated responses and all seven prepared drafts, removed the invented sign-off in `no-invention` and rejected `missing-context`. These are exposed cases without independent quality grades. The fresh clone also passed 52 script tests and eight host-control tests. No live provider, real notarization submission or production credential was used.

## Integrated recheck and signed launch

<a name="item-041"></a>
<a name="item-151"></a>
**041, 151 · Passed for the development checks at `26db9399`.** A second full unsigned host run, using the same seven opt-in evaluations and unchanged timeouts, reported 1,650 passed, zero failures and one skipped in Xcode’s result bundle. All ten Vision cases ran in 0.659 s. Swift Testing’s summary reports 1,647 tests in 119 suites in 78.939 s, including parameterized cases under their parent names. The only skip was the dedicated foreground insertion runner, which requires the separately launched synthetic editor. See 075 for its independent 18-case run. These counts stay separate.

The contract script ran 535 tests across 33 suites and passed its privacy scan. The standalone service runner reported 541 tests across 13 suites. The real Apple pilot is opt-in and skipped in these two deterministic runs. It executed in the full run. The signed UI suite executed all 22 cases as recorded above. For launch verification, a separate observer checked the development signature, embedded revision, newly launched process, exact executable path and a visible layer-zero WindowServer window titled Cadence. It requested termination and verified exit. The signed app’s separate system-audio smoke produced 141,440 frames. All launches used disposable development state. The installed release stayed in place.

The original Vision timeouts remain unexplained. Success on the identical rerun establishes reproducibility of the passing checks once, with no claim about the frequency or cause of slow cold loads. The visual inspection and subsequent source changes require additional checks. These results apply to this revision only.

### Follow-up on appearance and focus

The three selected signed interface checks passed in 63.772 s after the fixture was made to use the requested appearance. The runner now samples a plain region of the rendered window and rejects a light panel labeled dark. Separate light and dark attachments and the bottom of the application profiles pane were inspected. The text-only Close action now uses a padded secondary button. The caption and status contrast check passed for 72 combinations of theme, foreground and background. This covers the tested palette pairs. A complete surface audit, larger type, assistive speech and a second display remain open.

The Debug service host no longer starts the production model, global listeners or speech warmup for an ordinary hosted service suite. The initial empty host exposed a keyboard test precondition. A foreground request was accepted without a key window. The test now presents an ordinary temporary window, verifies activation and transfers focus to the nonactivating panel. All seven keyboard cases passed in 0.715 s. This change is confined to the harness. Synthetic view fixtures skip eager speech model loading. Production startup remains unchanged.

### Spoken punctuation and saved facts

An offline Base English transcription of the synthetic pilot request preserved the intended words but joined clauses with commas. The former parser required periods, so the approved local sentence was bypassed. It also rejected a period after the wake word. The correction grammar now accepts those clause boundaries only for the complete bounded instruction, and the standalone recovery command accepts the observed period. Tests for recognition variants, quotations, additional actions, mismatched roles and conflicting days passed. The separate signed TextEdit voice run recovered the paused draft with two recognized clips and one provider dispatch. The initial update used the prepared local sentence. This result does not grade unconstrained model writing.

## Capability inventory

<a name="item-036"></a>
**036 · Mapped at `bef56fcd`.** The [capability map](cadence-capabilities.md#availability-at-a-glance) groups the detailed feature and editor rows by default availability, opt-in setup, preview gates, Debug fixtures and unavailable routes. The source review traced the parent switches in `CadenceFeatureFlags`, configuration validity, menu and settings entry points, and the separate Debug fixture definitions. `CadenceFeatureFlagTests`, `AdaptiveScribeFeatureGateTests` and `ReleaseFixtureIsolationTests` passed on the integrated native run at `26db9399`. The later Debug entry and appearance changes require a fresh build. This criterion is the inventory. Live editor support and distribution remain separate decisions.

### Shortening an already concise update

Before the change, the signed speech workflow stopped at the revision check. The independent hosted local run also returned the original 40 bytes, with no earlier version to compare and no undo action. The revised logic permits a shorter form only when the current version is the original prepared update and one approved saved fact matches its role, person, subject, date and uncertainty. The second provider input contains the accepted sentence and edit instruction. It supplies no extra fact, rejected draft or original transcript.

All 41 selected policy and coordinator cases passed in 0.218 s. They included a different name, weekday, subject and certainty term, multiple shortening instructions, negative controls, previous/current comparison and byte-exact Undo. The tested successful path uses a locally prepared variation and the usual revision review. It is not evidence of unconstrained model quality. A final assertion checking the provider’s prepared bytes was added for the integrated rerun.

## Document memory and spoken review

<a name="item-044"></a>
<a name="item-045"></a>
<a name="item-046"></a>
<a name="item-047"></a>
**044–047 · Passed with two real saved TextEdit documents and synthetic speech.** The development-signed workflow linked the Debug app’s production services. Each of the three probe processes started with a closed store and no writing authority. One ephemeral key, supplied through a pipe, opened only the new encrypted test directory. No user Keychain item was read or created. Declining activation and declining the initial proposal both left the registry unchanged. Before approval the fact, ID, expiration and confirmation window were checked against the preview. Approval added one record. The separate local-use switch remained off. With it off, neither prompt included the client or budget record. With it on, the writing system message was unchanged and the user message included only the approved client fact. The unrelated budget record and B’s client were excluded.

Samantha rendered the exact pilot request at 16 kHz. With outbound IP connections denied to the probe, the production Base English recognizer returned the expected words, including Thursday, the correction to Friday and the no-launch instruction. Its punctuation varied. The reviewable prepared result retained Nila and the tentative Friday pilot. See [017](#item-017) for a separate forced model call. This verifies synthetic spoken input and the service boundary. The physical microphone and user-specific accuracy require different evidence.

<a name="item-052"></a>
<a name="item-053"></a>
**052–053 · Passed on the development-signed voice run.** The writing provider was already handling A’s request when the observer moved to another saved TextEdit window with the same filename. Both editors still contained only their initial text. The coordinator showed a content-free notice, denied recovery in B, and exposed neither a review source nor copyable text. A fresh workshop request in B retrieved only B’s client fact. The probe inspected both compiled messages and the optional locally prepared result for A’s client, corrected name, unrelated code, pilot, dates, launch instruction and previous draft. None was present. The other document stayed unchanged through the later insertion.

<a name="item-056"></a>
<a name="item-057"></a>
**056–057 · Passed for the isolated encrypted store.** A new process reopened the corrected fact and the unrelated record, retrieved only the new spelling and returned the corrected local result. The exact-forget proposal named a single active record. Its confirmation left the unrelated record and B intact. A third process reopened A, retrieved no old or new client name and compiled a request without either spelling. The hosted `forgetOneFactRemovesOnlyItsCorrectionChainAndRejectsStaleReview` case separately reopened the store and checked that the superseded lineage was empty. Document-wide deletion was then confirmed in A and B’s record was independently retrieved and compiled. The probe’s signing and process restart do not establish an installed-app relaunch or actual Keychain behavior for 055.

<a name="item-060"></a>
**060 · Passed.** The integrated host ran all nine interruption cases of `confirmedDocumentFactReachesOnlyItsOwnLocalProviderRequest`, including recovery refusal at 121 seconds and after local writing consent was withdrawn and restored. The production runtime’s two-minute ceiling was also inspected during the live voice run. `pausedDraftUsesFactDeadlineAndOnlyItsOwnDiscardAction` checked the earlier 30-second supporting fact deadline, refusal of the wrong discard ID, immediate matching discard, and preservation of the record without insertion. The time advance was injected. This did not alter the Mac’s clock or put it to sleep.

<a name="item-049"></a>
<a name="item-050"></a>
**049–050 · Passed in two complementary checks.** The signed speech workflow used generated audio for the initial request and the one-word revision, production offline recognition, the local writing provider and the real document memory runtime. The shorter version addressed Nila and kept the Friday pilot tentative. Both sides of Compare matched the corresponding draft bytes. Undo restored the first version exactly, including its saved source. Regenerating without that source created one new request. Neither prompt nor the prepared output included either spelling of the client name. Reopening the source still found the original record. No text or Return was sent to either editor. The isolated request and policy rerun passed 369 cases in ten suites, including a check that the prepared revision bytes equaled the reviewed version.

The signed 520-point inspector fixture exposed two different source kinds, exact synthetic fact text, the current TextEdit document, expiry and original or corrected status. The test selected one exclusion, requested regeneration, chose Keep my drafts, pressed Escape, and confirmed zero callbacks. Reopening reset the selection. Confirming one exclusion produced exactly one callback with the matching source, version and retained history. The case passed in 20.830 s. The Xcode runner logged display-rectangle warnings during popover clicks. The resulting control and callback assertions passed. This fixture supplies the inspector data and observes the callback. The separate signed workflow checks the production request and persistence effects.

## Build, installation and distribution

<a name="item-167"></a>
**167 · Installed on 2026-12-26.** Developer ID Release 723 from `a2485535` passed the [installed executable checks](cadence-local-followup.md#build-723-on-the-mac). The matching signed Debug library supplied the timing and native checks. This installation did not include notarization or distribution.

**Earlier installation on 26 December 2026.** Developer ID Release 713 at `bf63ff9e` passed the [installed executable checks](cadence-local-followup.md#build-713-on-the-mac). The matching Debug host supplied runtime test evidence. Build 713 has no notarization or distribution claim.

**Earlier build and installation status on 25 December 2026.** Local main at `67c3450bfa13bb41f555e85c36c8f51b31b7f174` generated cleanly. Each of 187 app files, 94 test files and one interface-test file appeared in its intended build phase. The Apple Development Debug build and the unsigned optimized Release contained both Intel and Apple silicon slices. The only build warning in each was skipped App Intents metadata extraction for an app without that framework. Strict verification of the development signature passed. A separate observer matched the launched executable, bundle, source identifier and visible window, then requested exit. The signed development audio fixture produced 141,760 frames.

The extended native result bundle on this revision contained 1,655 passed cases, no failures and one separately gated editor case skipped. The Swift Testing log groups parameterized cases differently and reported 1,652 tests in 119 suites in 81.811 s. All eight explicit local evaluation selectors were checked by name. The new signed inspector check passed independently before this commit. The complete interface rerun has its own result.

The installed and running `/Applications/Cadence.app` remained version 1.0 (1), source `aed7e29a576757da56e97e7d2d62c0b609b964cb`. Its Developer ID signature verified and its running path matched the installed executable. This pass did not install, notarize, staple, publish or distribute the development candidate. No claim is made about an Intel runtime or the installed version’s feature parity.

<a name="item-166"></a>
**166 · Traceability review completed for the numbered cohort.** The [169-item ledger](cadence-169-ledger.md) preserves each ID, the full criterion by link, the original implementation mapping, a current finding and the remaining action for each open item. The [reconciliation script](../scripts/check_cadence_ledger.py) compared every status and proof anchor against the checklist, confirmed the original 115 product and 54 evidence items, and rejected duplicate IDs, a substituted ID, a mismatched source and a missing next step. The link pass checked each local document and named anchor. The ledger is a dated account of what was observed. It does not turn an unresolved incident or unrun study into a pass.

The review retained the original intervention and activation questions in 027, 063 and 065, the latest speech-stage interruption in 051, the historical refusal in 092, rejected hints in 101 and the Visual Recognition timeout history in 041. Hardware, account, blind-grading, sustained-use, distribution and release-owner dependencies have individual next actions. Future changes to a result require a corresponding ledger edit.

## Signed interface and correction continuity


**041, 049, 151, 167 · Signed interface follow-up at `67c3450b`.** Xcode reported 23 passed, zero failed and zero skipped in 500.261 s. The full suite now includes the saved-facts inspector. Its fixture opens the document scope, distinguishes corrected saved facts from session facts, cancels an exclusion and then confirms it on a fresh opening. The interface result covers the signed Debug application. The separate native result on this revision was 1,655 passes with the dedicated editor test skipped. Neither count describes the installed release.

<a name="item-055"></a>
**055 · Passed on clean `1e90db5003516ff6a9209e4e3dc2e8aa8b38e607`.** Run `python3 -B scripts/test_signed_memory_relaunch.py --run` on a development-signing Mac with the packages resolved. The driver checked the Apple Development signature, Debug identity, exact application path, embedded revision and unchanged signature across launches. Each Xcode result contained exactly one named test, one pass, zero failures and zero skips. The two recorded application process IDs were distinct. Both exited, with the first exit observed before relaunch.

In the first Cadence host, the real coordinator proposed “The client is Nila and the pilot is tentative.” and then the exact replacement with “Neela”. Confirmation was explicit both times. Neither operation invoked a writing provider. In the second host the encrypted registry reopened with only the corrected fact in retrieval and a correction indicator. The single production local request contained the correction in the user message, with neither the old spelling nor an extra copy in the system message. The prepared local draft passed the Friday and tentative-pilot checks. Neither host inserted text.

The signed Debug app ran in its isolated service-test mode with simulated speech input, a controlled document observation and a disposable security backend. It used one real temporary file and one encrypted directory across the launches. The separate TextEdit probe supplies live editor observations. This check makes no claim about the user's Keychain, the installed release, interactive quit handling or free-form model quality.

## Editor delivery after interruption

<a name="item-051"></a>
**051 · One approved write in each of two signed TextEdit runs.** The probe linked the Debug product at `1e90db50`. The observer allowed one exact, newline-free payload to reach the real Unicode insertion service and counted every Return request. The menu-handler and recognized-voice sessions each began with two separate, identically named saved files. Switching to B mid-generation caused no write. Back in A, each run recovered the proper fact and text, made a manual edit, and restored the original bytes through Undo without a second provider call. A separate accessibility read checked every byte of A including its original prefix, the collapsed UTF-16 caret after the draft, the active application and focused field, and all of B. Each run finished with one approved write, zero Return requests and no second recovery or repeat insertion. Both sanitized output scans passed.

Reproduce with `CADENCE_PROBE_DEVELOPMENT_SIGNING=1 bash tools/ComposeTextEditSurfaceProbe/run.sh --workflow --allow-desktop-focus` and `--workflow-voice` in a separate invocation. The earlier speech interruption was not reproduced. Another run reached every insertion assertion but lost an accessibility observation while closing a document. No action was taken on an unidentified window. After adding a bounded wait for a fresh owned window list, both runs exited cleanly. The menu route called the coordinator directly, so 054 still needs a visible-menu check.

## Document identity and file access

<a name="item-058"></a>
**058 · Document identity and access, verified at the file and coordinator boundaries.** The initial run reproduced two failed expectations in `readableMetadataAloneCannotAuthorizeAnInaccessibleDocument`. After removing read permission, macOS still returned an inode and the old implementation continued to assign a memory identity. The adapter now requires the saved regular file to be readable on each observation. It checks access without loading document contents. Restoring read access to the same file restored the original identity.

The file tests used a private temporary directory. Rename and move, a new Save As file with identical bytes, a duplicate, an identically named file in another directory and a replacement at the original path all produced distinct identities. Unsaved and unreadable observations produced no identity. The old window refused each conflicting identity. The earlier live TextEdit runs independently covered two same-title documents.

The 16-case coordinator test changed the underlying file during generation while deliberately keeping the same window and navigation tokens. In all seven new transitions the old result was unavailable for review, recovery, copying and insertion. The next real request compilation contained neither the client name nor the pilot in the system message, user message or prepared draft. Simulated Accessibility revocation also denied recovery. Xcode recorded 257 passed, zero failed and three opt-in tests skipped across the document, coordinator, consent and encrypted-store suites. Save As was exercised at the file boundary, without controlling a system dialog. No machine-wide permissions were changed.

<a name="item-054"></a>
**054 · Passed on `a38eb446a95d06494f4810a073fab3851e89524f` in two independent signed TextEdit workflows.** In one run the probe displayed the production SwiftUI submenu through AppKit. It observed tracking, verified the visible deadline and enabled “Review in original document” action, and selected that item through AppKit. Exactly the original, unexpired handle came back. Discard was never activated. TextEdit was still frontmost. The other run used a locally synthesized “Cadence, recover my draft” clip and the real speech recognizer. No menu action selected that draft.

In each run, returning to A restored the original bytes with saved-fact attribution and a fresh action ID. The reviewer made a manual edit, undid it and inserted once. Reusing the old handle returned no draft. A repeated insertion was rejected. Readback checked the complete original and sibling text, the active field, caret, one write and no Return. Both three-process runs exited cleanly and both privacy scans passed. The visible submenu used the same content as the application menu in a development probe. This exercises menu command delivery without clicking the installed app’s status icon. The earlier coordinator-only checks remain recorded.

## Private clipboard ownership

<a name="item-071"></a>
**071 · Passed with a private macOS pasteboard.** The app’s selection reader and pasteboard writer now accept an isolated board for this check. In normal use they resolve the general board only when needed. `privateSystemBoardPreservesInterveningCopiesThroughDictationAndStaging` seeded a named board with text and binary data. Empty and whitespace-only selections performed zero clipboard reads. Only an explicit clipboard capture read the sentinel. An empty write left the original payload untouched.

A second AppKit handle changed ownership during dictation, then again after the native pasteboard item was staged. The production writer applied neither stale update. Both forms of the newer data and the owner’s change count survived. Dictation retained the transcript with a Copy Last instruction. A fresh authorized copy replaced both formats as expected. The private board was released. The first selection named the test file instead of its suite, so two suites ran. Repeating with `DictationCoordinatorTests`, `SelectionCaptureServiceTests` and `PermissionFlowGuidanceTests` confirmed 109 passes, zero failures and zero skips. This is a second handle in the same process. It does not establish atomicity across an operating-system write or use the user's clipboard.

## Offline speech and reviewed endings

<a name="item-061"></a>
<a name="item-082"></a>
<a name="item-086"></a>
**061, 082, 086 · Passed in the signed offline speech probe on `0e5763a1be6973e3f5100a3203e8097e46ed0cfb`.** See [reproduction and setup](../tools/DictationPauseProbe/README.md#offline-dictation-recovery-and-missing-endings). The probe used generated PCM, the installed Base English recognizer, real production coordinators, an empty personal dictionary and no session or saved memory. Only the probe processes were denied outbound IP. Ordinary Dictation and independent readback from a private pasteboard matched every spoken word. Words-only review produced the same words, with zero writer calls. When a controlled writer returned unavailable, the original was available for explicit recovery. Taking that path produced a review without a second provider attempt.

A fresh process denied access to the speech cache rejected preparation after 2.767 ms and refused recording startup. The message named Base English and directed the user to Settings. With installed files, a fresh process prepared in 1,126.355 ms. Calling prepare again took 0.034 ms. In the preceding development run, the first preparation took **35,663.336 ms**. A process sample showed Core ML compiling a program library after a cache miss. Reuse in that run took 0.018 ms and missing-file detection took 3.145 ms. Preserve the slow result. These individual observations do not establish startup percentiles or a regression against a paired baseline.

The ending recorder used a separate generated clip ending with “press enter”. It captured, transcribed and reviewed two takes, appended the first once as ordinary text and rejected replay. A stale discard could not consume the second take. Expired approval returned no text. The original transcript, pasteboard ownership and writer count did not change. No insertion or Return request occurred and the voice lease was released. Three targeted suites also passed 110 native cases, including the expiration, repeated-take and archive checks. Both sanitized probe logs passed the privacy scan. Physical microphone quality, external editor behavior and an actual remote service outage are outside this run.

<a name="item-073"></a>
**073 · Passed across four targeted suites, 131 passes with zero failures or skips.** A private native pasteboard and a second reader checked the floating bar’s recovery choices. Copy unsent returned only the known suffix. Full copy restored both lines. Searching for “Jo” in a transcript containing two matches refused an unqualified or invalid cut. Selecting each valid match gave the exact remaining text, including the emoji sequence.

A new recording can leave the old transcript valid in History. Copy Last now carries the displayed revision through preparation and checks it again immediately before claiming the clipboard. Republishing the same item and replacing it with a new one both invalidated stale actions. After deleting the previous item, its old remainder search could no longer change the clipboard. A change between canonically equivalent strings with different bytes also prevented the write. The exercise used the real menu state, archive, search and AppKit writer on a private pasteboard. It did not operate the user's clipboard or click through an installed build.

## Unsupported coding claims

<a name="item-020"></a>
**020 · Completed a labeled review of 56 synthetic coding requests and drafts.** The [reproducible cases](../CadenceTests/ScribeTests.swift) are in `codingReportsPreserveQuotationAndWhetherAnActionWasPerformed`. A miss means an unsupported completion reached review. A false alarm means a valid prompt or faithful status report was blocked.

| Evaluation | Valid | Unsupported | False alarms | Misses |
| --- | ---: | ---: | ---: | ---: |
| Initial set, before changes | 15 | 21 | 0 | 8 |
| Initial set, first revision | 15 | 21 | 0 | 0 |
| Additional set, first revision | 10 | 10 | 0 | 1 |
| Both exposed sets, final revision | 25 | 31 | 0 | 0 |

The first run let through two truncated quotations, an added status fragment, a first-person claim with an intervening adverb, a passive deployment claim, a test result, a condition beginning with “whether or not” and an invented shipment. The additional set exposed “whether a change was deployed” becoming a statement that it was. The validator now binds the whole quotation once, identifies the speaker or reported outcome, and retains the object, condition and occurrence count. First-person and passive statuses cannot authorize one another. The second run of the two affected native suites recorded 258 passes and three separate opt-in skips. All cases in the table are exposed regression examples. A blind writing-quality assessment is still open.

## Replay of the earlier writing refusal

<a name="item-028"></a>
<a name="item-092"></a>
**028 and 092 · Passed for the specified replay and repair.** The [paired runner](../tools/ComposeDocumentMemoryProbe/README.md#replay-the-refused-pilot) linked one synthetic fixture separately against the archived source that documented the refusal (`b82a80dc`) and the current app (`ec7a3da7`). It used the same local Apple provider, machine, model assets, speech and approved fact for every call. The speech corrected Thursday to Friday and prohibited a launch promise. The only saved fact supplied Nila's name and the tentative pilot. Each arm ran in its own process, forward then reverse, with outbound IP denied. Repeated input digests matched. The final eight receipts passed the privacy scan.

| Source and arm | System / user bytes | Outcome in both orders |
| --- | ---: | --- |
| Historical first | 816 / 648 | Generated a client update saying the pilot was tentatively scheduled for Friday. |
| Historical forced retry | 816 / 629 | Provider returned `requestDeclined` both times, before any draft was reviewed. |
| Current first | 738 / 127 | Prepared “Nila, the pilot is tentative for Friday.” |
| Current forced retry | 172 / 40 | Local generation returned that same sentence each time. |

I read the returned drafts. The current answer addresses Nila, ties Friday to the pilot, retains the uncertainty and makes no launch commitment. The retry received only the prepared text. The historical refusal remains an open observation about that provider request. The reason for the decline and the model asset version used in the original study are unknown. This comparison does not isolate a single prompt change or estimate a general success rate.

**User repair.** In a separate local run an injected wrong answer stopped review, then the real coordinator's Retry action requested a fresh generation under the original request ID with a new result binding. First and retry messages matched the independently compiled requests byte for byte. The forced rewrite and user repair matched, no rejected output leaked, audio started once and nothing was inserted. Six writing and coordinator suites passed 416 checks with one separate signed-relaunch case skipped. They checked prompt-label leakage, retained questions to recipients, compound corrections, negated and quoted instructions and protected Unicode. The literal suite passed 10 more checks, including new paired-name cases for case, longer prefixes, adjoining accented characters and combining marks.

## Late answer during clipboard recovery

<a name="item-062"></a>
**062 · Passed with the original-cursor guard enabled.** The [signed timeout route](../tools/ComposeTextEditSurfaceProbe/README.md#spoken-two-document-workflow) used the checked `ec7a3da7` Debug product, two separate same-named TextEdit documents, generated speech, the cached recognizer and an ephemeral encrypted memory domain. The production local provider prepared a correctly bound tentative Friday answer with the saved fact for A and no fact from B. The probe delayed its return beyond the coordinator's two-second deadline. An explicit choice of the original words detached document memory. Moving the selection from the final caret to the first nine characters then produced `cursorUnverified` before the insertion service was called.

A separate signed helper process changed a UUID-named private AppKit pasteboard after copy preparation. The provider returned the late answer after its task was cancelled. The reviewed words and copy bytes stayed equal to the transcript, the stale write returned `ownershipChanged` and the helper's text and change count survived. Both editors stayed unchanged, the selection stayed in place, audio started once and the delivery observer counted zero insertion and Return attempts. Cancellation invalidated the copy. All three workflow phases and the status-only privacy scan passed. This exercised production review, insertion and write guards without touching the user's general pasteboard.

## Continuous speech under pressure

<a name="item-085"></a>
**085 · Passed with controlled overload and real audio-file readback.** Four hosted suites ran with the queue change. There were 474 passes, zero failures and three unrelated opt-in local writing or relaunch cases skipped.

- **Dictation and Compose.** Stalled recognition on the first 320-sample chunk and continued sending from a separate task for 4,096 chunks in total. The recorder stopped once. Only the in-flight chunk and the next 256 reached recognition, in exact sample order (82,240 samples). The original words were labeled interrupted. A trailing Return phrase stayed literal. No insertion or clipboard write occurred. A new take ignored the old producer. Existing cases also covered manual Stop racing overflow, meter updates during a stalled append, and Compose refusing to dispatch interrupted speech before explicit original-word recovery.
- **Meeting recording.** Held the writer and reached each limit independently, 480,000 pending samples and 1,024 operations. The queue admitted no further work after overflow, rejected a competing interruption, drained the original sequence and marked the gap once. For a malformed chunk between two valid ones, the file and live stream both ended at the first two samples and the metadata reported an incomplete recording. The old error path could still send the failed and later chunks to the live decoder.
- **Live recognition.** Held the decoder until 600 ordered chunks were written. The live stream kept its first 256, reported overflow once and rejected 343 more. The production final reader replayed all 192,000 ordered samples from the 12-second CAF file. The decoder observing that replay was a test double.

The first assertions overlooked Dictation’s normal trailing separator and assumed one file read would fill a 192,000-frame buffer. The first read returned 191,488. The corrected checks assert the separator and inspect every frame after the actual production reader consumes the entire file. These fixtures do not establish recovery after disk exhaustion, a device change or a machine crash.

## Literal speech and shortcut consent

<a name="item-094"></a>
<a name="item-103"></a>
**094 · Passed.** The [offline speech probe](../tools/DictationPauseProbe/README.md#offline-dictation-recovery-and-missing-endings) used generated speech and the installed Base English recognizer with outbound IP denied. “Write the words delete this paragraph” produced the requested three-word suffix in Compose review, byte for byte including the recognizer's punctuation. The full instruction remained available as the original. A matching shortcut, dictionary replacement and custom Return phrase produced zero provider calls, editor attempts or clipboard changes. The two status logs passed the privacy scan.

Hosted cases also used a selected passage containing commands, a saved fact, quoted and manufactured instructions, Unicode and a multiline payload. No memory change, selected-source dispatch or insertion occurred in literal review. Ordinary Dictation preserved the entire spoken sentence and emitted no Return. The rolling meeting service retained the sentence as transcript content with editor commands disabled. The meeting and selection cases used controlled inputs.

**103 · Passed.** The same seven hosted suites recorded 551 passes, zero failures and three separate opt-in writing or relaunch checks skipped. Both coordinators rechecked the preference after capture began. For Compose, an off/on/off sequence let the private expansion reach the request body only on the middle take. The original always remained the trigger text. Dictation checks exercised a saved edit, revocation, re-enabling, full and excerpt captions, and final expansion. The private template was absent from both captions, quoted speech and disabled requests. A dictionary alias could not manufacture a new shortcut or a Return event.

## Verification of the 62-item batch

<a name="item-084"></a>
**084 · Measured with the feature still opt-in.** The [conditions probe](../tools/DictationPauseProbe/README.md#quiet-speech-noise-and-late-corrections) used cached Base English with network egress denied. One warm-up pair per condition preceded five measured pairs in alternating order. Both arms received identical generated audio. All 30 measured pairs and six warm-up pairs produced byte-identical transcripts across settings, with every expected word retained. These are processing medians in ms, measured on this Mac during other development checks. They do not establish shipping latency targets.

| Input | Reused / 5 | Release off | Release on | Total off | Total on |
| --- | ---: | ---: | ---: | ---: | ---: |
| Quiet | 5 | 104.19 | 0.17 | 104.19 | 102.47 |
| Added noise | 5 | 98.28 | 0.48 | 98.28 | 99.13 |
| Four extra seconds of silence | 5 | 106.94 | 4.33 | 106.95 | 103.88 |
| Mid-sentence correction | 0 | 176.12 | 159.79 | 176.13 | 263.85 |
| Correction after long pause | 0 | 157.66 | 167.33 | 157.68 | 279.30 |
| Correction with noise | 0 | 165.36 | 171.36 | 165.37 | 283.32 |

A completed preview shortened release time on unchanged inputs. Corrections consistently needed another decode and raised total processing time. No default was changed. Physical devices and actual environmental noise remain separate checks.

<a name="item-109"></a>
**109 · Passed in the app-hosted coordinator on `ca50eada`.** In [the three-version example](../CadenceTests/ScribeCoordinatorTests.swift), the instruction was “Keep the exact numbers from the last version, use the shorter opening, and show me what changed.” The fixture supplied the first two drafts. The merge used the production local revision and comparison paths, without another provider call or any editor event.

| Part | First draft | Current revision | Result shown in Compare |
| --- | --- | --- | --- |
| Opening | Hello Maya, here is the latest update. | Hi Maya. | Hi Maya. |
| Monthly cap | $1,250.50 | $900 | **$1,250.50** |
| Seats | 12 | 8 | **12** |
| Closing | Thanks. | Please reply. | Please reply. |

The exact reviewed and copyable result was “Hi Maya. The cap is $1,250.50 per month. We need 12 seats. Please reply.” The two comparison columns reconstructed the complete drafts. Undo restored the $900 revision. Requests for “the other version”, an absent prior draft, a discarded numbered branch and a weekly-to-monthly mismatch left the draft unchanged. Separate cases restored a selected amount and preserved reordered sentences. These checks supplied synthetic transcripts to the app coordinator.

### Baseline and release prerequisites

On `ca50eadabad2207c87565cf502e75f7d1d136e1c`, the arm64 native run recorded 1,671 passes, zero failures and two opt-in skips for the controlled editor and signed relaunch. All eight explicit local generation checks ran. The 52 script tests and 8 host tests passed. The development-signed Debug app and library both contained arm64 and x86_64 and passed strict signature and source verification.

**160 and 163 · Blocked for the current candidate.** The available stamped archive, export and read-only mounted image contained the same older `aed7e29a` app. All three app signatures verified with matching code hashes. Gatekeeper classified each as an unnotarized Developer ID app. No stapled tickets were present. The disk image checksum passed, but the image was unsigned and Gatekeeper rejected it. The maintained evidence collector passed its tooling checks, rejected the real image against `ca50eada` at source verification and produced no manifest. The image was detached. No bundle was edited, installed, submitted or distributed.

## Provider consent, timing and cleanup

<a name="item-005"></a>
<a name="item-128"></a>
<a name="item-129"></a>
<a name="item-130"></a>
<a name="item-131"></a>
**005 and 128 · Setup and consent.** The [provider probe](../tools/ProviderVerificationProbe/README.md) ran against the integrated Debug module at `ca50eada`. Startup, visiting all four cloud choices, editing search and dismissing produced zero requests, no selected provider and no saved item. After explicit consent, five Direct attempts each requested `api.openai.com/v1/models` followed by `/v1/responses`. A Router attempt requested `openrouter.ai/api/v1/models/user`, `/api/v1/endpoints/zdr` and `/api/v1/chat/completions`. Exact request checks accepted only “Return only OK.” and “Cadence provider compatibility check.” with the chosen model and expected policy flags. A controlled server independently observed all 13 requests, in order. There was no extra destination or fallback. Only loopback received the synthetic bodies with a fixed test header. No vendor was contacted.

In this run, the five Direct catalogue calls took **17.198 ms total**, the five validations **8.525 ms**, and the three Router phases **1.927, 1.452 and 4.151 ms**. The three key adds took **23.509 ms** together, seven library saves **4.827 ms** and three key deletions **18.290 ms**. These are distinct measurements of the local fixture and Mac persistence. They exclude the paused callback and establish no vendor latency target.

**129–131 · Credential lifetime.** A private, disposable file keychain accepted the app's generic-password queries only with a UUID account, the expected service, device-only accessibility and synchronization disabled. The adapter substituted a fresh namespace and an explicit search list. Both a validation timeout and a success delivered after dismissal left no key or configuration. A first valid connection left exactly one item. Failed replacement preserved the complete prior configuration and original secret. Successful replacement recorded catalogue, validation, key add, library save and old-key deletion in that order. Disable and re-enable preserved both keys. Removing one configuration preserved the other provider and key. Removing the second left no candidates, and deletion of the disposable keychain succeeded. The real HTTP transport refused 301, 302, 303, 307 and 308. The second server received **zero requests**. No personal account or credential was used.

## Startup cleanup and microphone ownership

<a name="item-006"></a>
<a name="item-118"></a>
**006 · Passed with controlled interleavings.** In [the provider manager tests](../CadenceTests/ScribeProviderConnectionManagerTests.swift), an injected Keychain denial and an unreadable library each left the owned and unused candidates untouched. After restoring access, the actual startup reconciler paused during enumeration. Replacement, removal and activation each queued on the shared lock with zero premature saves. On release the unowned item disappeared, each mutation saved once and a second cleanup preserved exactly the credentials still referenced by the reloaded library. A failed library write preserved the working key. Cancelling both the task and setup after a durable replacement, while publication was suspended, preserved the newly committed key and receipt and retired only the old key. The privacy-sensitive denial was injected. [The file-keychain run](#item-129) separately exercised Security.framework.

**118 · Passed with controlled speech and real storage failure.** A regular file blocked both meeting store directories. Note loading and recorder setup failed, and the blocking file stayed intact. [The coordinator test](../CadenceTests/DictationCoordinatorTests.swift) tried each of the four owners against all four contenders, including duplicate acquisition and delayed release of an earlier lease. No blocked contender acquired a lease or opened dictation audio. The same coordinator then captured one take, delivered `First word preserved` with the normal trailing separator, stopped once and released the microphone lease. A first test assertion omitted that expected separator and was corrected to check the exact delivered string. The run covering these checks recorded 122 passes, no failures or skips. Physical input changes remain under 087.

## History, selection and signed restart

<a name="item-012"></a>
<a name="item-031"></a>
<a name="item-097"></a>
<a name="item-111"></a>
**012 and 031 · Passed for the archive, search and save-panel decisions.** Two disposable defaults handles competed for the same archive. [The production commit path](../Cadence/Services/TranscriptHistoryService.swift) rejected a second writer inside the first write, a later conflicting baseline and a non-data replacement. A dropped deletion left the old archive intact. When the write became visible after the readback, retry adopted the exact bytes without writing again. Reopening showed just the intended survivor. Unknown fields, duplicate IDs and a truncated array disabled rewriting. Recovery entries remained available in memory.

The old export guard only checked the in-memory revision. A successful retry can change the unsaved set without changing the words, and a different process can change the stored bytes. The [save panel](../Cadence/App/AppModel.swift) now checks both, plus the current filter and revision, before writing. [The regressions](../CadenceTests/CadenceTests.swift) checked the background search across a new revision, changed filter and changed permission to search originals. No stale result was published. Only the intended result ID appeared for an original-only match. The original stayed out of the results-only file. The Unsaved selection exported its one distinct entry. The check exercises the decision at modal return, without clicking a save panel. The lock coordinates participating Cadence writers. Other programs can still edit defaults.

**097 and 111 · Passed across two signed Debug processes.** The [signed relaunch driver](../scripts/test_signed_memory_relaunch.py) required distinct process IDs, complete exit and the same signed app in both phases. [The product fixture](../CadenceTests/SignedProductRelaunchChecks.swift) used a unique preferences suite, private pasteboard, synthetic provider and credential doubles and the real selection, persistence and copy paths. A cloud replacement completed validation after the local choice changed and could not overwrite it. Disabling the saved cloud configuration did not change the local choice. Both hosts rejected the first local generation, manually retried on the same local route and recorded zero cloud requests. On reopening, the active ID matched. Unavailable local capability refused acquisition.

A draft replaced its old revision and a separate recording was deleted. With History off, temporary words copied at 119 seconds and were refused at 120. The new process found exactly one saved entry, matched its original, copied exact UTF-8 and exported only the final words. The deleted entry, hidden version and temporary text were absent from the saved bytes and export. The native coordinator separately passed contextual insertion, saved-fact draft exclusion and disabling then re-enabling History during a take. The signed development trial used a worktree build. It does not establish release identity.

## Screen capture, retention and cloud requests

<a name="item-105"></a>
<a name="item-132"></a>
**105 · Four separate observations.** The [single-window probe](../tools/ScreenBoundaryProbe/README.md) bound a new fixture to its process ID, launch time, bundle URL, window number and bounds. The production ScreenCaptureKit adapter refused before authorization and after withdrawal. During the grant it returned one **960 × 272** image of that window. Vision read all three synthetic words in order without clipping. The client ran with IP connections denied. It left no screenshot or recognition text file and its defaults were unchanged. An early standalone launch had no OS launch date, so the fixture now uses Launch Services. The capture process also initializes AppKit before contacting the window server.

The consent, capture, compiler and review tests independently refused an unapproved read, a local OCR grant reused for provider transfer, a different destination and revoked or stale work. Four explicit on-device screen generations ran. Separate history tests verified that a contextual insertion and a saved-fact draft did not produce retained transcript entries. [The transport capture](../CadenceTests/ScribeProviderTests.swift) below inspected the actual outgoing requests instead of inferring their contents from an empty screenshot field. The 16-suite result recorded 270 passes, zero failures and zero skips.

**132 · Four cloud routes.** A request compiled from one synthetic spoken update with an app preset was presented separately to DeepSeek, OpenAI Direct, OpenRouter and an Advanced HTTPS endpoint. Each refused a supplied local fact before a request. Each valid path produced one POST to the expected origin and path, exactly the authorization and JSON headers, its own model and only the allowed fields. The two message strings matched the compiler output. OpenAI used `store: false`. OpenRouter required zero data retention with collection denied. The local request ID, bundle identifier and private fact were absent. The provider controller, HTTP and fixed-origin checks covered no fallback on failure and no automatic retransmission.

The setup and Settings disclosures matched the allowed content and exclusions. [Privacy documentation](privacy.md) incorrectly placed every first network request after Connect, despite the separate authenticated catalog search. It now describes discovery, eligibility, validation and optional normalized guidance. The documentation regression and four-route check both passed. Requests were inspected at the production transport handoff with fixture responses. No commercial provider received data.

**018 · Partial verification.** The first header run exposed two malformed delays accepted by the integer parser, `+7` and `-0`. Only unsigned ASCII decimal seconds are now accepted on that path. Seconds, upper and lower bounds, HTTP dates, invalid calendar dates and malformed values passed after the change. The surrounding wait, revocation and wake behavior requires separate evidence.

## Encrypted maintenance and interrupted corrections

<a name="item-013"></a>
<a name="item-019"></a>
**013 · Maintenance and removal.** The app-hosted encrypted store ran 19 document and return scenarios. Three had an interrupted draft and injected access failures or a disabled feature. A denied deletion removed the paused draft and its menu handle, preserved the original record and failed a non-provisioning reopen. Denying the key read after the empty manifest committed surfaced one maintenance failure. With access restored a fresh runtime found no record. Explicit Privacy removal also worked with Compose disabled. No retry provisioned another key, inserted text or sent a second request. The maintenance suite exercised authorization loss between cycles. All fixtures used disposable directories and a controlled key backend.

**019 · Interrupted correction.** A provider returned the rejected Tuesday draft, timed out on repair and suspended the manual retry. A second click made no additional request. The repair and retry used identical UTF-8 inputs and fresh request identities, retained Mira, the final Friday correction and the $650 ceiling, and omitted the rejected proposal. Stale review actions failed after editing and Undo. The companion source-exclusion case invalidated a pending retry without changing the previous draft's attribution.

The native run recorded 237 passes and one opt-in skip. The separate signed relaunch passed from clean source at `04b89205` in two processes, including the 120-second expiry and offline preference checks for 097 and 111.

**018 · Still open.** Deadline expiry wrongly published Retry after account invalidation even though it did not send. Cadence now cancels the timer and requires a current action. Seven delay outcomes passed, including a visible review, dismissal, replacement, revocation, literal recovery, quota and refusal. Only the current review became eligible, and none started a capture or a second request. Lifecycle callbacks ran in process. Actual machine sleep through the deadline is outstanding.

## Meeting choices, audio ownership and literal exports

<a name="item-015"></a>
<a name="item-016"></a>
<a name="item-032"></a>
**015 · Saved transcript choices.** Four app-hosted cases crossed interrupted capture and interrupted finalization with keeping either the live or final transcript. The test saved the interrupted note, reopened it through a new store, merged duplicate speakers in both versions, rejected a stale confirmation and a shifted retry, then accepted a retry at the original boundaries. A later notes edit invalidated the choice. Each saved choice reopened with the expected original turn ID, words, source, name, decision, overview and follow-up. The same decision object now carries the recording and snapshot from the confirmation through the final mutation. The two native suites passed 168 tests with no skips.

**016 · Ownership through Trash.** The optional `tools/MeetingTimingProbe/run.sh --recovery` check created a 1,600-frame CAF from generated samples. It distinguished a missing directory, denied access, an absent recording and a truncated recording. A competing store could not claim a file during the ownership check. An earlier claim invalidated a stale inventory, and a second reference preserved the bytes. An atomic replacement, a hard link and a same-inode rewrite with the same size and restored timestamp all invalidated removal. A directory with write access removed forced a Trash failure with no permanent deletion. Restoring from the exact destination returned by macOS Trash preserved the full bytes and playable frames, and the orphan scan rediscovered the file. No user library or unrelated Trash entry was read.

**032 · Local readers and copy.** `tools/MeetingTimingProbe/run.sh --markdown` parsed meeting, full History, result-only History and inline report fixtures in Foundation and Marked 18.0.11. Links, image syntax, HTML, a multiline title, nested backticks and tildes, mixed CR/LF/CRLF, decomposed accents, ZWJ emoji and multilingual text stayed literal. A named pasteboard round trip and plain UTF-8 files matched byte for byte. Marked additionally checked the long exports and heading and code-block counts. Nine Debug format-and-atomic-write runs on a 209,279-byte input took a median 6.03 ms for meetings and 6.33 ms for History, with maxima of 6.15 and 6.54 ms. These are single-Mac measurements. No HTML was executed or remote URL opened.

## Memory scope and writing preferences

<a name="item-001"></a>
<a name="item-030"></a>
<a name="item-106"></a>
<a name="item-107"></a>
**001 · Deadlines, profiles and focus.** In the encrypted document test a paused draft's clock moved backward an hour, then forward beyond its 120-second lifetime, then back to the original time. The same callbacks used by clock and wake notifications kept the deadline fixed and removed the handle permanently after expiry. In the app-hosted coordinator a changed profile did not retarget Shorter or Undo. With a different target, insertion failed while the original draft remained recoverable. In the signed editor run, the changed field, other process and different application bundle all refused the old capture. The Mac's system time was untouched.

**030 · Mixed facts.** Session and saved records included a duplicate claim with two IDs. One exclusion removed both copies from every later payload. Across five captured requests, retry, a failed transfer, Undo, Redo, a new branch and two more exclusions, no omitted claim or discarded edit returned. A failed transfer kept the text available and refused a stale edit. A separate expiry discarded all revisions and invalidated a pending copy. The actual inspector's signed keyboard and button test selected “Keep my drafts”, dismissed with Escape and observed zero regeneration callbacks. Reopening and explicitly confirming produced exactly one.

**106 · Fact controls.** Two app-hosted runs recorded 320 and 175 passes, with one separately run signed relaunch case skipped. The combined result confirmed 19 required memory checks, including independent document scopes, inspection, correction lineage, expiration, forgetting, permission withdrawal and revalidation before dispatch and between insertion batches. A signed TextEdit workflow used three processes and two identically named documents. Refusing a proposal left storage unchanged, confirming a correction survived reopening, and forgetting in one document preserved the other. Omitting a fact from the next local request preserved its saved record. A second three-process run timed out, moved the selection and observed no insertion events. A separate signed process replaced a disposable pasteboard, and the late response neither overwrote it nor displaced the original words.

**107 · Writing style.** The running coordinator exercised eight requests. An explicit application profile took precedence over app and global choices. An in-flight profile change applied only to the next recording. App tone combined with global brevity, an explicit spoken tone replaced the conflicting tone, and an independently selected project supplied only its own values and notice. Removing project, app and global choices removed their effects in turn. Existing save, reset, stale edit and signed settings disclosure checks complemented the request assertions. The profile and coordinator run recorded 245 passes and the separately exercised relaunch skip.

## TextEdit isolation and vocabulary

<a name="item-021"></a>
<a name="item-022"></a>
<a name="item-102"></a>
**021 · Identically named files.** The signed probe on macOS 26.6.2 and TextEdit 1.20 created two temporary files in separate directories. The second document saw no saved facts, could not prepare a correction or a targeted deletion, and could not recover the first draft. The original capture could not insert after a switch. A real AppKit review button took focus in the probe while TextEdit's selected document changed. The adapter rejected the first binding, recognized the second and recognized the original on return. Find, minimizing, a closed editor and a process relaunch all invalidated access where required. A new capture of the original recovered exactly once. Full insertion and selected-range replacement matched the expected bytes, with no change to the sibling.

**022 · Availability and identity.** In `tools/ComposeTextEditSurfaceProbe/run.sh --windows --allow-desktop-focus`, all 16 occupied bindings had distinct verified file identities. The 17th was refused in 2.87 ms. Closing one window let it acquire a fresh identity. No prior binding was retargeted. Minimizing and restoring, switching merged tabs, replacing a file at its existing path and relaunching TextEdit produced zero cross-document matches. A paused fixture process caused three separate Accessibility operations to refuse in 79.38 ms combined. Availability recovered after resume. The 16 successful capture, evidence and selection checks took a maximum 7.58 ms. These observations cover this Mac and these controlled windows.

**102 · Vocabulary scope.** With the actual TextEdit selection highlighted, the default dictionary reader returned the exact phrase without an app scope. The explicit current-app reader returned that phrase bound to TextEdit. Hosted tests covered selection failure with an unrelated clipboard, correct History match selection, global and app-specific terms, alias preservation, stale Undo, exact destination and destination changes. Other apps received no scoped expansion. The probe never saved a word to the user's dictionary.

## Failure recovery across capture, storage and packaging

<a name="item-002"></a>
**002 · Faults from capture to export.** The 277-case app-hosted run had zero failures or skips. Delayed writers were stopped at both queue limits, the live decoder stalled while the entire saved prefix remained replayable, a failed recording write produced no invented speech, and stopping during engine startup left no recording. The recovery probe separately checked an unreadable truncated CAF. A denied save and export left the previous note and destination intact. Cancellation, a newer unsaved edit and a canonically equivalent but byte-different edit refused export. Restoring write access saved and exported only the latest edit. A replaced pending first save rejected the earlier approval. On reopening, a quarantined owner kept removal disabled and retained its original bytes. History also rejected stale panel revisions and delayed readback, and the mixed-fact branch refused superseded actions.

The separate six-test packaging rehearsal ran against disposable Git checkouts. A changed checkout or mismatched archive stopped promotion, as did failed acceptance or a changed image. It used simulated signing and notarization tools. It establishes failure handling only. The real distribution requirements remain under 160 and 163.

## Pinned editor and microphone startup checks

<a name="item-011"></a>
<a name="item-025"></a>
<a name="item-069"></a>
<a name="item-074"></a>
**011, 069 and 074 · Editor delivery.** A development-signed runner used the production dictation coordinator, system Accessibility reader, event generator and two owned native/WebKit apps. Each of four consecutive runs passed 32 checks. Each observed exactly two unmodified Returns, one on an empty eligible field and one following byte-exact multilingual text with a supplementary-plane emoji. A selected phrase, a button and a hidden range all refused a command. Quotation, negation and an expanded shortcut stayed literal. Changing the command phrase or disabling and restoring it during recording could not rearm the command. The private clipboard retained both its contents and its change count.

In each of six disruptions the editor received nothing before a write, or exactly the initial 16 UTF-16 units when interrupted between batches. These covered another field, a different app, a secure field, a moved caret, a replacement selection and a lost range. No other field changed. A harness interception would fail the run. The hosts report only synthetic fixture hashes, counts and modifier presence. The posting destination was restricted to the test host PID. Earlier runs under build load had dropped a suffix or withheld Return on a busy field. A trace caught the focused-field check failing while the next input was pending. Pinned reads now use the existing 80 ms acknowledgement budget per call. Startup inspection retains the 25 ms timeout. No already-posted batch is replayed.

**025 · Model startup.** The same signed run suspended model startup before capture. It then cancelled, switched apps or fields, entered a secure field, recreated a window, relaunched the identical executable, stalled its Accessibility replies for 550 ms or withdrew each of the three required grants. All ten cases cancelled the decoder, started no capture, released the lease and left the editors empty. Permission changes and the microphone were controlled doubles. The windows, Accessibility responses, event handling, processes and private pasteboard were real.

A regression test initially reproduced capture after each withdrawn grant. The revised dictation, Compose and voice refinement boundaries recheck their required grants after loading. Compose releases its request and provider snapshot on denial. Refinement preserves the last reviewed draft. All 390 cases across DictationCoordinatorTests, ScribeCoordinatorTests, ScribeContextServiceTests and TextInsertionCapabilityTests passed with local optional checks enabled. These include both app-only and range-less captures, Cadence review focus, unrelated foreground apps, secure controls, cancellation and recovery. Reproduce the editor portion with `bash tools/ComposeTestHost/integration-cli-run.sh --dictation`. This does not establish OS permission persistence through reboot or the entire app-menu startup matrix.

## Returning-user verification

<a name="item-120"></a>
**120 · First launch through dictation 100.** In an isolated UUID-scoped suite the signed app moved through Welcome, Privacy and Permissions by keyboard. It skipped setup, terminated, restored the skipped state, resumed at Permissions through Advanced, passed the microphone, dictation, Compose and personalization screens and completed setup. The third launch offered Replay instead of Resume. A separate process then read the same completed setup record, required the final step and rejected any skipped flag.

A controlled microphone denial opened neither audio nor a decoder. After permission recovery the same coordinator completed 100 dictations alternating native editor and single-line targets. Twenty contained multilingual text and emoji. All 100 produced exact text at the intended destination, balanced capture/stop counts, one transcript each and no Return. Ninety-nine obsolete cancellations could not stop the next take. The second signed delivery run independently repeated the 100 successful cycles. This is an app lifecycle and delivery result using synthetic audio, transcript and permission responses. Physical route changes and reboot are separate checks.

The first returning-user check assumed Settings always opened General. It actually preserved Advanced. The runner also cached its empty defaults view while the app had correctly written completion. The corrected interface test verifies the returning UI and the independent delivery process checks the persisted bytes. [Reproduction steps](../tools/ComposeTestHost/README.md#first-launch-through-the-hundredth-dictation).

## Offline speech asset integrity

<a name="item-008"></a>
**008 · Offline model preparation, switching and cancellation.** The previous path parsed a tokenizer to validate it and then asked the dependency to load it again. A change between those reads could reach the dependency’s remote fallback. The engine now supplies the local tokenizer directly and checks both files’ identity, change time and size around parsing. It refuses changed files, including an identical atomic replacement. The adapter uses the model’s actual token IDs. Cadence runs without word timestamps. These checks cover dictation tokenization and token conservation, without claiming word alignment quality.

On an Apple silicon Mac, `verify62_modelboundary2` ran [models.sh](../tools/DictationPauseProbe/models.sh) in a disposable cache with URL loading observed and outbound IP blocked. Empty setup, Base English → Tiny English → Base English, missing tokenizer, malformed JSON, missing configuration and replacement during loading produced **zero automatic requests**. All four cached vocabularies passed parity checks. Explicit install attempted one metadata request to `huggingface.co`, the observer received cancellation and no model was installed. This measures attempted destinations and cancellation, without transferring weights.

A separate tokenizer parse took 458, 473 and 474 ms in the warmed baseline process. First preparations on uncached fixtures took about 37.6 s before and 37.0 s after the change. Fresh processes reusing compiled assets took 1,128 and 828 ms respectively. These are individual observations, not throughput claims. The isolated switching run measured 35,836 / 18,506 / 589 ms. `verify62_newoffline` also passed setup refusal, generated speech, words-only recovery, unavailable writer, explicit literal and ending cases with IP blocked. Its compiled Base preparation took 702 ms and immediate reuse 0.034 ms.

## Privacy checks for compressed Xcode evidence

<a name="item-135"></a>
**135 · Development evidence privacy scan.** A raw search initially passed. Decoding the Xcode result members exposed four diagnostic string tables with twelve total matches, all for the synthetic credential and model query. Each table named one of the concurrently running provider probe binaries. No personal credential was involved. The original interface bundle and the detailed investigation output were quarantined. They remain invalid for distribution. No allowlist or marker suppression was added.

The [scanner](../scripts/verify_scribe_privacy_canaries.sh) now inspects gzip activity logs and Zstandard frames by content, fails on a missing decoder or incomplete stream, and confirms matches per file. The [provider runner](../tools/ProviderVerificationProbe/redirect.py) supplies the same two markers over a private pipe, keeping literals out of the Swift executable. All ten scanner controls passed. The revised command rejected the original bundle and accepted the rebuilt probe binary and all five runtime paths. The rerun still observed thirteen setup requests, five blocked redirects and removal of the private test keychain.

`verify62_cleanwide` covered 123 result directories and a 556-file development evidence folder, including 67,883 compressed members. `verify62_cleanUI` then passed 24 signed interface cases with zero failures or skips. `verify62_isolatedUIscan` inspected 909 compressed members in the new run plus its log and the provider artifacts. `verify62_privacyretake` brought the cumulative inventory to 127 result directories and 612 evidence files, including settings and decoded custom defaults, application data, diagnostics, console and action artifacts where available, result summaries, run logs and package inspection records. It scanned all four additions and the complete folder with all twelve default markers. The one interrupted Xcode result lacks a readable summary. Its raw members were inspected and it contributes no successful test. Items 160 and 163 still need a matching, accepted release.

**159 · Neutrality coverage, still open.** `verify62_catalog` passed 11 checks with no skips. Both production resolvers selected neutral behavior for 160 pairs of bundle identity and synthetic field signature, including names that misleadingly imply a coding environment. The inventory found Terminal, Safari, Chrome and Chrome Beta. It did not find Claude Desktop, iTerm, Warp, VS Code or the requested JetBrains products. The installed identities and simulated fields do not establish real interactions in those applications.

## Live microphone feedback

<a name="item-081"></a>
<a name="item-126"></a>
**081, 126 · Real signal to visible bar and optional sound.** [live-meter.sh](../tools/DictationPauseProbe/live-meter.sh) uses an already-authorized microphone, the production capture stream, coordinator, HUD and sound service. It discards samples in place of recognition, supplies a fixed synthetic result and permits only a private pasteboard. An IP sandbox denies outbound traffic. The real idle interval and a simulated denial produced zero capture starts and zero activation sounds. The native tap normalizes the samples and submits frames to the stream queue. The separate UI consumer receives only the latest live frame. Source inspection found no file or view calls on that callback path. Every observed audio handler was off the main thread and within an active capture.

`verify62_livemeter2` and the rebuilt `verify62_meterlatest` each took four live recordings with 12,792 frames and seven live callbacks per take. Both exercised all four activation and completion sound settings. The system sounds reported playback only for enabled cues, and a real waveform was drawn in every case. Across eight takes, first signal to meter was 0.222–1.277 ms and signal to first Canvas draw was 3.419–16.375 ms. No recording indication preceded capture. The observer saw no key window, sheet, foreground change or editor event. The initial delivery assertion was corrected to allow the dictation formatter’s trailing whitespace. These are observed local timings for the built-in input, not portable latency bounds.

**113 · Crash, interruption and a full volume, with physical device changes still open.** [durability.sh](../tools/MeetingTimingProbe/durability.sh) reopens a generated CAF in a separate process after the writer exits without cleanup. It compares every acknowledged sample, checks a retained file identity and discards only the generated orphan. A separate capacity run operates exclusively on a temporary 32 MiB disk image. The first reader incorrectly assumed an entire requested block was returned in one read. It now continues from the returned frame position. The production transcription reader already did this.

Before the fix the full filesystem returned an error after the recorder had acknowledged 8,208,000 frames. Only 8,181,760 could be reopened, a shortfall of 26,240 frames or 1.64 seconds. The writer now disables Audio Toolbox’s write cache, checks the packet count, refuses further audio after a gap and checks close status. It also refuses to overwrite a file that appeared after inventory. In `verify62_durable6` and `verify62_durablerepeat`, zero bytes were available at failure. All 8,176,000 acknowledged frames matched exactly. A 640-frame portion of the failed final block remained on disk and was excluded from the acknowledged duration. Both interruption and abrupt process exit recovered all 48,000 frames. The images were detached after use. `verify62_audioextra` passed 172 tests with no skips, including competing creation and exact sample-count checks. Actual hardware changes remain unobserved.

## Spoken access and delayed recovery

<a name="item-007"></a>
**007 · Saved provider navigation and paused review.** Signed debug Settings used an isolated Apple Intelligence entry and an offline provider store. With macOS VoiceOver enabled, the caption panel announced Replace, Tab moved to Remove, and the next Tab reached the adaptation checkbox. The second run disabled only the disposable provider. The spoken captions identified both the provider and its use and removal actions. Tab moved between them. Space opened the removal confirmation and Escape kept the saved choice and both controls. VoiceOver was restored to off after each run. The driver read only the VoiceOver caption overlay while this signed fixture was in front. No credential or remote service was used.

`verify62_paused2` passed 225 coordinator checks. Its separate signed-relaunch case was skipped in this unsigned run. In the document-backed scenario, the test cancelled target preparation twice, restored the same idle presentation, then delivered either completion or error. The earlier attempt produced no alert, capture or insertion. The held draft survived both attempts and a separate recording. Old dismissal and discard actions left that recording active. Returning to the original document still recovered the exact draft. In both access-revocation cases, the protected draft became inaccessible as required. Neither late outcome restored the draft or issued an obsolete notice.

**026 · Recovery boundaries before the spoken check.** `verify62_suffixes2` passed all 116 shortcut and dictation tests. Exact UTF-8 comparison covered both overlapping cuts in “ababa”, a decomposed accent, a joined emoji and a CRLF suffix. An eighth match was selectable, while nine or more required a narrower query. A history-off recovery expired between resolution and commit. A private pasteboard owner intervened during staging, after clearing and inside a failed write. Its bytes survived all three races. A successful repeat copied the exact suffix. The first fixture selected the missing-audio repair route, which correctly refused a typing-boundary operation. The corrected fixture uses the editor-check notice.

## Saved decisions, wake and competing edits

**023 and 059 · Still open.** In `verify62_storedeadline` all 57 storage, maintenance and scope tests passed with no skips. The new independent-writer experiment created six isolated encrypted stores. After cancellation, the confirmation deadline, clock rollback, lost Accessibility permission, a second writer’s correction at the same record count, or replacement of the active capture, both late Forget and Save were rejected. Each operation preserved the exact bytes present after the intervening event. A fresh reader saw the original fact in five cases and only the correction in the sixth. The storage backend used a disposable key. No user facts were read.

The initial narrow test filter selected zero cases and was rejected. Running the full coordinator suite (`verify62_wakeBeforeSuite`) reproduced live Save and Forget decisions after the session callback, and stale review text and an active refinement after the wake callback when a record had been replaced. A pending decision now drops its capture and store token when the session leaves. On wake or clock change, a memory-backed result must revalidate its frozen records and authority before remaining available. A valid review survived the same callback. A changed review lost its versions, staged copy and refinement, and sent no additional request. In `verify62_wakeAfterSuite`, 227 tests passed, including all four new parameter cases. The signed relaunch case belongs to its separate runner. These were direct lifecycle callbacks with disposable data. Actual sleep, wake and macOS user switching remain separate checks.

## Keyboard selection of repeated endings

<a name="item-026"></a>
**026 · Exact continuations.** In `verify62_suffixes2`, 116 native tests passed. The preview and delivery checks covered overlapping matches, decomposed accents, an emoji sequence, CRLF, too many choices, expired records and disabled history. A private pasteboard changed owner while staging and after clearing, including a failed write. The newer contents survived. On the signed History detail, ordinary Tab returned to the text field after the first choice on this Mac. The chooser now offers Command plus the visible match number, limited to the eight displayed choices. In `verify62_matchKeys` and `verify62_matchSpeech`, Command-1 exposed the continuation beginning “sends” and Command-2 switched to “checks”. The system VoiceOver caption identified each numbered match, selection and following words. The Copy control was available for each. The desktop pass left the system clipboard untouched and restored VoiceOver to off.

## Live microphone timing and shortcut transitions

<a name="item-078"></a>
**078 · Shortcut transitions.** In `verify62_gestures1` and `verify62_gestures2` the production hotkey handlers received process-local AppKit events with no desktop hotkey registration. An immediate Fn release opened no input. Per run, the built-in microphone started and stopped five times. Hold, Control-Space toggle, double-press hands-free and an immediate restart each completed once. One cancellation produced no output, and its stale Cancel did not stop the new take. All eight completed captures retained “Please” and the expected later words in the local Base English recognition, with 32 live callbacks each. No external editor event was posted.

[Reproduction](../tools/DictationPauseProbe/README.md#shortcuts-with-a-live-input-clock) uses real device timing and generated samples beginning with the first live callback. The process had no outbound IP access and used a private pasteboard. No room audio went to speech recognition. This measures first-word preservation after capture starts and makes no claim about speech before activation or other microphones. `verify62_gestureNative` added 256 passing cases with zero skips, including early release during engine startup, promotion from hold to locked recording, and release of a locked shortcut.

## Save and Forget in both review windows

<a name="item-024"></a>
**024 · Save and Forget deadlines.** A development-signed fixture showed both decisions in a 580 × 580 panel and a 356 × 220 notch. ScreenCaptureKit was restricted to those app windows. Vision read the prompt and the displayed clock digits in all four combinations. The Accessibility tree placed the time before the two choices. VoiceOver initially skipped the newly focused choice in the nonactivating notch. Both views now include the deadline on each action, and the notch follows explicit keyboard focus for these decisions.

With VoiceOver enabled for the synthetic screens, its own caption panel reported the expected action and the exact displayed deadline on all eight controls, in cancel-then-confirm order. Escape dismissed all four decisions. The runner directed focus to each control. Plain Tab did not move between buttons with the Mac's current keyboard navigation settings. This run does not claim Tab traversal. VoiceOver was restored to off after each session.

In the 226 passing coordinator cases, dismiss and discard from an older notice left the second request ID, presentation, live capture and original recovery handle intact. The second take finished and inserted its own words. The retained draft could then be recovered from the original document. The audio and editor in that overlap check were controlled substitutes.

## Disposable calendar connections and intercepted invitations

<a name="item-119"></a>
**119 · Calendar connection and links.** The native run selected CalendarConnectionTests, CadenceTests and MeetingFollowUpTests and reported 175 passes with no skips. A disposable in-memory account used Cadence’s real loopback receiver on 127.0.0.1, including the randomized state and callback path. An intercepted browser opener and an ephemeral URL protocol supplied the authorization, token, calendar list and event responses. No Google account, system keychain, invitation, browser or remote meeting was used.

Initial sign-in, a rejected browser open, reconnect, an updated title, an expired invitation, sign-out and an empty post-disconnect refresh produced the expected states. An identical invitation after reconnect rejected the original control. Replacing credentials while obtaining the calendar list, the first of two calendars, a token refresh or an authorization exchange cancelled the result. The next calendar was never requested and the replacement credentials survived. The file cache reopened only under the owning scope. Button identity stayed out of the stored event.

The production action dispatcher handed the expected Calendar and Meet URLs to a counting interceptor. Join opened a link without preparing or starting capture. Record started a note without opening a link. Join and Record required successful preparation and opening. Invalid links and the failed opener never started recording. This establishes the supported app-side behavior with intercepted services. It does not measure availability or consent behavior on Google’s live servers.

## Fact warning accuracy and keyboard review

<a name="item-029"></a>
**029 · Fact review.** A scored comparison of 22 synthetic fact and draft pairs covered same-day events, repeated and conflicting claims, caps and floors, omitted claims, changed figures and paraphrases. The original run missed two warnings, issued two extra warnings and gave one misleading reason. It treated a budget review as a product review and missed the reversal of a firm $400 limit. The revised matcher keeps subject qualifiers and checks explicit bounds even on firm claims. It is advisory and never authorizes a rewrite or a send.

On the same pairs, the revised policy missed zero required warnings, gave no misleading reasons and issued one extra caution on “rehearsal” versus “practice run.” The expected explanation for the firm limit was refined to the new limit-specific message while keeping the same requirement to warn. These are repeated development cases, not an independent accuracy estimate. Local total evaluation time was 20,635 µs before and 19,064 µs after. Xcode reported 264 passing tests and three opt-in skips across the two suites. The new regression test ran.

The keyboard run exposed a stale shortcut that kept selecting the first warning. Return now computes the next position when pressed. A signed panel and notch both advanced 1 → 3 → 1, skipped the unflagged fact and returned to review on Escape. One automated cycle including opening and waits took 5.024 s in the panel and 24.838 s in the notch. The notch took 19.476 s to expose the list in that run. In a separate VoiceOver run the inspector was opened by its Accessibility action, then Return selected facts 1 and 3. The actual VoiceOver captions gave the subject warning and the limit warning in order in both views. Opening through Escape took 5.800 s and 5.831 s respectively, including automation waits and caption capture. These timings describe the runner, not a human reading speed. VoiceOver returned to off.

## Unpinned native fields and repeated meeting decisions

<a name="item-003"></a>
**003 · Delivered text, repeated statements and meeting actions.** The development-signed dictation runner passed 34 cases with real native and WebKit windows, the system Accessibility reader, production coordinator and keyboard delivery. The native multiline editor intentionally withheld its window relationship while remaining editable. The system reader confirmed that the field could not be pinned. Both when the window stayed missing and when it reappeared during capture, the editor received the exact multilingual words and no Return. The pinned single-line field received one Return after exact Unicode text and one for the separate command-only case. The hosts checked every sibling, the alternate app, modifiers and the private pasteboard. No text or Return went to another control. Audio and transcription were controlled.

The meeting regression saved and decoded three identical statements at 00:05–00:07, 00:17–00:19 and 01:01–01:03. The reopened citations retained Ari, Jin and Ari in order. The same native pass exercised [calendar cancellation and intercepted actions](#item-119) across replacement, including identical invitations. Join never started capture and Record never opened a meeting. Reproduce the editor run with `bash tools/ComposeTestHost/integration-cli-run.sh --dictation` on an authorized Mac. The implementation checks are independent of broad third-party editor coverage.

## Speaker output and withdrawal of file access

**014 and 116 · Further evidence needed.** The original player continued to own an open recording after read permission was revoked, the path was deleted, the file was replaced or its bytes were changed. The new regression recorded eight failures before the repair. The player now observes the exact open file and checks identity again on seek. Losing the file stops playback. An inactive session explicitly stops the clip and cannot resume it on its own. The view distinguishes output changes, source access and session suspension.

The revised native run passed 21 tests in three suites including real disposable file changes, exact single-frame end seeks, suspension, replacement and obsolete callbacks. The opt-in [speaker probe](../tools/MeetingTimingProbe/README.md#playing-only-the-cited-portion) passed twice on the built-in output. Each time the player's mixer produced the selected 450 Hz passage and part of the 650 Hz passage after seeking, with 960 and 580 ms of active 20 ms analysis windows and zero windows dominated by an adjacent tone. Crossing the end stopped playback. An old engine notification had no effect on a new clip. Revoking read access stopped output and deleted or unreadable audio would not reopen. No user audio was read and no system volume or routing was changed.

The configuration-change notice was deliberately injected, not a hardware switch. The mixer observes rendered frames, not a listener's perception. Keep the separate output-device check open. Physical sleep and narrow keyboard and spoken controls also need direct evidence for 014.

## Speech setup, refinement and native menu cancellation

<a name="item-009"></a>
<a name="item-080"></a>
**009 · Restored speech choices.** Four disposable defaults suites began without migration flags. They exercised a missing model, an unknown future model, Medium English and Large V3. Loading, editing a different preference and reopening preserved the stored choice, preview preference, command phrase and exact bytes of a dictionary with combining marks, emoji and Japanese. The three-suite run passed 267 tests.

In isolated directories containing only Tiny English, the production installer downloaded the Base English meeting model and tokenizer. Both engines were ready at the end. A fresh process with outbound IP denied reopened both locally. The installed app's cache and the user's default model were left alone. In the signed app, four Returns advanced a fresh onboarding session to Speak anywhere. VoiceOver announced Tiny English and its size. In separate Settings, two download rows were present and VoiceOver named Meetings, Base English and its size. For each row, Space started preparation and Space on the spoken Cancel action stopped the download. The complete install was tested separately from those cancellation checks.

The same signed app created a review using a fixed in-memory transcript and a mock writing provider. With directed focus, VoiceOver named Refine, Stop and refine, Undo and Redo. Space on each control began a revision, exposed the revised history, restored the prior version and reapplied the change. The available history action changed after each step. VoiceOver returned to off after each screen. These control checks do not measure recognition quality or a live provider.

**080 · Cancel recording startup.** In the development-signed app, the native macOS menu was opened while four isolated dependencies were suspended at their actual call sites. A permission request, editor preparation, writing provider resolution and speech engine startup each exposed Cancel recording startup with zero audio starts. The ordinary menu command cancelled all four tasks. Record words only returned after each. A fresh take showed Recording Compose on the status item and menu. Replaying the old, request-bound Cancel action left the new take active. Stop and review ended it once and produced a review with Refine enabled. The runner used the app's own menu, startup task, coordinator and controls. Waiting services, speech and audio in this run were controlled doubles. No document, system permission or account was changed.

## Session cleanup and withdrawal of microphone access

**014, 018, 023, 033, 059 and 087 · Rehearsal.** The desktop notification subscriber previously deferred retirement to a later turn of the main loop. It now clears state during notification delivery. The new end-of-dictation checks first failed five assertions in two branches. Removing the microphone grant during capture still allowed transcription. Withdrawing it during processing still allowed the decoded words to be appended. Cadence now checks at stop and on both sides of decoding, and discards an active take on a permission change.

All 332 tests across four suites passed in `verify62_sessionGroup`. The dedicated rehearsal in `verify62_frozenRehearse` also passed. A real engine advanced through a silent citation on built-in output and stopped on suspension. The open retry became eligible once. A dismissed review stayed closed. Neither case sent a second request or started another capture. One paused draft reopened in its original synthetic document via the menu. The other expired following a private clock advance. A pending confirmation, a late provider response, a staged copy, a voice revision and an insertion suspended at preflight could no longer expose their results.

The separate microphone rehearsal received 7,944 built-in frames in each of two manually initiated takes and passed zero samples to speech processing. An old cancellation could not stop the second take. These runs used private notifications and controlled permission inputs. They do not establish an actual machine sleep, user switch, OS permission change, second output or external microphone.

## One attended sleep and wake

<a name="item-018"></a>
<a name="item-059"></a>
**018 · Verified.** The attended run `verify62_physicalSleep2` received the Mac’s will-sleep and did-wake events 137 seconds apart. The 12-second delay was still active at sleep. Only the open review received one availability callback. The dismissed review received none. Neither changed state, started a second microphone session or called its provider again. The separate seven-outcome check covers account replacement, revocation, literal recovery, quota and refusal, alongside the earlier header checks. The panel and notch also ignored a late enablement after dismissal.

**059 · Verified.** The same physical run crossed the fact deadline while a response was pending, a version was staged for copy, an insertion was waiting at final preflight and a voice revision was open. The late response exposed no version. Copy ownership ended. Preflight threw before posting, and the revision retained neither a visible draft nor an active capture. Separate checks changed grants and facts before and between batches, after posting and during review, and moved a private clock. No personal document was opened. Providers, editor and grant changes were controlled dependencies.

**Scope of the result.** The combined physical test was red. Its only recorded failure came *after* these assertions, when a different check expected the paused draft to outlast its original two-minute lifetime. We retained the failed result. The harness now evaluates that original deadline independently and tries recovery on either side of it. The 238 checks in `verify62_retryGrant` passed, including the deadline cases, stale retry controls on both surfaces and revocation during delivery. This follow-up used private notifications. No second sleep was requested.

**014, 023, 033 and 087 · Open.** The built-in speaker engine was playing a silent citation and retired it on suspension. Pending Save lost its authority. The separate microphone process stopped its first take after 9,560 frames, did not restart automatically and received 7,944 frames on an explicit second start. Its old Cancel was inert and zero room samples entered speech processing. No actual second audio device, account switch or shorter physical wake was exercised. The signed app's system prompt was approved separately. Its own menu reported the microphone grant twice.

## Recording a missing ending with the signed app

<a name="item-033"></a>
**033 · Verified.** The signed Debug build used a disposable history and the built-in microphone. The speech double received only zeros. No editor or writing provider was attached. In `verify62_endingMenu5`, cancelling a stalled preparation from the native menu opened no input. After a live cancellation, replaying both of that take’s controls left take two running. The new Stop reached review, with two starts and two stops. The status item, menu, bar and notch agreed during both takes and cleared on stop.

The first two VoiceOver attempts exposed a real failure. A passive panel surfaced as a dialog and the active ending disappeared. The notch can now take keyboard focus only while interactive. Passive panels identify as floating windows. With VoiceOver running, `verify62_endingVoice3` observed the actual captions for Record ending, Recording ending, the Stop control and Recording stopped. Both panels were present and the captured ending reached review. The keyboard-only repeat `verify62_endingVoiceKeys` reached the same review with all four spoken checks. VoiceOver was restored to off.

In `verify62_endingScroll3` a 55-line copy moved from the top to the bottom and back (measured scroll values 0, 1, 0). Both fixed controls stayed enabled at their original screen coordinates. Withdrawing the app’s grant through its isolated permission input stopped the first take at 142,388 frames. Changing the real foreground window stopped the next at 55,904. Neither produced an ending for append, and the edited copy remained. The actual macOS grant was left alone.

The first lifetime attempts lost an Accessibility action or the active review. They did not establish expiry. In `verify62_endingLifetime4`, the signed app kept the temporary result on its real two-minute clock. The live menu showed one open take at 96.9 seconds. By the next completed expiry observation at 122.7 seconds the temporary editor and pinned buttons were gone. Both retired Accessibility handles returned invalid element (−25202). The menu reported one start, one stop and 439,974 input frames. The saved original was unchanged and no append control appeared. This is an end-state check, not a measurement of callback latency.

The attended sleep run also started a real ending recorder with a deterministic input double. It was idle on wake with a single start, alongside the independently observed built-in capture stop. The later draft-lifetime assertion failed as documented above. The separate `verify62_indNative2` run passed 222 tests in 11 suites, including permission loss during decode, expiry, stale controls, input selection and the display timing rules. No delivery or release gate is inferred from these checks.

**079 · Open.** In `verify62_indicatorsLive1` the three live built-in microphone takes (dictation, Compose and revision) agreed across the status item and its menu, the floating bar and the notch. Each ended without a recording label. The ending results above cover a fourth mode. The meeting segment and pause checks remain separate.

## Meeting inputs, indicators and recovery without a note

<a name="item-079"></a>
<a name="item-112"></a>
**079 · Verified.** The first mixed-input run exposed a stale accessibility label. Two successive reads in `verify62_combinedBefore1` found the notch and status menu reporting both inputs while the floating bar still said microphone. The inputs had changed without a geometry change. The accessibility modifier now receives the active inputs as values. The visible bar also names the selected inputs. In `verify62_mHomeSystem1`, the native status item, its open menu and both floating windows agreed on system audio alone, then on microphone plus system audio. Earlier signed runs covered microphone alone, dictation, Compose, revision and two ending takes. The labels cleared after Stop, pause and withdrawal.

**112 · Verified.** The signed development app used the real built-in microphone, real ScreenCaptureKit system audio and a generated silent playback source. Both macOS grants were present. The diagnostic adapters discarded captured samples and passed only equal-length zero buffers to the actual recorder. Grant denial and withdrawal were injected at the app boundary. Calendar used disposable events, a local account double and a transport that rejects networking. No meeting link, notification or external account was used.

- `verify62_meetingPerm1` denied microphone alone, system audio alone and combined capture with system audio missing. Neither device opened in any denied case. Manual microphone capture worked with system audio denied. The native menu paused the first segment and resumed into the same note. Withdrawing microphone permission stopped capture. Restoring permission left it stopped. Both saved segments were final, with 70,318 and 65,470 frames.
- `verify62_mHomeSystem1` detected an upcoming event without starting capture. The real Home button identified the system audio source. It worked with microphone permission denied. Stop finalized 138,880 frames. A second Calendar recording used both sources. Removing system permission stopped both. Restoring it left both off. The combined file contained 688,916 frames, exactly the 347,156 microphone frames plus 341,760 system frames. Both files were final, with no write gap. All four files across these runs contained only silent payload bytes. The fixed speech output cannot establish recognition quality.
- The input grants are refreshed after speech preparation and system audio startup. `verify62_mUpdatedNative` passed 60 tests in seven suites, including the three source combinations, history readback and Calendar handoff. Actual system-wide revocation, reboot and upgrade remain with 087 and 136.

**113 · Open for a physical route change.** The signed recovery check began with one generated 16,000-frame CAF and **zero notes**. Before this change recovery required a note to open. Home now links to recovery in All Notes. In `verify62_meetingKeep1`, Keep left the file unchanged. The kept count survived relaunch. In `verify62_recoveryDiscard3`, cancelling a confirmation for that exact filename left every byte intact. A second confirmed move removed the row and original path. The generated file in Trash had the original inode and length of 68,096 bytes. macOS refused a separate restoration request from the runner and Finder. The sample remains in Trash. The earlier same-process recovery probe verified restoration independently. No personal recording was used.

## Meeting writer and meter isolation

**113 · Still open.** The ordered writer used to wait for a main-thread meter update after every successful buffer. The queue now keeps one progress record with the total number of frames written, the highest new level and any unreported live-decoder overflow. The active session samples it every 67 ms and drains the final update on stop. Saving does not wait for a redraw. A disk failure still stops the capture.

The native run `verify62_meetingProgress1` passed 218 tests in eight suites, including seven required cases. In the stalled-decoder case all 192,000 frames from 600 buffers were saved. The decoder got the first 256 buffers, reported one overflow and skipped the remaining 343. A failed write added no frames to progress or live delivery. In `verify62_mixAfterPerf1` the signed Debug app received 134,308 built-in microphone frames and 127,680 system frames. Both adapters substituted silence before saving. The finalized file had exactly 261,988 frames and 1,047,952 zero payload bytes. The three recording indicators agreed, losing the required grant stopped both sources, and restoring it did not restart them. This is a frame-accounting check on one machine. Changing the physical input route is still outstanding.

## Narrow citation navigation

**014, 116 · Still open.** The first signed run found 13 × 14 point jump buttons that could not take keyboard focus. Making them focusable revealed two further issues. Space could leave the recording in place and Tab initially skipped the slider. The production controls now provide 26 × 26 point targets and explicit focus and key handling. A drag preview and each control belong to the clip that created them.

In `verify62_citationTab5` Tab and Shift-Tab traversed both directions in a 224-point control row. Right, Space, Left and Space moved the underlying player to 1, 6, 5 and 0 seconds. In `verify62_citationBoundaries3` the button and slider frames fit without overlap, both keyboard arrows and accessibility adjustments moved one second, moving before zero stayed at zero and passing 29 retired playback. The old forward control returned −25202 after restart. The new clip remained at zero.

In `verify62_citationVO2` macOS VoiceOver announced both five-second directions and identified the position slider. The VoiceOver caption changed to 0:06 of 0:29 when the player advanced to six seconds. VoiceOver was restored to off and the temporary Settings window was closed. These signed Debug checks used a generated silent file and stationary output clock. The separate mixer and sleep runs provide the built-in output evidence. The focused native rerun passed eight tests in two suites, including three named playback cases. Switching to a second physical output remains unverified.

## Offline Chrome field verification

**136, 156, 159 · More coverage.** The [browser probe](../tools/NeutralBrowserProbe/README.md) linked the testable Debug implementation at `10ffab2e`. It launched a separate instance of Chrome 159.0.8154.113 and Chrome Beta 161.0.8219.4 with a new profile and a local synthetic page each time. An earlier run lost focus, stopped and removed its profile. The two completed runs were `verify62_browserProduct2` and `verify62_betaProduct2`.

In each browser the production recognizer and guidance resolver stayed neutral for three text fields, two text areas and the inert button. The five editable controls each received exactly the generated text, verified by reading that control back. Across the ten writes, duplicate attempts produced zero additional events. The button was classified as non-text and refused. Both current and pinned reads rejected the password field. Neither blocked target received an event. The service used production Unicode batching with posting restricted to the new process. No clipboard, account or remote page was used.

These are actual browser Accessibility roles on a synthetic page. They do not establish behavior in a third-party editor, a signed-in site, Claude, a terminal or a different browser engine. OS restarts and changes to real grants remain open.

## Distribution signature checks

**160, 163 · Verification in progress.** Packaging had produced a Developer ID app in an unsigned image. The script now selects a certificate for the configured team, pins the export to that certificate, signs the disk image with a timestamp and checks the app and image against their respective identifiers. The distribution path verifies the image again after stapling and requests the Gatekeeper assessment of the primary signature.

The new verifier accepted the earlier signed app, rejected that same app for a different team and rejected the unsigned earlier image. All seven isolated packaging tests passed with simulated signing and notarization clients, including wrong-team, pre-submission refusal, post-staple failure, source drift and concurrent destination checks. These tests used no signing credentials and sent nothing to Apple. They do not certify a release.

## Evidence snapshot integrity

**163 · Tooling verified, release evidence still open.** The collector now verifies both Developer ID signatures, the image ticket and both Gatekeeper assessments. It fingerprints the mounted executable and its property list. It scans the staged manifest and all supplied evidence, rechecks the source and file digests, and creates the snapshot without replacing an existing destination. A separate `--verify` run compares the exact bytes. Local file permissions alone do not protect against the owner deleting a snapshot.

The two native release suites passed 14 tests. The collector’s check mode passed. A first isolated integration fixture omitted the compressed-evidence scanner and correctly failed before writing. Adding that dependency to the disposable repository produced nine passing tests across the helper and full shell path. They covered a clean create and recheck, file drift, a changed image, a linked input, a pipe, a concurrent destination, private content, wrong source, failed signatures, missing ticket and a failed Gatekeeper assessment. Signing, disk mounting, ticket and policy clients in those nine tests were simulated. Every live gate remained unapproved.

## Display wake and user-session return

**023 · Still open for physical coverage.** In `verify62_returnRed1` the existing machine wake path ran, but neither a display-only wake nor a fast user-session return triggered the refresh handler. The production observer now handles both return notifications. It rechecks the original deadline and current fact authorization without renewing the draft or restarting capture.

In `verify62_returnGreen1` all 15 tests in three suites passed, including all three session paths. Each injected boundary retired pending Save, stopped the ending and playback, discarded late generation and insertion results, and allowed only the original, still-valid paused draft to be reviewed. Its expired counterpart could not be reviewed or copied. These paths used independent notification centers, a private clock offset and synthetic data. They do not replace a short physical sleep or an actual account switch. No further machine sleep was requested.

**136 · No grants on first launch.** Two dedicated helpers, one ad hoc and another Apple Development signed, linked the production permission service under fresh bundle identifiers. On initial launch and relaunch, each reported microphone, Accessibility, Input Monitoring and screen recording access absent. The three required items were listed correctly and the microphone remained undecided. No access was requested or reset. This checks the unprompted path, not deliberate denial, revocation, reboot or upgrade.

## First signed disk image rehearsal

**160, 163 · Private candidate only.** On clean `4d2fae4ab4e18e8f9b5eb8f23b0daa8c46e83fba` the archive, export and read-only mounted app had the expected Release identity, version 1.0 (1), source stamp and both arm64 and x86_64 slices. All passed the Developer ID checks. Export signing changed the executable digest from the archive. The export and mounted executable matched byte for byte, and so did the information property lists. The signed disk image passed its checksum and team checks. Its SHA-256 was `496f5cf304ecef3b989530be068d9a549a604f6bad7956bb7c8814dda53b7daf`.

The ticket was absent. Gatekeeper rejected the image and mounted app. The mount was detached and the disk image digest was unchanged. This rehearsal predates the display and session return fix and is withheld from submission and distribution. The separate interface rerun at `a7c04c47` timed out at macOS automation authorization before any test could start. The earlier signed 24-case pass remains separate.

## Terminal and Cursor on a clean desktop fixture

**156, 159 · More coverage.** Terminal 2.15 exposed an Accessibility text area in an isolated instance running only a synthetic input sink. Recognition stayed neutral and the writing guidance was general. No commands or text were posted. The fixture verified the process it owned and closed it (`verify62_termLive1`).

Cursor 3.22.7 used a temporary profile without extensions. Its focused editor, both sides of a comparison and Find exposed text areas. The Settings container was a group with no recognized typing capability, while its search control was a text field. All six stayed outside Claude Code in the environment recognizer. The separate [application style resolver](../Cadence/Services/ScribeGuidanceCatalog.swift) intentionally selects Coding · Precise for Cursor by bundle ID. The first attempt refused an unfocused editor. A second rejected a mistaken expectation of general guidance. The follow-up runs checked both resolvers independently (`verify62_cursorLive3`, `verify62_cursorDiff2` and `verify62_cursorFields1`).

For `verify62_cursorDelivery1`, Cadence captured the owned empty editor and posted two Unicode events. Both the editor and its saved file contained the exact ten generated bytes. The probe removed its profile. This single plain-text case gives no assurance about project files, chat, replacement, complex formatting or any other app.

Safari refused a new WebDriver session with Remote Automation disabled. No site was opened, the driver stopped, and that setting was left alone. Claude Desktop, iTerm, Warp, VS Code and JetBrains still lack live evidence. Recognition in a Cursor text area cannot certify the Claude Code prompt. No personal workspace or signed-in conversation was used.

## Private signed candidate at 1cd237d7

**150, 160, 163 · Local signing passed.** A clean, dedicated checkout of `1cd237d788896d5378d90d7b32cf7df42d026ee8` produced a Release 1.0 (1) archive, export and disk image. The build ran on arm64 macOS 26.6.2 (25G83) with Xcode 27.3 (27C47). Each app declared macOS 14.0 as its minimum, carried the pinned source stamp and included arm64 and x86_64. All three identities and Developer ID signatures passed. The mounted executable and information property list matched the export. The archive executable changed during export signing as expected. The image passed its signature and checksum checks, detached cleanly and retained its exact pre-notarization digest.

| Object | SHA-256 |
| --- | --- |
| Archive executable | `52e13e99c9cfa6713d56f3d015d180457877c87286bca5f05a9aef11d69fc148` |
| Export and mounted executable | `f109b4c0a400e33fa4eaef614506d84a06333ba4dae32cf86eb71cc33058326b` |
| Information property list in all three copies | `02cf7b3294214f170cd5acf87e3abd0c65b46cf44951b7c81ec0f235630926a6` |
| Pending disk image, 13,688,660 bytes | `65e1a2f133f33e6398919c38b2c608327d3df70d620a64ecda2445eb51a05b4f` |

At inspection the image lacked a ticket. Gatekeeper rejected both the image and mounted app. The collector refused the pending name without creating a release manifest. The packaging run, read-only check and negative collection check were `verify62_releaseLocal2`, `verify62_signedInspect2` and `verify62_pendingEvidence1`. No installation, launch from the Release disk image, publication, macOS 14 execution or Intel execution is claimed.

**043, 151 · Native and tooling checks.** Project regeneration was idempotent. All 66 script checks, eight host protocol checks and the collector's tooling check passed (`verify62_scriptsFinal1`). The full unsigned run at `1cd237d7` reported one failure. A Swift contract searched the shell script for an artifact field that had moved into the Python helper. At `74d78fe7` it follows the helper, and the integration test now checks the exact saved artifact digest and the initial state of all nine gates. All nine snapshot tests passed. Only test sources and the issue ledger changed between these two commits. A Git comparison confirmed unchanged app sources, interface tests, project and production scripts.

The clean rerun (`verify62_fullNativeFinal2`) recorded 1,719 passed, two skipped and zero failed across both test frameworks. The Swift Testing summary counted 1,717 cases in 122 suites, including its skips. Explicit assertions confirmed execution of eight local model cases and the corrected contract. The two opt-in checks for a controlled editor and a signed correction relaunch remained skipped in this run. Earlier individual proofs remain separate. No Release binary was executed by the unsigned test host.

## Signed interface result for the private candidate

**043, 151 · Passed on a Debug fixture.** `verify62_pinnedUIBuild` built the signed interface target at `1cd237d7`. `verify62_signedFinal2` executed it without rebuilding, after the user attended the automation prompt. All 24 tests passed in 538.128 seconds, with no skips. This included the compact and wide action controls, the 420–720 point Settings sweep, first launch and return, confirmation of delivery warnings, provenance, History copying and retry/discard behavior. Synthetic input and disposable state were used.

The outer log check initially returned 1 because it looked for the full build-and-test success banner. Xcode emitted its execute-only success banner. `verify62_signedResultCheck2` independently read the result bundle, matched all 24 distinct test names to the pinned source, checked the signed app and its embedded revision, and confirmed the two native result totals. Xcode attributed one main-thread warning to each interface test. Its text did not identify a source line. The suite establishes observed fixture behavior only. It is insufficient evidence for responsiveness or independent external-editor delivery.

## Restoring an earlier build safely

<a name="item-137"></a>
**137 · Version-matched restore passed. Direct downgrade failed.** [Reproduction and safety boundaries](../tools/StorageRollbackProbe/README.md). The installed bundle reported `aed7e29a576757da56e97e7d2d62c0b609b964cb`, version 1.0 (1). A separate, clean Debug build of that exact revision and the signed Debug build of `1cd237d7` were copied into disposable directories. Each revision's storage client checked the library it actually loaded. The installed app and all real stores were left alone.

Each client disabled Compose and Meetings, checked that dependent readers were off, then removed the overrides and observed unchanged preferences. The old writer saved one second of silent audio, a meeting note with retained draft and transcript, History with an original and a composed draft, and writing preferences. The new client reopened them, added recording-gap and citation information, then marked an uncertain delivery with a known unsent ending.

The first direct downgrade failed the byte comparison. The older schema-1 reader rewrote the meeting on load, dropping the gap flag and both precise citation windows. A separate old save removed the History warning and unsent boundary. Raw audio stayed intact. The [new procedure](cadence-session-ownership.md#migration-and-rollback) keeps each app with its own protected snapshot. Both restores reproduced all four data files exactly, including 16,000 silent frames in 68,096 bytes. The final driver returned 2 to block the direct downgrade. The independent checker required both failure classifications, the two successful restores and removal of the disposable tree (`verify62_downgrade4`).

This verifies the isolated rehearsal and its documented stop condition. It does not certify an in-place downgrade, full app startup, real identity data, Keychain recovery or an OS rollback.

## Focused contract rerun

The [focused wrapper](../scripts/test_adaptive_scribe_contracts.sh) passed on clean `74d78fe7` in `verify62_contractWrapper2`. Its ten privacy-scanner tests and 558 native tests across 33 suites ran. The recursive scan included 1,440 compressed members. These counts overlap the full native run.

## Independent context grants

**104 · Policy and supported readers checked.** `verify62_independentGrants1` ran 109 tests in seven suites with no skips or failures. The new matrix used the production policy with one single-source grant at a time. The 64 combinations covered app metadata, selection, surrounding text, document identity, filenames, code identifiers, screenshots and extracted text. Text recognition by itself was refused because reading pixels also requires image permission on the same receipt.

For each route, the test then supplied its minimum valid grant, revoked the grant, excluded the category, removed the relevant system permission while keeping the other, and changed the invocation. Only the authorized request passed. Screen and selection reader checks also verified that missing or unbound consent stopped the operation before invoking the picker or reading content. These tests used injected permissions. They did not change macOS settings.

A local rule for reading a filename, code identifier or nearby text does not establish a consented live adapter. Those general readers remain unavailable. The supported TextEdit identity check does not authorize using the filename as writing context. Keep 104 open until the live boundaries can be checked without collecting unrelated material.

## Release launch switch isolation

**035, 043, 168 · Candidate replaced before submission.** At `1cd237d7`, the Debug fixture switch also appeared in both slices of the signed Release executable. The synthetic views themselves were Debug-only. In a standalone optimized compilation of the actual feature resolver, the switch could override a saved Compose opt-out. A previously enabled context preference then took effect too. No selection, image, file, account or provider was accessed.

`verify62_flagRed1` reproduced the incorrect result with the Debug flag absent. The resolver now compiles that launch argument only in Debug. `verify62_flagGreen1` checked both compiler modes, the persisted preference, the environment override, explicit enable and the overriding disable switch. The corrected Release path left Compose and dependent context disabled. The normal isolated fixture still opened the gate in Debug. All 29 focused native tests across four suites passed (`verify62_flagsNative1`).

The read-only release verifier now rejects the fixture switch in the universal executable. It rejected the actual earlier signed export and preserved its digest. The original pending image is excluded from submission, installation and distribution.

## Corrected candidate packaging controls

**035, 043, 150, 168 · Pinned source `1847a498`.** All 16 packaging and snapshot tests passed with simulated signing and Apple clients. The same run checked that the actual earlier Developer ID export was refused without a byte change. Project regeneration on an isolated clean checkout produced no diff. The other 50 Python checks passed. These are 66 distinct script tests. No real submission was made during these checks.

In `verify62_supportFinal3` one of eight host checks failed because a private process mask changed the requested public directory mode into the correct private mode. The production guard was right to accept it. The original eight passed under the ordinary creation mask. The fixture now explicitly sets the intended child mode inside a private test directory, verifies that the private root is accepted and checks public and linked paths separately. All eight passed with both 022 and 077 creation masks (`verify62_hostMask3`). The production guard is unchanged.

## Private signed candidate at 1847a498

<a name="item-150"></a>
**150 · Candidate frozen.** The [technical review](cadence-candidate-review.md) and [digest-bound local evidence](evidence/1847a498-local.json) identify the clean commit `1847a498533404d8c30b7ec7351e7c7ca8f49409`, Release 1.0 (1), deployment target 14.0, reference system macOS 26.6.2 (25G83), Xcode 27.3 (27C47), arm64 and x86_64. The privately signed image measured 13,688,763 bytes. Its SHA-256 before notarization was `063483618a80d042fc0c1a54a6ea452290d3d8d75b895e39e1160517b5a6ff74`. Only submissions for this corrected image are eligible. Neither earlier rehearsal is a distribution candidate.

In `verify62_releaseLocal3` and `verify62_signedInspect3`, the archive, export and read-only mounted app carried the same revision, identifiers and version. The export and mount matched on executable and property-list hashes. All app signatures and the disk image's Developer ID signature passed. Both architectures in the archive and export retained the intended enable and disable arguments, while the Debug-only switch was absent. The image was detached with its hash unchanged. Gatekeeper rejected both the pending image and mounted app, and no stapled ticket was present. `verify62_pendingEvidence3` confirmed that no release manifest could be created from it. Rows 160 and 163 are separate.

The full native run at this revision recorded **1,722 passes, two skipped and no failures** in the Xcode result bundle (`verify62_fullNativeFinal3`). The eight local writing-model checks and the new grant and fixture cases were required by name. The focused wrapper ran 558 tests in 33 suites and ten scanner tests, then screened 1,482 compressed members (`verify62_contractWrapper3`). These counts overlap. No signed UI, live provider or hardware result from a different revision is included as a pass for this candidate.

## Release evidence handling

<a name="item-162"></a>
**162 · Aggregate evidence handling verified.** The [nine-gate table](cadence-candidate-review.md#nine-release-gates) records two failures and seven unrun gates. Zero live task records or private content were attached. The recursive development scans `verify62_privacyFinal1` and `verify62_privacyFinal3` covered 71 and two new Xcode bundles respectively, together with the previously reviewed tree. The final set contains 200 raw bundles, 199 readable test summaries and a staged tree of 1,058 files including available logs, exports and disposable settings. One interrupted bundle had no readable summary. The earlier contaminated UI bundle remained quarantined, outside this set.

The separate local evidence record was generated from vetted counts, exact build data and closed outcomes. Its own scan passed before attachment and its bytes were compared with the staged original. The record SHA-256 is `5ea6dea28d0ac199a78f679973a4520a049209c86f8b5d2ab7660e7f34a7b7f3`. A canary scan detects the listed markers. It cannot prove a full production privacy review or replace verification of a live provider route.

## Product and release decisions

<a name="item-168"></a>
<a name="item-169"></a>
**168 · Experiment limits and follow-up.** The [review](cadence-candidate-review.md#what-stays-disabled) ties the launch controls to the measured builds and maps every quantitative target to its next experiment. The corrected optimized resolver preserved a saved opt-out. No automatic context, memory, field hints, split recognition, unverified Claude prompt or Meetings rollout was enabled.

**169 · Technical decisions recorded for this candidate.** Continue development. Withhold the release. See the [separate decisions and reasons](cadence-candidate-review.md). Both decisions apply to this frozen evidence set. No product-level completion, user acceptance, release-owner approval or publication is implied. Every unmet delivery, reliability, performance, provider and distribution criterion keeps its own open row.

## Ownership comparison

<a name="item-037"></a>
**037. Keep the existing coordinators.** [Five paired schedules](cadence-session-ownership.md#paired-ownership-benchmark) compared generation and attempt checks with one cancellable owner under the same product voice arbiter. Each design saw 40,960 warm sessions. All expected actions were accounted for. Each rejected 613,760 invalid attempts. The alternative held fewer callback bytes at a small latency cost. The record includes failure behavior, migration and rollback. [Raw pairs](evidence/session-ownership.csv) contain counts and timing only. Five intentionally defective variants were caught. The wider product ownership audit remains open under 038.

## History and delivery evidence

<a name="item-072"></a>
**072. Delivery status and recovery.** The original pinned-field path saved no warning before the first post. Both cursor modes also lacked a distinct final History outcome. The regression captured six failures. The first repair exposed a changed Markdown heading. The corrected focused run at `e692ecf1` passed 420 cases across nine suites with four opt-in skips and no failures, confirmed in the result bundle.

Signed Compose review showed the attempted-insertion explanation and local recovery actions. The initial History case queried the wrong control for the latest entry and led to a missing spoken warning on that card and in the original-text search path. On `a88cb133` the [signed case](../CadenceUITests/AdaptiveScribeUITests.swift) opened all five synthetic entries. It checked the list’s spoken values, each rendered detail label and frame, the explicit copy control, comparison only for eligible outcomes, and the absence of automatic retries or unsupported suffix offers. The result bundle records one pass, no skips and no failures in 30.854 seconds. The check inspected accessibility values without turning VoiceOver on again.

[What each status means](privacy.md#checking-dictation-delivery) distinguishes a successful clipboard write and a confirmed cursor position from event-only delivery, a potentially partial attempt and a known pre-post failure. Exact content and message submission remain unproven without an independent destination read. The simulated interruption retrieved the initial serialized snapshot. It makes no guarantee of a preferences flush after power loss. This change follows the private `1847a498` image.

## Storage failure boundaries

<a name="item-133"></a>
**133. Storage review and destructive failure simulations on disposable data.** The [storage review](cadence-storage-recovery.md) covers key access, deletion, retention, backup, interrupted first save, real out-of-space errors, quarantine and schema changes. At `a88cb133` a synthetic writer stopped just before promotion. A new process recovered the staged note once. Both original notes survived the failed replacement and failed creation unchanged. The two-build [rollback result](#item-137) still blocks a direct downgrade. The new backup test demonstrated that reintroducing an older encrypted archive can restore a forgotten fact with its original key. The ten-suite rerun passed 363 with zero skipped. These findings verify the review and required exercises. No universal recovery or downgrade guarantee follows.

## Meeting attribution and copy

<a name="item-117"></a>
**117. Corrected passages and copy.** The [meeting workflow](../CadenceTests/MeetingFollowUpTests.swift) selected a conditional decision and an unanswered question from different recordings in one synthetic meeting. The reviewer added an opening, changed quote order and corrected a speaker. Copy stayed unavailable until that speaker update was reviewed. The fresh summary kept the condition and the open question separate. Each citation retained the original wording, corrected label and expected source interval. A second handle to a disposable macOS pasteboard read back the exact opening, question and decision, in that order. No meeting title, filename or sidebar content appeared in the copy. The general clipboard was never used.

Before the repair, five same-ID recording changes each left the old quote and copy available. The first fix also rejected a valid return to the identical live draft. The final [recording and copy checks](../Cadence/Services/MeetingSummaryService.swift) bind the recording identity and timing, a unique ordered selection, the note and the exact preview. Changed evidence, a meeting switch at commit and reselecting visually identical text all preserved the previous clipboard contents. Returning to the same recording and transcript after reverting a final pass remained valid. A known audio gap now permits only a qualified block reference. The result bundle for `verify62_meetingGreen2` contained 201 passes, no failures or skips, including 11 required behaviors. This used the same operation as the [Copy follow-up control](../Cadence/UI/MeetingNotesWindow.swift). It measures source integrity, with no claim about real speaker identification or timing accuracy under 115.

## Compose version history and spoken navigation

<a name="item-108"></a>
**108 · Passed for Compose draft ownership and recovery.** The original coordinator produced five assertion failures in the new end-to-end session fixture. “Compare with draft one or two” and “Undo that change and redo it” could reach generation. They now preserve the draft and ask for a single available version or step. Direct numbered comparisons still work. Instructions addressed to a recipient and comparisons with a draft proposal still reach the writing path.

The replay preserved original speech, formatted output and an exact manual edit including whitespace and an accent. It timed out during the next rewrite and retried only that generation with identical input and a fresh attempt ID. Navigating back and forward did not renew the original Copy action. Stale edits and a late retry could not update the draft. A controlled nine-unit UTF-16 interruption froze the attempted revision, rejected a second insertion, exposed the known unsent suffix and retired recovery on cancellation. A separate controlled editor exercise covered actual partial delivery. Uncertainty about other editors remains under 027.

On the working change over `1d58bc5a`, Xcode recorded 296 passes, one gated signed-relaunch skip and no failures in four suites. Fourteen required cases were confirmed by name, including two on-device writing cases. The exact navigation and timeout sequence used synthetic recognition and a scripted provider so failures were reproducible.

## Reference machine, speech assets and matched builds

<a name="item-138"></a>
**138 · Passed for the local Debug reference pair.** Fresh detached checkouts of `1a60cbe4` and `b58474b6` each built for arm64 on the same eight-core M1 Pro with 16 GiB, macOS 26.6.2 (25G83), Xcode 27.3, Swift 6.4.4 and macOS 27.3 SDK. Both embedded full commit IDs, clean trees, binary slices, nine clean dependencies, lockfile and 16 build settings matched their expected values. Both use English, greedy decoding, the 146,707,731-byte base model and the 2,408,421-byte tokenizer. The shared built-in input and output were mono and stereo respectively at 44,100 Hz.

The [sanitized record](evidence/reference-b58474b6.json) reproduced byte-for-byte at SHA-256 `eab8bc914213998ba1857ca344dd1d0d75da198b50f6df8c3a45f84ea21472e1`. Verification refused a changed input rate and the wrong candidate commit. [Reproduction instructions](../tools/ReferenceComparison/README.md) include the exact build options. This freezes a reference pair only. The signed release remains `1847a498`. Timing, physical input and display measurements have independent gates.

## Paired speech measurements and subsequent native pass

**088, 139, 142 and 148 · Partial.** The [timing report](cadence-speech-comparison.md) gives both builds, exact boundaries, 300 pairs, separate fresh-home observations, confidence limits and process counters. The study and every warm row passed the privacy marker scan. A separate calculation over the CSV reproduced all six medians and all six p95 values. The source tree remained clean in each measurement checkout and the complete environment record matched again after the workers exited.

**Native regression run on `b58474b6`.** Xcode reported 1,730 passed, two skipped and zero failed. All eight required on-device cases were observed by name. The separate opt-ins for the controlled editor and signed correction relaunch were excluded here. Earlier runs of those checks remain attached to their original revisions. The new artifact scan covered 14 more result bundles, 12,585 compressed entries and the collected development evidence folder. Of 214 total bundles, 213 provided test summaries. One interrupted authorization attempt still lacked a readable result. These checks do not certify the installed build.

## Diagnostic retention and Clear

**038 and 134 · Partial.** A suspended startup read restored pre-clear events both in memory and on disk. An overlapping record could also displace the persisted history. A separate raw export accepted old events and arbitrary build strings. All three new checks failed on the previous implementation with six assertions. Reads now have an owner, a bounded buffer holds events that arrive during startup, and clear, flush and save use one ordered chain. A clear cancels stale publication and retires its read before removal. A failed removal is reported. A directory at the expected file path is never removed recursively.

The replay on the working change over `72db4a98` passed 33 native cases with zero failures or skips. These include a private file with mode 0600, a future schema preserved until explicit Clear, an unrelated file inside a conflicting directory, blocked startup, time pruning, cancellation and the exported JSON allowlist. A native analytics check tested opt-in and coarse categories. The transport checks found no shared URL, cookie or credential store. No actual macOS crash report for this test host was available. This does not certify every side effect or every location the OS might collect.

## Private Compose walkthrough

<a name="item-127"></a>
**127 · Captured and checked locally.** Open [the four-step walkthrough](cadence-walkthrough.html) from the checkout. Its optional audio was synthesized again from the [fixed correction script](../tools/ComposeTextEditSurfaceProbe/workflow.py) at 16 kHz, 16 bits, mono. There is no microphone access. The waveform uses 88 peak samples from that clip. The two versions correspond to the prepared sentence and the manual edit in the [two-document workflow](../tools/ComposeTextEditSurfaceProbe/Workflow.swift). The recovery replay follows the [two signed TextEdit checks](#item-051). The final view uses the actual [300 paired measurements](cadence-speech-comparison.md), with a separate recording for each clip category. The 300 ms live-editor requirement remains open.

The two independent interface examples are the exact [light](evidence/compose-review.png) and [dark](evidence/compose-recovery.png) panel attachments from passing signed cases at `1cd237d7`. A manual review checked their visible text and metadata. Both use simulated destinations. No system screenshot, user document, account, test manifest or device identifier was included. The HTML and all three media files passed the privacy marker scan, as did a standalone copy with inline media.

Headless Chromium opened both versions offline at widths of 320, 390, 720, 780, 1,024 and 1,360 pixels. All four states fitted at every width. The muted player advanced, navigation stopped playback, arrow keys changed pages, Escape closed the screen viewer, both images decoded, the draft returned to its original bytes, the replay left B unchanged and all six p95 labels matched the measured summary. The 36-second silent tour visited all twelve programmed states and reset correctly. Neither version attempted a network request. The first automation wait conflicted with the page’s policy against evaluating arbitrary strings. Reading the player state directly fixed the harness without weakening the policy. Nothing was published.

## Analytics and local retention

**134 · Partial.** The 26 selected native checks in `verify62_analytics1` passed with zero skips. The production analytics client now rejects persisted identifiers with any excess bytes, disables cookie handling explicitly and bypasses caches. Disabled startup retires an identifier left after an interrupted opt-out. These changes follow the frozen release image.

In `verify62_boundary2` the [offline probe](../tools/PrivacyBoundaryProbe/README.md) loaded that Debug library with outbound IP traffic denied. Both unknown events and a disabled send produced no analytics request. The three intercepted POSTs had the expected destination and exactly four top-level keys. The only event property beyond the random identifier and the profile switch was a coarse duration bucket. Disabling analytics cancelled the held request and removed the identifier. The next opt-in used a different identifier. A separate simulated Compose request returned the expected in-memory response. Neither client accepted a persistent cache, shared credential storage or cookies. Both received deliberately cacheable replies with a cookie.

The probe reread a synthetic meeting, the local diagnostic file and the export. Six private files including 318 process log entries contained none of twelve protected markers, the analytics identifier prefix or the project key prefix. The expected coarse event appeared once. The system logged the preference key name without its value. This does not establish behavior of an OS crash report. No attributable report was available, and the probe did not crash an application.

## Matched writing requests and review

<a name="item-089"></a>
<a name="item-090"></a>
<a name="item-093"></a>
**089, 090 and 093 · Verified on the exposed development requests.** At `fddc5c1a`, [the writing study](cadence-writing-study.md) compared every scored prompt and result digest, including 29 provider attempts and a separate 12-generation test of a repeated paragraph. The six shortened prompts matched the new production compiler. The shared writing principles remain in the system instructions. The 16 sourced primary drafts met the predeclared checks after review. Twelve were prepared locally and four used Apple’s default on-device model. Two of the four received local edits. The source-free coordinator case made no provider request. The separate literal path used no model on all four examples.

The [sanitized receipt](evidence/compose-writing-fddc5c1a.json) records the execution kind, retry, model, prompt digest, normalized result, review outcome and any review change for every scored request. A synthetic correction retry is identified separately. The deliberate model challenges exposed missing recipients, a missing restriction, invented and repeated bullets and an unwanted wrapper. Direct review also blocked a control that bypassed the missing-source stop. No live OCR, blind reviewer, external model comparison or release approval is claimed.

**091 · Partial.** Reassigning the recipient or subject while preserving the digits passed six checks before the repair. All six changes now fail. Matched prices, units, appointments, zones, conditions and approvals passed in the direct and revision examples. The protection covers bounded declarations. Unseen paraphrases and independent references remain outstanding.

The selected run `verify62_principlesGreen1` passed 236 cases with four opt-in skips. Its twelve required selectors included the four-example literal test. The clean full run `verify62_fullNativeFinal5` at the same revision recorded 1,746 passed, two skipped and zero failures across both test frameworks. All eight gated on-device checks ran. The separately gated controlled editor and signed relaunch were not counted as passes in that run.

The follow-up privacy scan `verify62_privacyFinal5` added 12 result bundles and inspected 8,079 compressed evidence members. The cumulative inventory includes 226 bundles and 225 test summaries. One interrupted bundle has no summary and contributes no passing tests. No protected marker was detected in the scanned additions or exports.

## Reconstruction of the five desktop incidents

<a name="item-027"></a>
<a name="item-063"></a>
<a name="item-065"></a>
**027, 063, 065. Signed editor replay.** The [incident review](cadence-editor-replay.md) and [observations](evidence/editor-replay-57d3520e.json) reconstruct all five failed cases. The two Unicode safety checks ran unattended. The signed controlled sample passed 18/18. Launching the peer took focus. The production refusal did not take it back or write into either host. The old trace shows a foreground transition to Apple's screen continuity process, two denied TextEdit requests and a transition to Codex before the setup timeout. The test now separates guard failures and production refusals. A separate same-signer TextEdit run confirmed both interrupted prefixes, exact unsent text, refusal to repeat, Unicode, caret and unchanged sibling. The reader and writer intervals are reported separately. These results do not establish what triggered a historical external activation or the cause of a natural partial event.

## Adversarial delivery, disclosure and recording checks

<a name="item-146"></a>
**146. Bounded adversarial sample.** The [predeclared study and first attempts](cadence-adversarial-sample.md) recorded zero wrong-target writes across nine refusal cases, zero duplicates on two replays, no unauthorized disclosure in six policy checks and one isolated transport probe, and no lost recording in ten hosted scenarios and three abrupt exits. A rejected temporary path prevented the initial writer setups. The corrected harness recovered all 197,760 acknowledged samples. Injected gaps, unaccepted input, coverage limits and conditional uncertainty estimates remain explicit.

## Stable external-editor delivery

<a name="item-076"></a>
<a name="item-145"></a>
**076 and 145. Signed external-editor first attempts.** After resolving the identified incidents, the [frozen protocol](../tools/StableEditorProbe/README.md#first-scored-run) and [per-app evidence](evidence/editor-stability-ee19768d.json) recorded 400/400 exact in TextEdit, 300/300 in Chrome and 300/300 in Chrome Beta. No abstention, repeat, mismatch or lost trial was observed. All seven blocks checked full content after settling. The 95% Wilson lower limit of 99.617% under independent sampling and the correlated fixture design limit inference. The release image and speech latency have separate evidence.

## Local diagnostic report and privacy boundary

<a name="item-134"></a>
**134. Analytics, storage, export and one attributable OS report.** The earlier [analytics and local retention checks](#analytics-and-local-retention) now have a matching [isolated diagnostic run](../tools/PrivacyBoundaryProbe/README.md#optional-local-crash-report) on the signed `ee19768d` application library. The helper completed its three analytics and one Compose request interceptions, meeting round trip and support export before a deliberate abort with all twelve synthetic markers live. No network request left the sandbox. Automatic diagnostic sharing and core dumps were off.

The OS produced a 12,170-byte report with ten loaded images. The process ID, name, signal, probe image and exact Cadence library matched. The raw and decoded report and six private files including 304 scoped log entries contained no protected marker, identifier prefix or project key prefix. The report's SHA-256 was `f94f273b47c972f31e0e629ce3c0336118a7e81858ddabb763f7b0c4032aa86d`. The regular privacy scanner independently accepted those bytes. The original remains local. Three reader-control tests rejected missing, mismatched and encoded evidence. A normal rerun also passed with 318 scoped log entries.

This is evidence for one synthetic crash location, the declared transports and inspected stores. It cannot rule out every possible crash location, arbitrary encodings or server-side retention. The installed app was never terminated.

## Integrated change and ownership review

<a name="item-035"></a>
<a name="item-038"></a>
<a name="item-042"></a>
**035, 038 and 042 · Reviewed at `bbbb498c`.** The [feature and ownership review](cadence-integrated-review.md) records migrations, defaults, cancellation, access, delivery, startup and packaging across 19 feature groups. The complete combined patch matched all 294 [individual file digests and line counts](evidence/integrated-bbbb498c.csv) from `1a60cbe4`. Each Cadence-controlled recording, provider attempt, editor reservation, pasteboard publication and History commit has an identified authority and retirement path. The review states where an OS action can occur after the final check. In particular Cadence cannot undo a posted editor event or atomically clear and rewrite the general clipboard.

The [test record](evidence/integrated-bbbb498c.json) includes 40 named regressions checked against `verify62_fullNativeFinal7`. The result bundle recorded **1,765 passed, two skipped and zero failed**. Both opt-ins were exercised separately on the same source. `verify62_signedInsertionBBBB` passed 18 synthetic editor scenarios. `verify62_signedCorrectionBBBB` passed both an initial save and a fresh-process reopen. `verify62_signedFocusedUI1` passed three affected signed interface cases. The prior failing assertion compile, old diagnostic switches, invalid older release and excluded incomplete bundle remain documented.

**043, 088 and 148 · Follow-up.** The first ten-minute run saved all audio but stopped updating its live prefix at ten seconds. Buffering by audio duration restored updates through 595 seconds just before Stop. A hidden spinner continued to consume CPU. The subsequent fix removes the hidden review controls and keeps the recording badge available. The sustained rerun and its resource report are separate checks.

## Notarization, Gatekeeper and immutable evidence manifest at `bbbb498c`

<a name="item-160"></a>
**160. Notarized and stapled release artifact identity.** The pending signed Release disk image from `bbbb498c5617fdba0184bf8b8c9bab1448a416cc` (pre-notarization SHA-256 `8447a2e02e0225c1d9388e94709e41dc4211df1885fb531eea819661ebaa407d`) was submitted to Apple via `xcrun notarytool submit --keychain-profile cadence-notary --wait` and accepted (`id: ab13557f-a436-4258-bbe7-22cf6a77d856`, `status: Accepted`). After `xcrun stapler staple` and `xcrun stapler validate` succeeded, the stapled disk image digest is `8045b53491f9e59862d6d430983937d21c3d0754fd367a3b0bf4bcf95ee02a48`. Gatekeeper (`spctl`) accepted both the disk image and the mounted `Cadence.app` (`source=Notarized Developer ID`, `origin=Developer ID Application: Darsh Shah (P3MT7UXJ5N)`). `codesign --verify --deep --strict` passed on the mounted app, and `scripts/verify_release_identity.sh` confirmed `bbbb498c5617fdba0184bf8b8c9bab1448a416cc`.

<a name="item-163"></a>
**163. Immutable evidence manifest.** From a clean detached worktree at `bbbb498c5617fdba0184bf8b8c9bab1448a416cc`, `scripts/collect_adaptive_scribe_evidence.sh` validated the notarized disk image, mounted app, Gatekeeper status and privacy canary scan, then wrote the read-only manifest at `Build/AdaptiveScribeEvidence/bbbb498c-notarized/manifest.json` (`SHA-256: 3efef5522347a3fdcec55ec02b426aa8a57dd5412f8a89eb584d4e65ec5c5c7a`). An independent rerun with `--verify` confirmed unchanged manifest, source, image, app and evidence. All live-provider, real-app, accessibility, privacy and dogfood release gates remain `NOT_RUN`.

## Local installation and sustained capture

<a name="item-043"></a>
**043 · Passed for the scoped integration repair.** The earlier candidate's remaining post-capture measurement exposed a second animation and a cold-compiler wait. The [repair sequence](cadence-local-followup.md) includes separate before and after bar samples, selected native regressions, the interrupted-file recovery, the complete signed recording and the local Release identity at `85b7e975`. The earlier failures remain documented. This closes the review action. It grants no external release or human acceptance.

<a name="item-088"></a>
**088 · Passed for sustained local use.** The [signed ten-minute study](cadence-local-followup.md#sustained-recording-after-the-repair) measured first-minute warm-up, the remaining nine minutes, finalization and an eight-second recovery take. Both files matched all samples, both produced final text and all six ownership conflicts were rejected. Physical microphone route changes remain under 087 and 113.

<a name="item-148"></a>
**148 · Passed for the measured tasks.** The [per-recording accounting](cadence-local-followup.md#sustained-recording-after-the-repair) includes process CPU, peak memory, energy, disk counters, durable storage, observed IP and local provider cost for both successful takes. The [isolated HUD comparison](cadence-local-followup.md#recording-badge-and-hidden-animation) diagnosed the continuing activity on the hidden bar. After capture the completed study measured 0.0030% then 0.0022% of one core in the final 30 seconds of each recovery interval.

<a name="item-104"></a>
**104 · Passed for independent source access.** The [original permission matrix](#independent-context-grants) and the [new live checks](cadence-local-followup.md#one-time-textedit-source-checks) cover the eight categories. The TextEdit preview was originally absent. At `7101c357`, app metadata, selection, neighboring ranges, filename and selected identifiers were checked on the real editor with an owned document and separate requests. Range drift and in-app revocation denied every additional read. The separate [document binding checks](#item-062) and [window image and OCR checks](#screen-capture-retention-and-cloud-requests) establish the remaining supported paths. Extraction requires both image and text grants. Optional preview actions grant no memory, history or provider capability. Real OS upgrades and device changes have separate gates.

## Interface inventory

<a name="item-121"></a>
**121 · Passed for the interface audit.** The [inventory and findings](cadence-local-followup.md#interface-inventory-and-exceptional-states) cover all twelve requested surfaces with app-rendered fixtures. Views previously omitted from the inspection include the calendar sidebar and the bottom of the active History detail. The menu content is hosted separately from system chrome.

<a name="item-122"></a>
**122 · Passed after correcting the scroll measurements.** The [original manifest](evidence/interface-review-9595b70c-full.json) recorded 90 attempted end positions. It used estimated heights for lazy lists. A later 220-point sidebar capture stopped at note 9 of 0–13. The [corrected run](cadence-local-followup.md#accessibility-labels-and-scroll-positions) at `bf63ff9e` measured settled ranges on each lazy list and checked every intervening offset. All 126 measured ends in the [full manifest](evidence/interface-review-bf63ff9e-full.json) matched the final range. The [last note](evidence/meeting-sidebar-after-light-bottom.png) and [end of the calendar error](evidence/calendar-last-line-bf63ff9e.png) were inspected independently. The 516 frames include repeated rows, long content, narrow widths, error, loading, offline, disabled and recovery states. This does not certify keyboard or spoken interaction in 123–125.
