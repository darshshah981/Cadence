# Cadence development evidence

This review covers `820cb704..798c0874` on `codex/cadence-document-memory`.
The [development mandate](research/wispr-flow/README.md) defines the targets.
The branch built in Debug. The latest changes have no signed application,
installation, notarization or release verification. The installed Release
remains separate. The examples below use synthetic material.

## Finish interrupted dictation

If recognition falls too far behind, Cadence keeps the continuous part
of the recording it could process and marks the transcript as incomplete.
It skips automatic insertion. Open the local copy, choose **Record ending**
and review the new words before choosing **Append**. This changes only the
editable copy. The missing audio cannot be reconstructed.

The [coordinator checks](../CadenceTests/DictationCoordinatorTests.swift)
use simulated audio. They cover recovery and cancellation without measuring
how often a real microphone session encounters an interruption.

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

Keep this branch in development. The [most recent recorded desktop run](../tools/ComposeHeadless/README.md)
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
