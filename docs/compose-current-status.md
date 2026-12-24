# Cadence current development status

For work on main, see the [source capability matrix](cadence-capabilities.md), [completion checklist](research/wispr-flow/CADENCE_COMPLETION_CHECKLIST.md) and [Cadence development evidence](cadence-development-evidence.md). It includes a reproducible Compose example, local model results and unresolved desktop failures.

## Current source and remaining roadmap gaps

Use `main` for ongoing work. The historical roadmap below predates these changes. The [capability inventory](cadence-capabilities.md) lists requirements and defaults. The [development evidence](cadence-development-evidence.md) separates implementation from observed results.

| Roadmap | Current entry point | Remaining gap |
| --- | --- | --- |
| U1–U4 | Choose a writing provider in Compose settings or start a local words-only recording from the menu. | No fresh independent comparison establishes a better default. Llama remains experimental. |
| U5–U6 | Review before insertion. History offers clipboard and interrupted-delivery recovery. | The later desktop run passed 13 of 18. Partial TextEdit delivery and end-to-end timing remain open. |
| U7 | Review, compare, edit and undo eligible draft versions. Voice refinement requires a supported local route. | No general cloud voice-refinement entry point. |
| U8–U12 | Opt-in TextEdit selection, saved-document identity and a gated screen review flow support limited context. | No general browser or chat-thread identity, automatic conversation retrieval or cloud screen route. |
| U13–U15 | Use saved-memory commands in the original TextEdit document. Select a project style for one recording. Retry opening a previously approved store in Compose settings. | A project style does not share document facts. Signed restart, recovery and provider adherence still need evidence. |
| U16–U18 | Menu controls, History recovery, Privacy removal during rollback and a separate pending release image are implemented in source. | Full accessibility, app compatibility, packaging rehearsal, signing and distribution approval remain open. |

## October 2, 2026 consolidation baseline

The sections below describe the earlier checkpoint. The [full roadmap](plans/2026-09-22-0042-feat-compose-feature-roadmap-plan.md) describes future scope; [archived evidence](archive/compose-roadmap-history-2026-10-02.md) records historical checks and failures.

## Historical consolidation workspace

Develop in `/Users/darshshah/Documents/My Projects/Coding Projects/Cadence`. The consolidated work is published through `codex/stabilize-cadence`; after its PR is merged, use `main` as the shared baseline and create a `codex/` branch for each new bounded goal. The recovery clone at `/tmp/cadence-compose-git-recovery/Cadence` is an archived, non-development copy.

The original pre-consolidation source is recoverable at `codex/preserve-pre-consolidation-2026-10-02` (`fd35540147847b4f34a324841b595c18c4b14411`). The prior recovery head is preserved at `codex/preserve-recovery-2026-10-02` (`5ee468f68a30900ce89aa6bd9247e4c8a83593b0`). Private snapshots, file reconciliation decisions, verification logs and complete Git bundles are under `/Users/darshshah/.codex/cadence-compose-staging-2026-09-30/evidence/stabilization-2026-10-02/`. Existing unrelated branches and the Calendar worktree are retained.

The original files were compared against the first recovery checkpoint and the latest recovery version. Matching work is retained; earlier policy and test variants are preserved in the snapshot rather than replacing later fixes. Original historical documentation is retained in that snapshot, and the recovery chronology is archived here. The generated Xcode project is rebuilt from `project.yml`.

## Available core behavior

| Feature | Current evidence | Limit |
| --- | --- | --- |
| Local Dictation | Existing WhisperKit capture/transcription/insertion pipeline retained. | Consolidation does not establish every microphone/device condition. |
| Direct Compose using OpenAI | Installed connection and enabled provider observed. Frozen 20-request supported-family reserve yielded 20 useful results, including 18 model generations and two prepared notes. | No universal or novel-family writing-quality claim. |
| Compose review and guarded insertion | 48 focused insertion/context checks and 18 controlled editor cases passed at the preceding checkpoint. Installed Muse retry showed one unsent result exactly matching saved history; user confirmed no foreground jump. | One live Muse trial; automation did not observe microphone capture or the pre-insertion review. |
| TextEdit insertion | Prior single exact editor/history match observed. | That trial's trigger-time foreground behavior remains unconfirmed. This is a historical live-check limitation, not a stabilization blocker. |

