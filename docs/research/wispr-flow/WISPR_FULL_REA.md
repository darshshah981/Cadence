# Wispr Flow 1.6.1898 — Cumulative REA Report

Method: REA `rea-web-bundle-recovery` + `rea-universal-orchestrator` routing
(cloned sparse `skills/rea-core` → `/tmp/REA_Skill`). Static analysis only;
no user rows dumped (SQLite schema taken from migrations, not the live DB),
no tokens/keys reproduced (shapes counted only), no source maps exist to trust.

Artifacts in `/tmp/wispr-re/`: `out/` (ASAR extract), `asar-list.txt`,
`package.json`, `ipc-channels.txt`, `proto-types.txt`, `proto-schema.json`,
`overlay.pretty.js`, `status.pretty.js` (35k lines), `WISPR_UI_UX_REA.md`.

## 1. IPC architecture
- 165 literal `ipcMain.handle` (almost all `e2e:*` test/diagnostic hooks: auth state,
  calendar seeding, meeting DB, audio graph, helper messages — shipped in prod, inert unless driven)
- ~1,000 typed colon channels via `@zubridge/electron` store dispatch (`zubridge:dispatch/core/windows`),
  grouped: `meetingRecorder` 192 · `status` 45 · `hub` 41 · `featureTour` 35 · `media` 32 ·
  `scratchpad` 32 · `teams` 28 · `folder` 25 · `wisprMemory` 22 · `contextMenu` 21 · …
- Notable: `media:startMeeting{ Mic,System }Capture`, `status:{setIndicatorState,popo,playPasteSound}`,
  `meetingRecorder:requestMeeting{Start,Stop}`, `wisprMemory:{search,grep,getTree,getBlame}` —
  a git-like memory store UI; `extensionSettings:*` for hosted extensions (MCP connectors)

## 2. gRPC / protobuf (`flow_api.v1`, 35 messages parsed with field numbers → `proto-schema.json`)
Service: `TranscriptionService` — `Transcribe` (unary) + `TranscribeStream` (**bidi streaming**).
Request stream: `Request{1:init, 2:context, 3:payload, 4:commit(enum), 5:proxy_received_timestamp}`
- `Init{metadata, preferences, state}` — `Metadata{1:user_id, 2:session_id, 3:request_id(uuid),
  4:audio_encoding(enum), 5:environment(enum), 6:client{name,platform,version{major,minor,patch}}, …}`
- `Context{app{name,bundle_id,url,type}, textbox{contents,before,selected,after},
  vocabulary{static{dictionary personal/team/starred}, dynamic{ax,ocr,variable_names,file_names}},
  user_identifier, content_text/html, screenshot(bytes), conversation{participants,ChatMessage[]}}`
  → the server sees **selected text, surrounding textbox, and page AX+OCR**; `screenshot` bytes are
  built **empty** in the dictation stream (see §7 correction — screenshots go to a separate Aria OCR service + local History)
- `Payload{audio_packets | audio_file}` (Opus packets or WAV fallback)
- `Response{result, state, all_states[], heartbeat}` — `State{progress{transcriber,formatter,
  post_processing}, raw_text, formatted_text, confidence, candidate_beams[7 fields incl. word_alignments],
  audio_snr/volume}` (streaming partials + N-best candidates, not just final text)
- `Response.Time` splits server latency: transcribe / format / post_process / **external_asr_time /
  external_llm_time** — confirms ASR+LLM are external server-side services
- Also: `Heartbeat{audio_received_seconds, commit_ack}`, `SkipAhead{position:duration}`,
  `Preferences{language, replacements+snippets (personal/team maps), style_config{general_style
  {personal,work,email,other}, override_style, tagging(slack), signature, editing_strength}}`

## 3. Local storage (195 plain-JS migrations, 2024-05 → 2026-12, Sequelize/SQLite)
Tables: `History, Dictionary, Notes, NoteVersions, NoteImages, Meetings, MeetingVersions,
CalendarEvents, Polish, InstructHistory, InstructChatSession, Todos, Automations, Folders,
FolderMeetings, SharedNotes, TranscriptCorrections, UserContext, UserVoicePreferences,
RemoteNotifications, FlowLensHistory, UsageOutbox, MeetingMedia, MeetingSlideMedia, Links(dropped)`
- Original `History` (2024-05): `asrText, formattedText, editedText, audio BLOB, screenshot BLOB,
  additionalContext JSON, app, url` — **audio + screenshots retained locally by design**
- Evolution visible in migration names: tone-matching → AX text/html → Opus chunks → meetings
  speaker-assignment edits → folders/sharing grants → usage outbox (offline sync queue)

## 4. Native side
- **Swift Companion** (`…/swift-helper-app-dist/`, arm64, hardened runtime, same Developer ID):
  ~80 `Wispr_Flow` classes from symbols — `KeyboardService, IPCClient, DelayedClipboardProvider,
  PasteEchoLog, AXTargetScheduler, SelectionWatcher, TabStripMonitor, ConferenceWindowMonitor,
  MeetingTabScanner, SlideTextReader`; links `ScreenCaptureKit` (weak), `Vision` (OCR),
  `CoreBluetooth`, `MediaRemoteAdapter.framework` (own, for Now Playing/meeting audio)
