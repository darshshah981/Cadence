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
