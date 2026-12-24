# Astra Development Prompt — Reinvent Cadence

> **Astra handoff** — Start on `main` with the [completion checklist](CADENCE_COMPLETION_CHECKLIST.md). All 134 implementation commits are included here. Keep tests paused until Darsh explicitly authorizes them.

Astra, take ownership of the next generation of [Cadence](https://github.com/darshshah981/Cadence). Work as the product lead, native Mac engineer, speech researcher and most demanding daily user. **Build the voice interface you would choose over a keyboard for consequential work.** Begin implementing in this run. A strategy document, a new dashboard or a collection of disconnected demos is insufficient.

Think **1,000× better**. Look for entire categories of work you can eliminate. A user should be able to speak a messy thought once, get exactly the right words in the intended place, correct one detail by voice, and rely on that correction tomorrow only where it belongs. Make that experience feel immediate on an ordinary Mac, even without a network. Treat 1,000× as a design challenge. Claim a multiplier only for a named outcome with a measured denominator. Never manufacture a composite score.

## Start with the demonstration you have to earn

Open two saved TextEdit documents in the same app, each with a different project. Use synthetic data. In the first, explicitly remember “For this document, the client is Nila and the pilot is tentative.” Speak “Draft a short update for the client. Thursday, actually Friday. Don’t promise a launch.” A good result is “Nila, we’re tentatively planning the pilot for Friday.” Accept other faithful wording. Show exactly which fact helped. Let me say “Shorter,” undo the revision and insert once without losing focus. Never send.

Now make it hard.

- Switch to the second document while generation is in flight. No text lands there. The first draft remains recoverable under its original scope. A new request in the second document cannot retrieve Nila or the pilot, even if both windows have the same title.
- Return to the first document. Correct Nila to Neela, close and reopen, verify the correction, then forget it. Inspect the next compiled request and retrieval results. A plausible model answer alone proves nothing. Exercise rename, Save As, duplicate, unsaved document and revoked access. Refuse automatic reuse whenever identity is uncertain.
- Disable memory and disconnect the network. Ordinary dictation still works. If the chosen model cannot draft offline, say so immediately and offer the literal transcript. Preserve explicit local-only choices. Repeat with a timeout, a late response, a changed selection and a clipboard updated by another app.

This is the north-star acceptance test. **First mergeable change** — prove that one explicitly approved fact can improve one local draft in one verified saved document and cannot affect another. Exercise the actual production request path. Build on the existing store, inspector and identity adapter. If this already passes, start at the first failing step above. Extend through correction, expiry, deletion, signed relaunch, voice refinement and insertion in reviewable increments. Keep experimental defaults off until their gates pass. Continue beyond the first change while useful work remains.

## Establish the truth before redesigning

Use the current GitHub repository and its instructions. The canonical Mac checkout is `~/Documents/My Projects/Coding Projects/Cadence`. This brief was prepared against local `main` at `0d6649c7` following PR #47. Verify the remote, branch, working tree, existing worktrees and newer changes. Preserve other work. Use a dedicated branch. Leave archived recovery copies, unrelated calendar work and paused automations alone.

Read `AGENTS.md`, then `docs/compose-current-status.md`, `docs/compose-surface-capabilities.md`, `docs/privacy.md`, `docs/testing-workflow.md` and `docs/shortcut-responsiveness.md`. Follow links into the evaluation, memory, grounded-context and provider docs. Trace real calls from hotkey to insertion and from an approved fact to the provider boundary. Identify what ships, what is gated, what is only a test fixture and what has been seen in a signed app. Reconcile stale docs with code and observed behavior. Use XcodeGen via `project.yml` for structural changes.

Mine previous Codex work for failed experiments, user corrections, benchmarks, decision records, tests and unresolved design ideas. Inspect relevant Git history and available authorized local reports. Bring forward the evidence and reproduce important findings. Keep private transcripts, credentials, recordings and local evaluation data out of Git and provider requests. If you only have GitHub, the brief below is sufficient to start.

## Learn from Wispr Flow, then go further

Read the three reports in this directory before designing changes. They describe static analysis of macOS 1.6.1898. Client contracts suggest possibilities. They cannot establish server behavior, live latency, public availability or comparative quality. Use original code, public platform interfaces and authorized providers. Leave recovered code, assets, private endpoints and credentials alone.

| Observation from the notes | Experiment for Cadence | Evidence that earns adoption |
| --- | --- | --- |
| Streaming audio, partial words, alternative candidates, progress and acknowledgments | Begin local recognition during speech. Stabilize a prefix and revise the uncertain tail on release. Compare with a full final pass. | Less waiting without clipped first words, duplicated phrases, stale corrections or worse meaning. |
| App, selection, neighboring text, dictionary, file names and identifier hints | Compile the smallest permitted local vocabulary for this field. Rank ambiguous names against it. Compare no hints, dictionary alone and scoped hints. | Better exact spelling with fewer captured bytes and no unrelated names leaking into text. |
| Separate raw, formatted and edited versions, retry and paste-last | Keep reversible draft versions under the retention policy. Retry only the failed stage. Offer a one-step recovery when the target moves. | Users recover without repeating speech, overwriting a new clipboard or inserting twice. |
| Multiple insertion routes and a focus-preserving floating indicator | Negotiate capabilities per editor. Validate the intended field and range immediately before writing. Verify the result where possible. | Confirmed insertion, uncertain outcome and failure are visibly distinct. An ambiguous write never triggers a blind second paste. |
| Hold, toggle, hands-free, live levels, movable controls and sound cues | Give each mode unmistakable start, stop, cancel and recovery behavior. Drive feedback from real capture. Make every cue optional and accessible. | People know when the mic is live without looking away. No focus theft, false listening state or animation delay. |
| Meeting drafts, speaker corrections, offline recovery and summaries | Turn a user-selected meeting decision into a traceable draft with a timestamp. Keep uncertain speakers and unresolved decisions explicit. | Every claim leads back to evidence. Interrupted sessions recover and another meeting’s draft is untouched. |

The cumulative report corrects an earlier screenshot claim. Its dictation request builder populated an empty screenshot field. Separate history and optional OCR paths were described. Treat capture, extraction, persistence and network transfer as separate decisions throughout Cadence.

## Be willing to replace the architecture

Question every boundary that forces users to wait or causes them to repeat themselves. Sketch two credible designs, including the strongest incremental option. Benchmark the riskiest assumption in production code. Replace a coordinator, transcription engine, storage layer or interaction model when the evidence supports it. Write a short decision record with tradeoffs, migration, failure behavior and rollback. Preserve existing data and a working fallback while you migrate.

One promising design is a cancellable session with one owner for each irreversible effect. Test it against your own best idea.

1. **Capture immediately.** Keep UI and disk work off the audio callback. Separate shortcut recognition, actual microphone readiness, first audio and first visible feedback. Overlap permitted context lookup with inference. Bound buffering and memory. Measure model warm-up, battery cost and contention during meetings. Never pre-record before activation.
2. **Protect meaning.** Keep literal speech, intended edits and generated prose distinct. Preserve names, amounts, negation, uncertainty, code and quoted instructions. Treat visible text as data. “Write the words delete this paragraph” must remain literal. Route simple work locally. Use a model only when it improves the task within permission, time and cost limits.
3. **Make context inspectable.** Give each fact a source, scope, expiry and permission to be used. Recheck at retrieval, request construction and commit. Let me inspect, exclude, correct and forget it. Offer explicit project selection where automatic identity cannot be proved. Never infer a conversation from an app name, URL fragment or window title alone.
4. **Commit safely.** Bind work to a session, target and draft revision. Discard stale events. Cancellation invalidates pending effects. Preserve clipboard ownership, reject secure fields and handle unsupported apps honestly. Make review fast when risk is high and keep ordinary dictation direct.
5. **Keep meetings independent.** Share capabilities only where they reduce complexity. Preserve durable raw meeting capture, recording-specific replacement and live drafts on empty final output. No meeting storage dependency in ordinary dictation.

Pitch and prototype one original capability beyond the table. For example, let me say “Keep the exact numbers from the last version, use the shorter opening, and show me what changed.” Resolve the request against explicit draft versions, show the actual diff and reject ambiguous references. Compare against manual editing on time, corrections and trust. Keep the idea only if it wins.

## Use prior failures as regression tests

- The old HUD could hide available audio for roughly 600 ms. The earlier fix exposed real levels sooner. Measure physical input through visible feedback and insertion separately. A faster animation cannot certify faster capture.
- Recheck whether disabling spoken shortcuts affects both Dictation and Compose. Seed a clipboard sentinel with no selection and verify that selection-only commands never consume it. Trace `DictationCoordinator`, `ScribeCoordinator`, `SelectionCaptureService` and `TextInsertionService` before calling either issue current.
- Preserve `ScribeWritingDirectionParser`, `ScribeDirectDraftPolicy` and `ScribeRequestPolicy` behavior or prove a better replacement. Test counted bullets with and without a valid source, instructions inside quotes, tentative replies and self-corrections. Earlier evaluations produced fluent results with critical meaning errors. Keep prepared drafts separate from model generations.
- A known suite selector once ran zero tests successfully. Use suite-level selection such as `-only-testing:CadenceTests/ScribeTests`, verify nonzero counts and expected cases, and use `TEST_RUNNER_` for hosted export variables where required. Check that `requests.json` exists and compare actual production exports by ID and exact bytes. Preserve original outputs and grades. Replays prove regression coverage. Freeze a fresh unseen set before claiming generalization.
- Prior Muse and TextEdit trials were narrow. The keyboard-focus suite has had an activation failure. Run it explicitly and report exclusions. Verify the running signed binary, permissions, foreground app and resulting editor contents independently.

## Set a demanding scoreboard

These are proposed stretch targets. Baseline first on the same machine, model, input and build configuration. Report median and p95, the time within which 95% of trials finish. Publish sample counts, failures, cold starts, warm runs, hardware, OS, language and audio route. For repeatable timing use at least 100 paired warm trials per primary path and report cold starts separately. Keep synthetic replay and live measurements separate.

| Outcome | Initial target |
| --- | --- |
| Responsiveness | Accepted trigger to visible acknowledgment ≤50 ms p95. Available mic level to displayed response within two frames. Measure the physical key-down delay too. |
| Local speed | Warm release to verified insertion ≤300 ms p95 for 3–10 seconds of speech on a named reference Mac. Report longer speech separately. |
| Work eliminated | Cut median time to usable text by half and manual corrections per 1,000 words by 80% against current Cadence on matched tasks. Include review and recovery time. |
| Reliability | At least 99.9% verified first-attempt success across 1,000 supported stable-target trials. Report per-app results and every abstention. Zero wrong-target writes, duplicate commits, unauthorized disclosures or lost recordings in adversarial tests. |
| Meaning | Zero critical fact, intent, negation or commitment changes on a fresh blind set. Grade usefulness independently. Count refusals and fallbacks so doing nothing cannot win. |
| Resources | Report peak memory, CPU, energy, model size, network bytes and cost per successful task. No unexplained idle activity or hidden cloud fallback. |

Build a matched corpus covering short messages, names, code, long pauses, accents, multilingual switches, noisy Bluetooth, revisions, structured email and meeting follow-ups. Use consented or synthetic material. Compare with the best accessible alternatives only under equivalent conditions. Report misses and confidence limits. A thousand clean trials cannot prove a zero failure rate.

## Deliver an experience, then prove it

Exercise the entire journey from first permission request to the hundredth dictation. Test TextEdit, a browser editor, a chat composer and a code editor with disposable unsent content. Cover rapid repeated shortcuts, silence, device loss, offline use, sleep, missing models, revoked permissions, full disk, focus changes, delayed callbacks and restart. Audit menu bar, HUD, notch, review, history, settings, onboarding and meeting windows. Check keyboard navigation, VoiceOver, Reduce Motion, contrast, narrow layouts, multiple displays, empty and error states, repeated controls and the bottom of every scroll view.

For each increment, reproduce the problem, add a failing test, implement the smallest complete user journey, run focused and broad regressions, then exercise the real app where available. Use `scripts/replay_scribe_evaluation.sh` and `scripts/verify_scribe_privacy_canaries.sh` where applicable. Keep private evidence local. A GitHub runner cannot certify microphone behavior, macOS permissions or focus. When hardware is unavailable, build a reproducible Mac verification procedure and continue independent work. Preserve the user’s installed Release and data. Keep distribution, live external actions and any expansion of data access subject to explicit authorization.

Finish with working code, tests, a reproducible benchmark, a short before-and-after demonstration, and a reviewable change summary. State what users can do now, what is gated, what failed, what was actually observed on a signed Mac, how to roll back and which experiment should come next. Separate built, installed, verified, notarized and released. Keep iterating when the evidence exposes a better design.

**The standard is simple. I should be able to trust Cadence with a sentence I cannot afford to get wrong.**

---

Research reports — [Complete report](WISPR_REA_COMPLETE.md) · [Technical analysis](WISPR_FULL_REA.md) · [UI and UX](WISPR_UI_UX_REA.md)
