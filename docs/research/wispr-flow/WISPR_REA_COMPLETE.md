# Wispr Flow 1.6.1898 — Complete REA Reverse-Engineering Report

Target: `/Applications/Wispr Flow.app` · Bundle `com.electron.wispr-flow` · arm64
Developer ID: Wispr AI INC (`C9VQZ78H85`), hardened runtime, notarized, strict verify ✓
Method: REA skills `rea-web-bundle-recovery`, `rea-universal-orchestrator`,
`rea-binary-disassembly`, `rea-protocol-api-recovery`, `rea-database-storage-recovery`
(cloned to `/tmp/REA_Skill`). Static-first; no user data rows, tokens, or session contents
were read out. Companion docs: `WISPR_UI_UX_REA.md`, `WISPR_FULL_REA.md`.
Artifacts (`/tmp/wispr-re/`): `out/` ASAR extract · `package.json` · `flow_api.proto` +
`flow_api.desc` + `flow_api_pb2.py` (validated) · `proto-schema.json` · `ipc-channels.txt` ·
`feature-flags.txt` · `endpoints.json` · `final-db-schema.json` · `status.pretty.js` · `overlay.pretty.js`.

## 1. Identity & packaging
Electron + webpack (electron-forge), ASAR (145 MB) with integrity fuse on, 1,262 files.
Resources: 906 files (~359 MB incl. symlinked ONNX duplicate) — 221 SVG, 195 JS (migrations),
188 PNG, 91 WAV, 79 JPG, 38 DLL (Jabra, win-only), 7 `.node`, 13 WebM demos.
Fuses: RunAsNode ✗ · NodeCliInspect ✗ · ASAR integrity ✓ · OnlyLoadAppFromAsar ✗ ·
GrantFileProtocolExtraPrivileges ✓. No source maps (dangling references only).

## 2. Process architecture
- **Electron main** (`index.js` 12 MB): window factory (11+ surfaces, all frameless/`panel`),
  dictation + meeting state machines, SQLite (Sequelize/sqlite3), gRPC dictation transport,
  WS fallbacks, sync, auth, billing, MCP/connector orchestration, updater, flags.
- **Renderers** (React 18, Zustand, `@zubridge/electron`): Hub 7.4 MB · vendor 3.6 MB ·
  meeting_recorder 2.9 MB · status (Flow Bar) 1.7 MB · scratchpad/contextMenu/feature_tour/overlay ~1 MB each;
  125 numeric shared chunks; `contextIsolation:true`, prod `devTools:false`, preload-only.
- **Swift Companion** (helper 1.6.1887, arm64 Mach-O):
  event-tap keyboard (Globe/Fn), AX tree/textbox, clipboard snapshot+paste, InputMethodKit insert app,
  ScreenCaptureKit (weak), Vision OCR, CoreBluetooth, `MediaRemoteAdapter`, ~80 classes,
  **125 `*Payload` IPC types** recovered (PasteText, ClipboardSnapshotOutcome, TabStripRowChanged,
  MeetingSpeakerChange, TextBoxInfo, …). Transport: per-user Unix socket (`SyncSocketClient` in logs;
  `socketPathTooLong/socketUnavailable` guards), schema mirrored in TS/Swift/C# by quicktype codegen.
- **Native modules**: `panel_activation.node` (dynamic `setPreventsActivation:` → focus-free panels),
  onnxruntime-node 1.31.1 (45 MB dylib), sqlite3, Jabra connector, win-ca stubs.

## 3. Dictation pipeline (end-to-end)
Globe/Fn (Swift event tap) → Electron → overlay/status UI → mic capture → Opus encode
(`incrementalOpusEncoder.worker`, WAV fallback) → fastText language-ID locally →
`flow_api.v1.TranscriptionService.TranscribeStream` (bidi gRPC; unary `Transcribe` also defined) →
streaming `State{raw_text, formatted_text, candidate_beams, progress}` → Swift paste
(clipboard + ⌘V, AX direct-set, or InputMethod insert; original clipboard restored).
Context sent server-side: app/bundle/URL, textbox before/selected/after, nearest AX text+HTML,
static dictionary (personal/team/starred) + replacements/snippets maps, dynamic vocab
(AX/OCR words, VS Code identifiers/file names), conversation, style config.
`Context.screenshot` is sent **empty**; screenshots go to local History + (opt-in) Aria OCR service.
Response-time breakdown proves external ASR + LLM formatting server-side (`external_asr_time`, `external_llm_time`).

## 4. Protocol (§ validated)
`flow_api.proto` compiles (grpcio-tools), Python round-trip passes. 35 messages, field numbers +
scalar kinds from descriptors; enums name-recovered only. Service:
`Transcribe` + `TranscribeStream(stream Request)→(stream Response)`.
Transports also present: HTTP fallback (`/api/v1/transform/apply[/dynamic]/stream`, `/v1/dictation`),
WS dictation (`wss://<host>/v1/dictation/ws`), env overrides `FLOW_GRPC_URL_OVERRIDE` / `FLOW_WS_DICTATION_URL_OVERRIDE`,
endpoint discovery via `inference-info.wisprflow.com/dictation_url.txt`.

## 5. Meeting Notetaker pipeline
Swift side: system-audio capture (ScreenCaptureKit/CoreAudio), tab-strip/meeting-app detection
(Meet/Teams/Zoom/Slack classes), consent chat paste. Transport: WS
`wss://<host>/api/v1/meetings/transcribe?source&translation_target&relay=1`, PostHog-flag gated relay
(8 s ack → abandon → direct reconnect), offline queue (`UsageOutbox`, `liveTranscriptPendingPush`),
speaker mapping (WeSpeaker ONNX embedding + `speakerMap`), slide capture (`MeetingSlideMedia`, sha256),
summary pipeline (candidate/delivered summaries, feedback), calendar sync + prereads, sharing/folders.

