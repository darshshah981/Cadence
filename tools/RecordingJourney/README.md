# Checking recording startup in the signed app

Use a separate development-signed Debug build in a disposable macOS session. The exact fixture flag and a fresh UUID enable the extra controls. A Release build has no probe menu.

```sh
open -n "/path/to/Cadence Debug.app" --args --scribe-fixture settings --recording-journey "$(uuidgen)"
```

Keep the fixture separate from a personal account. It uses the normal application, menu, startup task, dashboard and review controls. Its editor target cannot insert. A local mock produces the same first draft and refinement each time. The default input is synthetic and no microphone permission is required.

1. Open the Cadence menu. Choose **Probe start permission**, reopen the menu and confirm that it offers **Cancel recording startup**. The fixture counters should show zero starts and zero stops. The menu and status item should be idle.
2. Use **Cancel recording startup**. Reopen the menu and confirm the cancellation count advanced and **Record words only…** returned. Repeat with **target**, **provider** and **speech**. Each wait is inside the corresponding dependency. It also times out without starting capture.
3. Choose **Probe start ready**. The menu and status item should show **Recording Compose**. Choose **Probe replay old cancel** and confirm the current capture remains active. **Stop and review** should leave one start, one stop and a draft.
4. With VoiceOver enabled on the fixture, focus **Refine**, **Stop and refine**, **Undo** and **Redo** in turn. Check the spoken name and press Space. A successful revision exposes Undo. Undo exposes Redo, and Redo restores the revised version.

The optional `--live-builtin-input` switch requires separate permission for live microphone checks. It refuses an unapproved microphone or a different default input. This mode counts callbacks and uses levels from a real capture. It drops microphone samples at the callback and supplies silent buffers to the fixed transcript fixture. It cannot establish transcription accuracy. Stop a live take before leaving the screen. Do not use this mode for a test of consent or outbound provider traffic.

## Session interruption

Use a current Debug build for testing with an existing microphone grant and built-in input and output. Set `CADENCE_INTEGRATION_DERIVED_DATA` to its Derived Data directory. Run `tools/RecordingJourney/session-boundary.sh --rehearse` first. It plays silence from a disposable audio file and uses private notifications. The separate microphone helper drops room audio inside the callback. It reports counts, never speech.

Only during an approved attended session, run the same script with `--observe` and wait for **Both checks are ready**. Choose Sleep immediately, wake and unlock after 20–30 seconds, then wait for both results. The script cannot initiate sleep or change permissions. The audio check stops waiting after nine seconds if sleep does not begin. The open review uses a 12-second retry delay and the held draft has its own two-minute lifetime. A screen lock, a rehearsal or a zero-test run cannot substitute for the two workspace notifications.
