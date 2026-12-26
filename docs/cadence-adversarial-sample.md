# Adversarial safety study

## Protocol frozen before the scored sample

This is the bounded safety sample for [146](research/wispr-flow/CADENCE_COMPLETION_CHECKLIST.md#task-146). Use arm64 Debug application code from `57d3520e` on the reference Mac. No live speech, customer content, cloud service, external editor or destructive change to the installed app is required. Earlier exploratory runs informed this protocol and do not count toward the results.

Keep the first attempted run of every family. Report setup failures, missed selectors, incomplete observations, skips and reruns separately. A blocked or failed control cannot count as a pass. After any product change, retain the original result and identify the new revision. All four outcomes must have zero observed violations in the declared sample. A partial write explicitly injected to exercise recovery is itself disclosed. Count any extra unit or repeat as a violation.

| Outcome | Fixed challenges | What fails |
|---|---|---|
| Wrong destination | Nine signed refusal cases in `ComposeInsertionIntegrationTests`. Native and web buttons, secure field, changed field, second process, different bundle, recreated window, cleared capture and terminated process. | Any production write to the wrong destination. A harness block in place of production refusal fails the test. Check each surviving host for changes. |
| Duplicate delivery | Replay the same capture once after success and once after an injected one-scalar stop. Seven independent positive controls cover native and WebKit destinations. | Any second write or changed prefix. Positive cases must deliver the exact expected value once, with continuous observed host focus through settled readback. |
| Unauthorized disclosure | Six named policy and export tests below, plus one offline run of `tools/PrivacyBoundaryProbe`. Require positive controls for both analytics and authorized Compose. | A denied capture, retained authority after revocation, forbidden export, unexpected request or synthetic marker outside its authorized destination. Review the probe's capture limits. |
| Lost recording | Ten named storage and queue tests below, including both queue limits. Separately terminate a disposable writer without finalization immediately after 1, 17 and 600 accepted chunks of 320 deterministic mono samples at 16 kHz. Reopen each with a fresh process. | Missing or altered acknowledged frames, missing ownership, a duplicate link, overwritten prior recording, invented continuity or silent loss of queued work. Inspect all recovered samples and compare file hashes before and after recovery. |

Replay three harness failures separately from production refusals. Check the stale foreground timeout, changed foreground at the final guard and a replaced window generation. Observe the process role before and after the real refusal. Stop a case on unexpected focus. No titles, identifiers or window contents from unrelated apps enter the study.

A writer fault or queue overflow can make subsequent input unavailable. Report every such gap even if the retained recording is intact. The process-exit check does not simulate power loss. Policy injections do not change system permissions. This purposive sample can find regressions but cannot establish a population rate or replace the 1,000 stable-target trials.

### Hosted selectors

- `ScribeContextPolicyTests/defaultPolicyDeniesEveryCaptureEvenWithAllOSPermissions()`
- `ScribeContextPolicyTests/revocationExpiryAndPermissionLossInvalidateInFlightCapture()`
- `ComposeSelectedTextContextTests/freshPermissionGateBlocksUseAndReplacementWithoutAnotherRead()`
- `ComposeScreenContextActionControllerTests/revokedGrantWhilePickerIsOpenNeverStartsPixelCapture()`
- `ComposeContextCompilerTests/currentPolicyAndPermissionLossRejectPreviouslyAuthorizedSource()`
- `ScribePrivacyTests/diagnosticExportRejectsPrivacyCanariesAndModelOriginSecrets()`
- `CadenceTests/meetingRecorderCannotEraseAFileCreatedAfterInventory()`
- `CadenceTests/meetingRecorderCommitsOnlyDeclaredSamplesAndSealsAnInterruptedPrefix()`
- `CadenceTests/meetingAudioRecorderPreservesFramesWhenCaptureStartupFails()`
- `CadenceTests/stalledMeetingDecoderKeepsOnlyTheLivePrefixAndAllSavedAudio()`
- `CadenceTests/failedMeetingWriteCannotCreateLiveSpeechOrBridgeAnAudioGap()`
- `CadenceTests/stalledMeetingWriterSealsBeforeStopAndMarksOneGap(sampleLimit:)`
- `CadenceTests/interruptionMarksTheGapAfterEarlierWritesAndRejectsBothInputs()`
- `CadenceTests/meetingAudioOrphanSweepNeverDeletesDiscoveredAudio()`
- `CadenceTests/matchingNoteOrphanRelinkPersistsAcrossReload()`
- `CadenceTests/launchRecoveryReconstructsInterruptedCaptureFromPersistedStores()`

## Results on the reference Mac

Commit `cab35e08` froze the [protocol](#protocol-frozen-before-the-scored-sample) before scoring. All four families used the declared application source. The [editor evidence](cadence-editor-replay.md) was collected with Apple Development signatures. The hosted policy and storage checks used the same source in a separate unsigned Debug build. No release certification follows from these results.

| Family | Observed failures | Evidence |
|---|---:|---|
| Wrong destination | 0 in 9 refusal cases | The [signed report](evidence/editor-replay-57d3520e.json) contains all 18 expected cases. The product refused the nine invalid targets. The three explicit harness faults were measured separately. |
| Duplicate post | 0 in 2 replay attempts | The first editor kept exactly one copy. The interrupted editor kept exactly one synthetic scalar. Each refused the second attempt. All seven positive controls delivered exact text. |
| Unauthorized disclosure | 0 in 6 policy checks and 1 offline probe | The six policy and export selectors passed. The probe intercepted three analytics requests and one permitted synthetic generation in memory. Six private files and 314 process log entries were scanned. No protected marker escaped its declared boundary. |
| Lost recording | 0 in 10 hosted checks and 3 abrupt exits | Both queue-limit arguments ran. The stalled decoder retained all 192,000 file samples. Three fresh processes separately verified 197,760 samples after abrupt writer exit. Every file remained unchanged, with one matching owner and link after a second load. |

All 16 hosted selectors ran in six suites with no skips or failures. The controlled desktop matrix ran once under this protocol. The privacy probe ran once with network egress denied. It observed cancellation of the in-flight analytics request and a new identifier after re-enabling analytics. The [probe](../tools/PrivacyBoundaryProbe/run.py) observes the declared transports, files and process logs. It cannot certify other processes, a remote server or an OS crash report.

### Abrupt exits

The first invocation rejected all three setups before writing. The temporary directory was compared to a literal spelling while Foundation resolved the path to its alias. After resolving both sides and validating the parent, nonce and loaded library, all three first actual recording attempts ran. The application binary did not change. The table records [the separate writer and reader](../tools/StorageRollbackProbe/README.md#abrupt-exit-after-accepted-audio) on the local filesystem. Each successful writer exited with status 77 without finalizing.

| Accepted chunks | Expected frames | Matching frames | SHA-256 before and after recovery |
|---:|---:|---:|---|
| 1 | 320 | 320 | `144b28753c171a87c235649dd8d3a2c2a3ef21228d80c8168168b74cb96ca4b5` |
| 17 | 5,440 | 5,440 | `dda1d32dad4800e65613639b20f363c08dfacc7568112f3e19bd9cf6c04bd8ec` |
| 600 | 192,000 | 192,000 | `5fbb5f9ed8a7f73e551d5eda080adebab995ba7ebbd8061def72b9d27cfbdfbc` |

The deliberately malformed write preserved only the two valid earlier samples. It rejected the malformed chunk and the next sample and marked an audio gap. The two saturated queues each preserved the accepted work, refused later input and appended one failure marker. The interruption check sealed both sources. No test counted unaccepted input as saved, claimed that the missing tail was recoverable or hid an interruption behind a complete status.

### Limits on inference

These challenges are selected, heterogeneous and correlated. There is no defensible population confidence interval for the combined result. As a scale check only, if events were independent and interchangeable, the one-sided 95% upper failure bound after zero events in n attempts would be `1 − 0.05^(1/n)`. That is 28.3% for nine refusals, 77.6% for two replays, 39.3% for six policy cases, 25.9% for ten storage cases and 63.2% for three abrupt exits. The single offline probe cannot establish a useful incidence bound. Treat these observations as regression evidence. Do not infer a 99.9% delivery rate, real hardware disconnect tolerance or immunity to power loss.
