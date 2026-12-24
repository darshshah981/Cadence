# Cadence platform and editor capabilities

This is a source inventory through `546bf5f` on main. No build, installed-app check or release certification covers these changes. The latest recorded desktop matrix passed **13 of 18** cases. A separate TextEdit run left only a prefix. Earlier successes in [the surface record](compose-surface-capabilities.md) describe different checkpoints. See the [failure record](../tools/ComposeHeadless/README.md).

## What runs where

| Capability and entry point | Availability and data path | Requirements and limits |
| --- | --- | --- |
| Dictation by shortcut | Core. WhisperKit transcribes on the Mac. Dictionary corrections, shortcut expansion and formatting run locally. | macOS 14+ is the app target. A compatible speech model must be present for offline recognition. Microphone access is required. Global shortcuts and insertion can require Input Monitoring and Accessibility. |
| Capture and recovery | Optional live captions, pause transcription, original words, incomplete-transcript review and Record ending. The ending is reviewed separately before Append. | Earlier audio that was never captured cannot be recovered. A microphone check and an ending recording share the voice session controls. |
| Compose by shortcut | Enabled in the default feature set. Uses the chosen writing provider, with some locally prepared drafts. Review precedes insertion. | Apple Intelligence requires an eligible Mac, macOS 26+ and a ready model. An unavailable writing model can leave local words-only capture usable. No automatic cloud upgrade is intended. |
| Menu bar → Record words only | Local speech and review without acquiring a writing provider. Use Stop and review, then Copy or Insert. | Still requires speech weights and the recording and target permissions. This mode does not interpret memory commands. |
| Compose → Writing provider | Optional DeepSeek, OpenAI Direct, OpenRouter or advanced endpoint. Provider-bound writing requires connection and explicit configuration. | Network routes can receive speech-derived text, expanded shortcuts, relevant writing directions and literals. Check the actual recipient, model and policy before use. A connection check cannot establish retention or quality. |
| Menu bar → Compose with project style | Opt-in local labels and typed choices under Settings → Compose → Project styles. One recording uses its tone and length instead of automatic profiles. Spoken instructions win. | Uses the configured provider. No selection, screen source or memory lookup for this action. The project name is absent from the prompt. Record Again starts a new action. Remove a style to remove the menu choice. |
| App adaptation and writing defaults | Configured app guidance takes priority over ordinary saved defaults. Otherwise TextEdit choices override global choices per field. Spoken directions override conflicting fields. | A profile is a writing preference. It grants no permission to read an editor or associate two documents. |
| Review, edit and compare | Local draft versions, manual editing, comparison, Undo and copy recovery. Voice refinement requires eligible local generation. | Cloud refinement and universal chat-thread replies are unavailable. Recovery and revisions depend on the current action, version and scope. |
| History and Copy Last | Local storage under the History setting. With history off, the temporary latest result can remain in memory for up to two minutes. | Turning off future history leaves existing entries and external clipboard contents alone. Memory-derived drafts have separate retention restrictions. |
| Selected text and screen context | Preview gates default off. TextEdit selection requires permission and a current selection. The screen review entry requires macOS 15.2+, eligible local generation and an approved capture flow. | Screen Recording access and an eligible surface are separate requirements. OCR support does not imply arbitrary background screen access. No generic cloud screen or memory route. |
| TextEdit session memory | Preview, default off. Explicit commands operate on the verified saved document. Remembering chosen drafts is separately controlled. | Requires context, adapters, memory rollout and consent. No app-wide conversation identity. |
| Saved memory | Additional default-off gate. Encrypted facts require enablement and proposal confirmation. Use in local drafting requires separate consent. Menu bar → Record saved memory command works without a writing provider when the store is open. | Inspect, correct or forget in the same document. Turning access off preserves the store. A paused local draft lasts at most two minutes and never beyond the first supporting expiry. Reopen it only in the original document. |
| Meetings and follow-ups | Experimental Meetings feature, off by default. Local recordings, notes, speaker corrections, playback, cited passages and reviewable follow-ups. | Microphone and system-audio permissions are distinct. Capture, crash recovery, playback and citation accuracy still need signed-device evidence. No automatic send. |
| Calendar | Optional Google Calendar connection uses separately configured desktop OAuth and network access. | A missing OAuth configuration must not block local dictation. Offline use cannot refresh remote events or complete sign-in. |
| Diagnostics | Local timing rows report stage counts. Optional analytics are separate. The first waveform endpoint is a UI update, before physical rendering. | No performance claim from source. Timing samples lack draft text and audio. Provider event categories alone cannot establish a specific model or payload. |
| Other platforms and experiments | This repository targets native macOS. Prior universal binaries do not certify the new source on either architecture. | No shipped Windows, Linux, browser extension or mobile client here. The MLX Llama comparison, simulated editors, fixture screens and evaluation tools are development work. Muse editor evidence does not establish a packaged Muse model. |