- **WisprInputMethod.app**: InputMethodKit insert route (typing without clipboard in some apps)
- **`panel_activation.node`**: N-API module that dynamically resolves
  `-[NSWindow setPreventsActivation:]` via ObjC runtime → Flow Bar panels never steal focus
- `node_sqlite3.node` (stock), `onnxruntime-node`, `crypt32-*.node` stubs (win-ca, unused on mac),
  Jabra device connector (headset button integration)

## 5. Security posture (REA checklist, evidence-bounded)
- ✓ Developer ID `Wispr AI INC (C9VQZ78H85)`, hardened runtime (0x10000), notarization stapled,
  `codesign --verify --strict` passes; ASAR integrity fuse on; RunAsNode/inspect fuses off;
  renderer `contextIsolation:true`, `devTools:false`; 0 private-key/AWS-key shapes, 0 `service_role`
- ⚠ `NSAppTransportSecurity.NSAllowsArbitraryLoads = true` (Info.plist)
- ⚠ `wispr-flow://actions/recording/(dictation|notetaker)/(start|stop)?instance=<id>` deep links:
  any app/site can invoke the scheme; gated by an `instance` parameter (value not reproduced)
- ⚠ 165 `e2e:*` IPC handlers ship in prod main (auth clearing, DB seeding) — gated by env in practice, worth a vendor question
- Env surface: `FLOW_GRPC_URL_OVERRIDE`, `FLOW_WS_DICTATION_URL_OVERRIDE`, `WISPR_AGENT_BRIDGE_TOKEN`
  (name only), `WISPR_HELPER_*` — local override points exist by design
- Auto-update via Electron `autoUpdater.setFeedURL` (Squirrel); host `dl.wisprflow.com`
- Privacy-relevant data flows (by design, disclosed here for accuracy): screenshots + AX/OCR context
  in every dictation `Context`; audio BLOBs in local `History`; PostHog + Sentry telemetry

## 6. UI/UX
See `WISPR_UI_UX_REA.md`. Addendum from beautified `status` bundle: Flow Bar styling is
dark-pill-first (`--vast-950/900` ×72/59 uses, `--shade-white/black`, accent `--lumen-400`,
`--dawn-500`), spring easing tokens (`--spring-easing`), 542 hashed `@keyframes` across shared
chunks; components: Waveform (+Frozen/Dimmed/Hover/Fade states), HoverCard, MeetingPill,
MoveHint; events FlowBarDragged/Dropped/LiveHover/MeetingPillHovered.

## 7. Probe results (round 2)
- **Validated `.proto`**: `flow_api.proto` generated from descriptors (`gen_proto.py`),
  compiled with `grpcio-tools` protoc → `flow_api.desc` + `flow_api_pb2.py`;
  Python round-trip of `Request{Init{user_id}, Payload{audio_packets}, commit}` passes.
  All 35 messages resolved (0 unresolved); enum *names* recovered, numeric values unverified.
  Not connected to any Wispr endpoint (requires account auth) — schema artifact only.
- **NotetakerLiveRelay = WebSocket, not gRPC**: `wss://<api-host>/api/v1/meetings/transcribe?source=…&translation_target=…&relay=1`,
  feature-flag gated (`NotetakerLiveRelayService`), 8 s relay-ack timeout with
  `abandonRelay()` fallback (drops routing cookies, reconnects direct). Dictation WS fallback
  is `wss://<host>/v1/dictation/ws?accessToken=…`. (Supabase *Edge Function* relay is a separate path.)
- **Screenshot correction**: gRPC `Context.screenshot` is constructed as an **empty** `Uint8Array`
  in the dictation stream builder. Screenshots are instead (a) saved into local `History.screenshot`,
  and (b) when prefs `shouldOCRScreenCapture && useAxContext`, sent to
  `AriaWebClient.extractProperNounsFromScreenCapture` (aria-web service) whose comma-split
  proper nouns feed `DynamicVocabulary.screen_content_ocr`. VS Code variable/file names likewise
  feed `DynamicVocabulary` fields.
- **Logs (metadata only, no content read out)**: `~/Library/Logs/Wispr Flow/{main.log 588 KB/8.6k lines,
  main.old.log 1.0 MB, accessibility.log 2.2 MB/21.8k lines}`. Top tags: main —
  Keyboard Service, SyncSocketClient, Status Indicator, AudioInterruption, Dictation Tracing;
  accessibility — Volume Manager, FocusChangeDetector, FocusMode, AudioInterruptionMonitor.
- **Feature flags = PostHog**: fetched via `ph.wisprflow.ai` proxy, persisted to disk cache
  (`config.json` → `prefs.cache.*`, incl. `pricingExperiment`), seeded defaults in bundle,
  overridable via `WISPR_FEATURE_FLAG_PAYLOADS` / `FEATURE_FLAG_OVERRIDES`. Helper also has a
  `FeatureFlagCache` (Swift) mirroring the same flags.

## 8. Open questions
1. Dynamic: launch with `--remote-debugging-port` is fuse-blocked; observe via `log stream` + helper logs instead
2. Aria OCR endpoint contract (request shape for `extractProperNounsFromScreenCapture`)
3. Enum numeric values for `flow_api.v1` enums (recoverable only from wire capture or server echo)
