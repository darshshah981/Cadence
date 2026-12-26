# Editor delivery incident review

The [redacted observations](evidence/editor-replay-57d3520e.json) link the original 13/18 report, the signed 18/18 replay and a separate signed TextEdit interruption check. The application was arm64 Debug at `57d3520e` on macOS 26.6.2. The app, two controlled hosts and both runners passed strict signature checks and had the same Apple Development leaf certificate. The checks did not use the installed Cadence app.

## What failed in the original run

The saved report and host binary agree on the host digest. It recorded actual Accessibility trust, 18 results and five failures. The historical [runner](https://github.com/darshshah981/Cadence/blob/871013ca5e662589d7e831c55319ed9fc3f3e20d/CadenceTests/ComposeInsertionIntegrationTests.swift) used a single failure label for several conditions. Its empty runner log gives no finer diagnosis. It did not record a person intervening.

| Original case | Reconstruction | Current observation |
|---|---|---|
| Native Unicode | Focus the plain text view after the multiline case. Deliver `SYNTHETIC café 🌿 東京.` | The independent view observed the exact text once, including after settling. |
| Web Unicode | Focus a WebKit textarea after short plain text. Use the identical Unicode fixture. | The textarea observed the exact text once. No neighbouring control changed. |
| Cursor button | An uncertain custom editor consumed only single-scalar key events. Grouping had produced the wrong value. | The compatibility route delivered one exact short message. |
| Different bundle | A new TextEdit process was opened, then the runner waited for it to be frontmost. The dedicated fixture exists. The confirmation field written immediately before production refusal is absent. | A signed peer replaced the uncontrolled external-app dependency. The original foreground wait timed out on purpose while the peer was active. The separate production refusal left both hosts empty and the peer in front. |
| Recreated window | The old host-identity assertion failed after closing and reopening the window. | A stale generation hit the dedicated guard. The separate production check also refused the old capture. The new field stayed empty. |

The old Unicode guard ran before posting and again after readback. The stored label alone cannot establish the exact invocation, whether any characters arrived then or which condition failed. Both original setups ran unattended in the two new controlled passes. The new report distinguishes ownership, acknowledgement, hidden window, changed generation, changed foreground and unexpected synthetic input. A harness guard never earns credit for production refusal.

## Focus changes

A narrow comparison of system process events with the original synthetic fixture timestamps identified eight transitions to Apple's screen continuity process during the old run. During the different-bundle attempt, TextEdit checked in. About 149 ms later screen continuity acquired the foreground. The window server denied requests for that TextEdit process at about 290 and 420 ms after check-in. Codex acquired the foreground about 1.32 s after check-in. The controlled host next became frontmost about 4.35 s after check-in. No TextEdit foreground grant appeared in that interval. The earlier runner waited four seconds for that grant and failed during setup. These records identify the sequence. They cannot establish what triggered the external apps or assign a particular switch to either Unicode check.

In the matched reproduction, **launching the peer** triggered the foreground notification. A deliberate check of the stale host timed out and the pre-post guard rejected the changed foreground. Only then did the production service receive the stale insertion request. It left the peer frontmost through independent readback. Closing the peer returned focus to the primary host. No activation of another app appeared during any of the seven positive writes. Coverage includes 42 snapshots and the activation notifications delivered between them. Unsampled, unreported transitions remain possible.

The TextEdit probe now lets the initial launch request take effect, raises only an owned window while TextEdit is frontmost and stops on lost focus. It no longer reactivates the app on every 25 ms poll. Returning from the separate review-panel exercise is an explicit operation limited to the probe's own key panel. In the signed interruption run, TextEdit received the frontmost grant immediately after launch. The prior client returned as the disposable editor closed.

## Actual text and timing

TextEdit 1.20 had two documents with the same title. The signed interruption run stopped both insertion and selection replacement at 16 UTF-16 units, checked the exact prefix and unposted remainder, refused replay, delivered a new multilingual sample and checked the final caret and unchanged sibling. Those stops were injected. They do not identify the cause of a past intermittent partial event. An earlier independent signed run on `237a8c15` verified complete insertion, selected-text replacement, identity and scoped recovery.

| Signed replay, one observation per field | Pin / pinned / focus / capability calls | Reader ms | Writer ms | Checkpoint ms | Test guard ms |
|---|---|---:|---:|---:|---:|
| Native short, first post | 1 / 1 / 6 / 4 | 59.447 | 53.910 | 11.823 | 29.108 |
| Native multiline | 1 / 1 / 8 / 6 | 26.101 | 0.603 | 11.682 | 29.891 |
| Native Unicode | 1 / 1 / 6 / 4 | 28.577 | 0.675 | 6.374 | 64.311 |
| Web textarea short | 1 / 1 / 6 / 4 | 38.473 | 0.326 | 5.978 | 61.571 |
| Web textarea Unicode | 1 / 1 / 6 / 4 | 28.529 | 0.144 | 6.630 | 28.833 |
| Web rich text | 1 / 1 / 6 / 4 | 18.658 | 0.163 | 3.440 | 27.562 |
| Web cursor button | 1 / 1 / 6 / 4 | 29.801 | 1.121 | 4.040 | 29.259 |

The monotonic timers cover production reader calls across preparation, capture, verification and insertion. They exclude the harness's independent capability and content checks. Writer time excludes continuation checkpoints. Some reader time falls inside checkpoints, so the columns must not be added. These timings do not measure physical key latency, total Accessibility attribute fetches or a general performance distribution. The preceding exploratory pass needed a second pin for one short WebKit case. Both passes delivered exact text.

## Evidence checks

The [reader](../tools/ComposeTestHost/verify_integration_report.py) requires version 3 for a new pass. It checks all 18 identities, timing and count maps for the seven positive controls, ordered foreground observations, the peer switch and three negative controls. Fourteen offline tests passed. Seven corruptions of the signed report were rejected independently. The archived version 2 replay requires explicit historical mode. Only role labels, case results, source and binary digests, counts and timings are retained here. The private reports retain the underlying evidence.
