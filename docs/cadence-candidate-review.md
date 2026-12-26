# Cadence 1.0 (1) technical decision for 1847a498

**Product decision — continue development.** The two-document writing workflow and recovery checks justify keeping the improvements. Exact recovery still depends on the editor. The unresolved focus incident, untested physical routes, missing independent quality study and unmeasured timing targets rule out a completion claim. The 1,000× goal remains an ambition.

**Release decision — withhold this candidate.** The technical review is a no-go. No owner approval, installation, distribution or provider certification follows from this review. Opening upgraded data with the older app can erase recovery information. Keep the matching build and data together. See the [rehearsal and safety procedure](cadence-session-ownership.md#migration-and-rollback).

**Later finding.** The archive and export for `1847a498` contained two legacy diagnostic arguments. One could start the system-audio check from the main app and write its result to a caller-provided path. The other logged a launch token. Both failed the expanded identity check in `ff19651a`. The image was withheld before submission to Apple. Preserve the original observations below as a historical record. The [integrated review](cadence-integrated-review.md) covers the replacement source separately.

## What was frozen

The [local evidence record](evidence/1847a498-local.json) belongs only to `1847a498533404d8c30b7ec7351e7c7ca8f49409` before notarization. The private image was signed with Developer ID. It contains arm64 and x86_64 slices and declares macOS 14.0 as its minimum. Inspection used arm64 macOS 26.6.2 (25G83) and Xcode 27.3 (27C47). Neither an Intel launch nor a macOS 14 launch was observed. The installed 1.0 (1) app still identifies itself as `aed7e29a`.

| Artifact | SHA-256 |
| --- | --- |
| Pending image | `063483618a80d042fc0c1a54a6ea452290d3d8d75b895e39e1160517b5a6ff74` |
| Local evidence record | `5ea6dea28d0ac199a78f679973a4520a049209c86f8b5d2ab7660e7f34a7b7f3` |

The [archive, export and read-only mount](cadence-verification.md#private-signed-candidate-at-1847a498) were checked separately. The export and the mounted app had the same executable and property list. The [signed interface build](cadence-verification.md#signed-interface-result-for-the-private-candidate) passed all 24 fixture cases at `1cd237d7`. That build preceded the [Release launch switch correction](cadence-verification.md#release-launch-switch-isolation). Its pass does not transfer to this candidate. Earlier desktop, model, sleep and VoiceOver observations in the [verification record](cadence-verification.md) are development evidence and carry no release credit here.

This local record cannot replace the [immutable release manifest](adaptive-scribe-release-evidence.md#candidate-identity). The pending image was refused by the collector. A stapled image needs its own digest and fresh verification. Preserve both records.

## Nine release gates

PASS requires the entire named gate on one matching candidate. FAIL records a specific failed check or a required capability known to be absent. NOT RUN means that the whole gate was never exercised. The technical verdict is independent of the collector's initial gate values.

| Gate | Result | Evidence and next action |
| --- | --- | --- |
| Deterministic pull-request checks | NOT RUN | The pinned native run had 1,722 passes, two skips and zero failures. Its focused wrapper passed 558 tests. Repeat the signed desktop, launch and audio checks on this exact revision before promotion. |
| Signed candidate | FAIL | No stapled ticket at inspection. Gatekeeper rejected the disk image and mounted app. Check the accepted image again and run all packaged architectures on minimum and current supported systems. |
| Live OpenAI Direct | NOT RUN | Use only approved synthetic requests through the candidate and record the actual model, recipient and policy date. |
| Live OpenRouter | NOT RUN | Confirm the route and data retention for the selected model with approved synthetic requests. |
| Live DeepSeek | NOT RUN | Score the 72 prescribed drafts and 100 sequential requests. Report refusals and deadline behavior alongside quality and latency. |
| Real applications | FAIL | The production Claude Code signature list is empty. Unknown fields correctly fall back. A certified prompt and Slack style matrix are still required. The Cursor, Terminal and Chrome probes cover narrower scenarios. |
| Accessibility | NOT RUN | The prior signed UI checks passed. They did not establish every keyboard and VoiceOver flow, display, text size, contrast, motion or transparency condition. Xcode also raised 24 main-thread warnings without source lines. |
| Privacy and credentials | NOT RUN | Local evidence was screened below. Full credential lifecycle, live network behavior and independent review of the same Release build remain open. |
| Five workdays of use | NOT RUN | No real-use data is attached. Use aggregate counts only after five days and the required Slack and certified Claude Code activity. |

## Failures carried forward

The earlier native contract failed when evidence assembly moved into its own module. [The corrected rerun](cadence-verification.md#private-signed-candidate-at-1cd237d7) passed. A host permission test also assumed the caller's file-creation mask. The [ordinary-mask rerun and repaired fixture](cadence-verification.md#corrected-candidate-packaging-controls) covered both settings. These repairs preserve the failures in the record.

A [direct downgrade](cadence-verification.md#item-137) lost citation timing, an audio-gap marker and recovery guidance. Only isolated, version-matched restores passed. The behavior of a still-valid draft across a shorter sleep cycle, deliberate permission changes, physical audio changes, unresolved external hosts and historical operator interventions remain open in the ledger.

## Evidence privacy

The first UI evidence bundle was [quarantined](cadence-verification.md#item-135) when compressed diagnostics contained synthetic credential and model markers. It was excluded from the reviewed set. The rerun used isolated fixtures. Only fixed counts, public build information, checksums and closed status values are attached here. No conversation, recording, clipboard, path, credential, personal identifier or live task text is included. This screening is independent of the privacy and credentials gate.

The recursive review covered 200 retained Xcode bundles across successive scans. The last two additions brought the reviewed staging tree to 1,058 files. One interrupted bundle had no readable summary and contributes no pass. The last two scans inspected 24,020 and 2,091 compressed members respectively, including some repeated input. The independent scan of the aggregate record also passed. No claim of complete redaction follows from a fixed-marker scan.

## What stays disabled

[Feature controls](../Cadence/Models/CadenceFeatureFlags.swift) keep screen and selected text, document adapters, saved context and Meetings behind explicit opt-ins. The [production recognizer](../Cadence/Services/WritingEnvironmentRecognizer.swift) has no certified Claude Code signature. The [field-hint policy](../Cadence/Services/ScribeContextPolicy.swift) registers no live reader. The normal decoder cannot join two guesses across a pause. Inspection of both architectures in the archive and export found no Debug fixture switch. Both explicit Compose switches remained present. The corrected full run exercised the default gates, isolated fixture credentials, exact Claude signature requirement, two separate field grants and both pause-reuse cases. No rollout switch changed.

## Next experiment for each target

These are the next observations needed to make a decision. They are not measured outcomes.

| Item | Experiment and decision |
| --- | --- |
| 138–139 | Freeze baseline `1a60cbe4` and the next candidate on one reference Mac with the same OS, language, audio route, configuration and model bytes. Randomize at least 100 warm pairs per path. Report cold trials, failures, abstentions, median, p95 and confidence intervals separately. |
| 140 | Align key, accepted trigger and first visible frame. If p95 exceeds 50 ms, separate dispatch and rendering before changing either. |
| 141 | Match sample peaks to displayed frames. If response exceeds two frames, isolate queueing and display cadence with the writer under load. |
| 142 | Pair 3–10 second clips with independent exact destination reads. Split recognition and delivery if warm release-to-readback p95 exceeds 300 ms. Report longer clips separately. |
| 143–144 | Include correction, review, recovery and abandoned tasks. Identify the largest source of delay and edits if usable time fails to halve or corrections per 1,000 words fall by less than 80%. |
| 145–146 | First reconstruct the intervention and focus failures. Then stratify 1,000 supported stable attempts by app and role and require at least 999 exact first attempts. Separately predeclare adversarial trials and report every unsafe write, duplicate, disclosure and recording loss. Suspend any unsafe path. |
| 147 | Have an independent custodian freeze fresh blind material. Separate meaningful errors, usefulness, fallback and editing. Any critical error blocks promotion. |
| 148 | Profile idle, cold, warm and sustained use. Attribute peak memory, CPU, energy, disk, network traffic and cost to successful tasks and explain idle activity. |
| 149 | Compare authorized alternatives on equivalent inputs and scoring. A missing alternative stays unscored. Separate simulations and live results. |

The [169-item ledger](cadence-169-ledger.md) supplies the outstanding action for every other unmet requirement. The [62-item report](cadence-62-verification.md) tracks the original verification group independently.

## Withheld replacement at bbbb498c

The replacement is a private signed disk image from `bbbb498c5617fdba0184bf8b8c9bab1448a416cc`. Its pre-notarization SHA-256 is `8447a2e02e0225c1d9388e94709e41dc4211df1885fb531eea819661ebaa407d`. The archive and export passed the stricter diagnostic checks on arm64 and x86_64. The read-only mount matched the export, the image was detached, and the disk image digest was unchanged. The [integrated review](cadence-integrated-review.md#verification-at-the-integrated-revision) records the separate Debug results.

There was no stapled ticket. Gatekeeper rejected both the disk image and its mounted app. The collector refused the pending image and created no release manifest. This candidate has no distribution approval.