## Unfinished previews

Ordinary Dictation and direct Compose remain enabled. Context, memory, conversation-adapter and persistent-memory rollout defaults are off. Explicit existing rollout overrides remain respected. Rollout overrides never grant content capture, retention or transmission: those require their separate consent settings. No new background collection is introduced.

| Roadmap area | Groundwork retained | Remaining delivery |
| --- | --- | --- |
| U1–U4 Writing quality/provider routing | Evaluation exports, direction parsing, meaning guards, provider setup and immutable task budgets. | Broader provider quality and semantic coverage. |
| U5–U6 Insertion/responsiveness | Focus-preserving insertion, duplicate/target guards, timing and presentation tests. | Broader live app coverage and measured end-to-end latency/frame evidence. |
| U7 Voice refinement | Local-provider revision/Undo and stale-version protection. | OpenAI refinement and installed interaction certification. |
| U8–U10 Context capture | Separate consent, TextEdit selection and explicit window/OCR recovery. | Live permission/picker certification, selected rewrite quality and cloud integration. |
| U11 Conversation identity | Saved TextEdit document adapter with isolation checks. | ChatGPT, Codex, Muse and browser conversation adapters. App names or titles are insufficient identity. |
| U12 Grounded replies | Local bounded source compiler and narrow reply/meaning checks. | Real conversation sources, broader grounded output and OpenAI context support. |
| U13 Session memory | Scoped explicit fact commands, correction/expiry/forget and local draft use. | Installed complete voice flow and OpenAI memory use. |
| U14 Saved memory | Encrypted local store, proposals and deletion/correction contracts. | Signed app save/reopen/correct/delete certification. Defaults remain off. |
| U15 Writing preferences | Saved global/TextEdit choices and precedence. | Reliable provider adherence and wider app/project profiles. |
| U16–U17 Quiet controls/app support | Context/fact inspectors and TextEdit pilot. | Installed focus/layout checks and certified additional apps. |
| U18 Release resilience | Feature gates, local evidence and build/install safeguards. | Complete distribution certification and notarization. Local signed builds are not distributable. |

## Stabilization verification

Stabilization and consolidation are complete at runtime source `aed7e29a576757da56e97e7d2d62c0b609b964cb`; subsequent status-only commits do not change the app's source. The Documents checkout is clean and authoritative. Both original and recovery histories are ancestors of this reconciled branch. Eight ignore probes passed; no tracked local configuration or credential pattern was found. XcodeGen regeneration produces no project diff.

- Existing default-flag regression failed before the change, then 56 focused tests passed.
- The broader hosted run passed 1,394 Swift tests in 116 suites plus four XCTest cases with the seven-test keyboard-focus suite excluded. The unexcluded run executed 1,401 Swift tests and failed one assertion because the test app could not become active; it is preserved and is not counted as a full-suite pass.
- The canonical Documents checkout built and passed 85 focused tests across feature flags, repository/privacy contracts, dictation and insertion. All 46 Python checks passed, and the existing privacy-canary scan passed.
- A scoped consolidation code review completed with no actionable findings. No new test harness, feature, provider request or broad runtime refactor was added.
- The canonical source produced a Developer ID signed universal Release with a verified signature. It replaced the same `/Applications/Cadence.app`; source/executable identity, launch, preserved OAuth configuration, enabled OpenAI provider and absence of experimental context/memory controls were verified. One Cadence app remains in Applications. The previous app is backed up privately.

The local app is **not notarized or distributable**. This checkpoint adds no new live microphone/Muse or screen/memory certification; prior live evidence and the TextEdit focus gap remain as recorded above. Private verification and installation reports are in `evidence/stabilization-2026-10-02/`. Large existing orchestrators remain architectural debt; this consolidation does not claim a complete redesign.

## Next work

Stabilization is complete. Feature work remains paused until the next bounded goal is selected. Memory is the user's preferred next area; choose one small goal and one supported workspace after this checkpoint. Keep capture, retention and OpenAI transmission separate, and verify conversation isolation before using facts in drafts. The overnight heartbeat remains paused.