## Reading older roadmaps

The [Compose milestones](compose-current-status.md) and older probe results cover individual development checkpoints. The matrix above describes the entry points available in this source. A probe that compiles requests for simulated documents cannot establish a supported integration. There is no general conversation picker, project-wide fact store, cloud voice refinement, automatic meeting send or supported Llama switch. A project style affects one recording. Real editor delivery and Claude Code recognition remain uncertified.

History export can include or omit separate Compose originals. Experimental Meetings adds Cancel during startup, a warning for incomplete recordings and Retry saving changes for in-memory edits. An incomplete file inventory can suspend audio recovery. See [candidate notes](cadence-candidate-notes.md) for user actions.

## Editor delivery

Standard Dictation and Compose post Unicode keyboard events in bounded batches. Dictation can use clipboard-only output or back up text when the target requires it, subject to clipboard ownership. Compose offers explicit Copy. **Require original cursor** makes missing or changed cursor evidence a reason to use Copy. A cursor offset cannot distinguish two strings of equal length. Exact delivery requires independent readback in an authorized session.

| Surface | Target and range evidence | Fallback and unsupported cases |
| --- | --- | --- |
| Saved TextEdit text area | Process identity, pinned Accessibility field and recognition signature where available. Selected replacement has additional source and range checks. Only a verified saved file can identify a document. | Recheck partial delivery. Unsaved, renamed, recreated or ambiguous files need fresh identity. No automatic second write. |
| Slack | Generic field and cursor checks where exposed. Exact app recognition can select a style. | No certified conversation adapter. Respond and Edit coverage remains open. |
| Claude Desktop | Generic insertion. Only a recognized Code prompt is eligible for specialized adaptation. | Chat, Cowork and ambiguous fields should fall back to Other apps. Code signature and false positives remain unverified. |
| Safari, Chrome, WebKit and browser chat | Generic checks depend on the web view exposing a stable field and range. | A URL, window title or browser name cannot establish a thread. Copy when focus or range is uncertain. |
| Cursor, VS Code, JetBrains and other code editors | Generic checks only. App identity alone cannot distinguish editor, terminal, diff or search. | No automatic file or code-context authorization. Inspect formatting, newlines and Unicode before further actions. |
| Codex, ChatGPT, Muse and other desktop composers | Generic checks. With no pinned field, app-only delivery has weaker evidence and can only hand back from Cadence or stay in the original foreground app. | No conversation memory certification. Original-cursor protection requires a range. Prefer Copy when field identity is unclear. |
| Terminal, iTerm, Warp, unknown or protected controls | Secure and known noneditable targets are rejected. Unknown capability gives no Return authority. | No specialized terminal behavior. Never infer command execution from a successful post. Explicit Return in Dictation needs the configured phrase, eligible target and cursor evidence. |

On uncertain delivery, inspect the destination first. Use Copy unsent only with a known boundary. If the boundary is unknown, compare the complete retained text before adding anything. The current implementation cannot recall events already queued by macOS.

## Where to inspect the source

- [Feature gates](../Cadence/Models/CadenceFeatureFlags.swift), [app setup and action routing](../Cadence/App/AppModel.swift), [menu](../Cadence/App/CadenceApp.swift) and [settings](../Cadence/UI/SettingsView.swift)
- [Compose authority](../Cadence/Services/ScribeCoordinator.swift), [editor handoff](../Cadence/Services/ScribeContextService.swift), [Dictation](../Cadence/Services/DictationCoordinator.swift) and [event posting](../Cadence/Services/TextInsertionService.swift)
- [Privacy and retention](privacy.md), [historical evidence](cadence-development-evidence.md) and [open verification gates](research/wispr-flow/CADENCE_COMPLETION_CHECKLIST.md)
