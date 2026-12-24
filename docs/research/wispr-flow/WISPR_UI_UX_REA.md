# Wispr Flow — UI/UX Reverse-Engineering Report (REA method)

Target: `/Applications/Wispr Flow.app` v1.6.1898 · Method: REA `rea-web-bundle-recovery`
(cloned sparse to `/tmp/REA_Skill`, skills/rea-core) + `rea-universal-orchestrator` routing
(Web & Bundles → `.asar` unpack, webpack module graph, Electron fuses).

Fidelity: **static bundle analysis only.** No source maps ship (dangling
`sourceMappingURL=index.js.map`, 0 `.map` files), names are minified, and no live
screenshot was taken — pixel claims below are bounded to token/window evidence.

## 1. Preflight & hardening (REA step: inspect_electron_fuses)
- Fuses v1: RunAsNode ✗, EnableNodeCliInspectArguments ✗, NodeOptions env ✗,
  EmbeddedAsarIntegrityValidation ✓, OnlyLoadAppFromAsar ✗, GrantFileProtocolExtraPrivileges ✓
- Renderer: `contextIsolation:true`, `devTools:false` (prod), preload-only bridge (`@zubridge/electron`)
- ASAR unpacked: 1,262 files · `.webpack/main/index.js` 12 MB · 125 numeric shared renderer chunks
  + named entries below · `vendor/index.js` 3.6 MB shared chunk

## 2. Surface map (BrowserWindow evidence from main bundle)
| Surface | Renderer | Chrome / behaviour |
|---|---|---|
| Hub (main app) | `hub/index.js` 7.4 MB | Frameless, hidden titlebar, custom traffic-light position, min-size, white page bg |
| Flow Bar / Status | `status/index.js` 1.7 MB | `transparent, frame:false, alwaysOnTop, type:panel, hiddenInMissionControl` — "Flow Status Indicator" |
| Overlay / panels | `overlay/index.js` 0.8 MB | Same transparent panel factory; click-through preview variant (`setIgnoreMouseEvents(true)`, non-focusable) |
| Context menu | `contextMenu` 1.3 MB | Full-work-area transparent window, menu positioned at cursor ("Flow Context Menu") |
| Scratchpad / Notepad | `scratchpad` 1.4 MB + meeting_recorder 2.9 MB | Frameless, custom traffic lights, split recorder+notes, spellcheck context menu |
| Feature tour | `feature_tour` 1.0 MB | Transparent overlay + separate black dim window at 0.45 opacity (cut-out coachmarks) |
| Accessibility drop | `accessibility_drop` | Bottom-centred transparent panel, non-focusable, click-through — permission drag guidance |
| Inspectors (dev) | `meeting_ax_inspector`, `voiceprint_inspector`, `extensionScreenRecorder` | AX-tree / voiceprint debug UIs inside the prod bundle |

## 3. Flow Bar UX (the core interaction)
- State machine: `RESTING → ACTIVE_PTT / ACTIVE_TOGGLE → PROCESSING → ERROR`, plus
  onboarding/hover-card/meeting-pill sub-states (suppresses clicks during onboarding: `ignoreClicksInOnboarding`)
- Audio-reactive waveform: bars driven by mic level (`--audio-scale`, `--bar-level-gain`,
  `--waveform-bar-width:2px`), spinner→waveform cross-fade, segmented level meter
  (16–18 px segments, `--audio-level-meter-segment-*`, chord/dawn themed variants)
- Movable & persistent: `FlowBarDragged/Dropped`, compact idle window flag, live-hover
  flag, bottom-dock horizontal shift token; meeting pill appears when Notetaker active
- Activation models: hold-to-talk (PTT) vs tap-toggle vs hands-free "Popo"
  (onboarding GIFs: `ptt.gif`, `speak.gif`, `whisper.gif`, `popo.gif` in assets/videos)

## 4. Hub information architecture
Pages found in copy/state: Home, History, Dictionary, Snippets, Style, Meetings,
Calendar, Notes, Onboarding, Settings (+ team/billing/referral variants).
- Style = per-app writing tone (Formal / Casual / Excited…) — "Set how Flow writes
  when you dictate in different apps"; formatting is English-only (disclosed in UI)
- History: raw vs formatted transcript, AI-edit revert, paste-last, retry
  ("Cannot retry while dictating"), feedback, archive/search (⌘K via `cmdk`)
- Editor surface is Lexical (`lexical` + `@lexical/react`) in Scratchpad/Notes

## 5. Visual system
- Fonts: **Figtree** (UI sans, `@wispr/typography`), Google Sans Code / JetBrains Mono (mono),
  EB Garamond (display serif accents); 4× woff2 + 4× ttf hashed files in renderer root
- Tokens (`@wispr/tokens`, CSS vars): two-layer — palette (`--sand-*`, `--dawn-*`,
  `--chord-*`, `--blue-*`, `--vast-*`, `--fathom-*`, `--lumen-*`) aliased to semantic
  (`--neutral-500: var(--sand-950)`, `--background/-secondary/-tertiary`, `--border`, `--card`)
- Colour character: warm paper `#fcfcfb` / ink `#1a1a1a`, purple-pink accent ramp
  `#f0d7ff → #ffbcf2 → #7232a6`, teal `#034f46`; light/dark via `data-theme` +
  `prefers-color-scheme` (app opts out of forced Aqua: `NSRequiresAquaSystemAppearance:false`)
- Components: `@base-ui/react` primitives, `@floating-ui/react` popovers, `lucide-react` icons,
  internal `@wispr/components`; Storybook (a11y/docs/themes addons) in devDeps

## 6. Motion, sound, feedback — the "alive" layer
- `motion` (12.x, ex-Framer Motion): 568 transition / 115 spring mentions in hub bundle
- `lottie-web`: only 2 shipped animations (`celebration.json`, `pulsing_circle.json`) +
  `canvas-confetti` for achievements; celebration system = tips/milestones/team-leaderboard toasts
- Sound packs versioned like software: `assets/sounds/v1…v11.3`, `notifv1/v2`
  (`dictation-start/stop`, `paste`, `achievement`, `popo-lock`, alert/success/error) — mutable (`user.enableSounds`)
- 92 MB assets: 259 images, 103 app logos, 90 illustrations, onboarding/login `.webm` demos
  (`ai_auto_edit`, `many_languages`, `works_in_any_app`), permission-art `.webm`s

## 7. Onboarding & permissions UX
- Funnel with experiment variants (`originalPages` vs `replacementPages`, attribution,
  about-you, product-intent, trial decision, team-invite) — heavy A/B surface
- Permission cards with animated art + drag-the-app guidance
  (`perms:startAppBundleDrag`, AccessibilityDrop window, ProtectionOverrideGuide);
  failure copy is specific: "Permission prompt didn't open / timed out… restart the app"
- Tray-first presence: menu-bar only (`LSUIElement`), tray eye on/off icons; Hub is secondary

## 8. Accessibility & i18n (product UI)
- Hub: 655 `aria-label`, 412 roles; status bar: 44 (ambient, mouse-first by design)
- `i18next` + 100+ locales shipped as `.lproj`; UI-language auto-adopt telemetry present

## Verdict
Wispr's UX bet is **invisible-by-default**: a draggable, audio-reactive pill +
sound/motion micro-feedback, with a conventional settings/history Hub behind it.
The polish cost is visible in the bundle: 92 MB of assets, versioned sound packs,
and a full coachmark/onboarding experiment stack around a ~200 px listening indicator.