## 6. Data layer (final schema from 195 migrations → `final-db-schema.json`)
26 tables: History (63 cols: asr/formatted/edited/default texts, audio+builtInAudio+opusChunks+screenshot
BLOBs, AX text/HTML, OCR, network/ASR latency, client+content-observation telemetry),
Meetings (60 cols), Notes/NoteVersions/NoteImages, Dictionary, InstructHistory (classifier routing:
provider/model/version/outcomes), Polish (AI edits w/ diff counts), Todos, Automations, Folders/
FolderMeetings (grants/rules/sharingBlocked), CalendarEvents (25 cols), SharedNotes, FlowLensHistory
(chat w/ tools), TranscriptCorrections, UsageOutbox (offline sync), UserContext (polish prompts/writing
samples), UserVoicePreferences, RemoteNotifications, MeetingMedia/SlideMedia (S3 keys+presigned URLs).
Parser caveat: 2 tables' columns under-captured (indentation variants) — counts are lower bounds.

## 7. Network inventory (197 API paths → `endpoints.json`)
Auth: WorkOS **device-code SSE flow** (`auth-api.wisprflow.com`, pinned `device_code` UUIDs,
`/v2/auth`), Supabase migration path (`/api/v1/auth/sessions/migrate`), session in app-support.
Backend (`api/api-east.wisprflow.ai`): dictation, meetings/sync/shared, calendar sync+prereads,
enterprise (invitations/seats/consent notices), folders, contacts dedupe/merge, dictionary team sync,
instruct/polish upload, voice-actions realtime, payments (checkout/subscription-watch WS), referral,
data-export, `/v1/keys/{data-key,decrypt,rekey}` + `/v1/kv` (sync encryption keys),
imports (Fireflies/Zoom/Granola/LinkedIn), Wispr Memory git-like store, Wrapped-2026 insights.
Analytics PostHog (`ph.wisprflow.ai` proxy + us/eu), Sentry Electron+Cocoa, Aria OCR (`aria-web.wispr.ai`),
CDN S3 (`wispr-flow-cdn`, speech models/dictionary stopwords), extensions API on Modal (`*.modal.run`).
Localhost surfaces: `127.0.0.1:8000` (helper?), `:8300` WS (sync socket dev), `:9999`, MCP `http://${host}/mcp`.

## 8. Auth, deep links, extensions
Deep links (`wispr-flow://`): `open[/…]`, `start/stop-hands-free`, `switch-mic`,
`actions/recording/(dictation|notetaker)/(start|stop)?instance=<id>` (instance-gated),
`auth/transfer/success`, `billing/{success,cancel}`, `linkedin/connect/{success,error}`.
Extensions: hosted-extension runtime (`extensionBootstrap.js` 1.7 MB, `/api/v1/internal/extensions/bundle`,
labs token), MCP client + connectors: Slack, Notion, Linear, Gmail, Google (Calendar/Drive/Gmail MCP),
Outlook, Zoom, Fireflies, Granola import, LinkedIn; catalog ~20 tools (Asana, ClickUp, Airtable,
Discord, GitHub, Monday, Calendly, Intercom, Evernote, Teams…). Local MCP server exposed at `/connect/mcp`.

## 9. UI/UX
See `WISPR_UI_UX_REA.md` (surfaces, Flow Bar state machine, design tokens Figtree + sand/dawn/chord/vast
palettes, motion/sound packs v1–v11.3, onboarding/permission funnels, a11y/i18n).
Notetaker/Hub pages: Home, History, Dictionary, Snippets, Style, Meetings, Calendar, Notes, Settings.

## 10. Security posture
✓ Hardened runtime, notarized, strict code-sign passes, ASAR integrity, fuse lockdown,
`contextIsolation`, no private-key/AWS/service-role shapes, token values never printed.
Residual flags: `NSAllowsArbitraryLoads=true`; invocable recording deep links (instance-gated);
165 prod `e2e:*` IPC handlers; env override points (`FLOW_*_OVERRIDE`, `WISPR_FEATURE_FLAG_PAYLOADS`,
`WISPR_AGENT_BRIDGE_TOKEN` name only); auto-update via Squirrel feed (`dl.wisprflow.com`).
Privacy data flows (by design): AX/OCR context + selected text per dictation, optional screenshots→Aria,
audio BLOBs in local History, S3 media w/ presigned URLs, PostHog/Sentry telemetry, synced notes/meetings.

## 11. Completeness matrix
| Area | Coverage | Gaps |
|---|---|---|
| Packaging/fuses/signing | Complete (static) | — |
| Electron module/IPC graph | Complete (static) | Zubridge store schemas only partially typed |
| UI/UX static | Complete | No live screenshots (fuse-blocked debug; screen capture avoided) |
| Dictation proto | Complete + compiled | Enum numeric values; server auth flow not exercised |
| Network APIs | Inventory complete (197 paths) | Request/response bodies not fuzzed (no credentials used) |
| DB schema | ~95% (2 tables under-parsed) | Column types for late migrations approximate |
| Swift helper | Class + 125 payload types | Socket framing bytes not captured live |
| Auth | Flow mapped (WorkOS device-code) | Token endpoints not called |
| Native modules | Complete inventory | panel_activation internals = strings-level only |
| Server side | Out of scope (not shipped) | ASR/LLM, sync, billing logic inferred from client contracts only |
