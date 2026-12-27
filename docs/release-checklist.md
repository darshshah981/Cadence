# GitHub Release Checklist

Packaging requires the same clean Git revision at entry, after archive, after export and before submission. The default output folder retains earlier standard artifacts in a private `Previous.*` subdirectory. Allow space for both copies. Choose unused output paths for custom or linked destinations. Record the printed source ID and final disk image SHA-256 in the candidate manifest. These safeguards still require rehearsal on disposable output directories.


Cadence is distributed through GitHub Releases as a production macOS app.

## Rollback prerequisite

Before changing versions, follow the [rehearsed rollback procedure](cadence-session-ownership.md#migration-and-rollback). Older builds can silently rewrite schema-1 meeting files and History. Preserve version-matched snapshots and prove that the previous build can open its own copy without losing data. Block a direct downgrade onto upgraded stores.

## Artifact

Upload only:

```text
Build/Release/Cadence.dmg
```

A local rehearsal with `--skip-notarization` creates a signed image at `Candidate.*/Cadence-pending.dmg` and skips Apple submission. A failed submission or validation can also leave a pending image. Never rename or distribute one. Use the release path only after a successful packaging run and match the source ID and image digest to the approved evidence.

Do not upload:

```text
Cadence Debug.app
Cadence Debug.dmg
Build/DerivedData
```

## Build

Create the release DMG:

```zsh
scripts/package_release.sh
```

The script must:

- Archive the Release configuration.
- Verify the exact app identity and source commit in the archive before export.
- Export `Cadence.app` and repeat that read-only check before packaging.
- Use the same valid Developer ID Application identity for the exported app and its timestamped disk image. Require the expected team, Developer ID certificate and distinct app and image identifiers.
- Submit to Apple notarization.
- Staple and validate the notarization ticket.
- Verify the stapled image signature again. Check Gatekeeper against the primary image signature, recheck the source revision and promote only the accepted image without overwriting another output.

Apple documents [signing the disk image](https://developer.apple.com/documentation/xcode/packaging-mac-software-for-distribution) and [assessing its primary signature](https://developer.apple.com/library/archive/technotes/tn2206/_index.html). An app inside a disk image and its containing image have separate signatures.

## Inspect a local build without launching it

Use the full source commit recorded at build time. The app must have the
Release name, identifier, executable and package type. A missing or unknown
commit fails the check. Rebuild a mismatched candidate from the intended
clean checkout. Editing a signed app's property list can invalidate the
signature and cannot establish which source produced its executable.

```zsh
scripts/verify_release_identity.sh "$APP_PATH" "$EXPECTED_COMMIT"
```

This command reads the bundle without launching, signing or installing it.
An unsigned optimized build can pass this check. Distribution still requires
the separate signing, notarization and Gatekeeper checks above.

## Keyboard shortcuts after an upgrade

CI checks the current Xcode result bundle with
`python3 scripts/verify_shortcut_results.py <current-test-run.xcresult>`.
It fails on skipped or missing shortcut cases. The tests replay events inside
the test host with fake audio. They cannot establish delivery from a Mac keyboard.

Before reporting that shortcuts work on an installed candidate, verify the following on that Mac.

- [ ] Match the running executable and source commit to the signed app in Applications. Check that only one release copy is running and the previous shortcut settings remain intact.
- [ ] With another app active, hold and release the saved Dictation shortcut. Confirm the recording indicator appears once, stops on release, and a short synthetic phrase arrives once in a disposable document.
- [ ] Repeat for Compose. Confirm one recording, a clean stop, and one review. Discard the test draft.
- [ ] Start editing a shortcut, then switch apps without saving. Try both shortcuts again. Repeat after sleep and wake. Check the configured left or right keys.
- [ ] In the Cadence menu bar, open **Keyboard shortcuts**. Check each reported press and release against what actually happened. Choose **Reconnect shortcuts** and try again. The saved combinations must be unchanged.

Record each result, including any deferred steps. A connected listener, a
visible indicator, and delivered text establish different things. Keep the
evidence free of keys, personal text, audio, and app names.

## Release Notes

Include:

- One-line product description.
- Minimum macOS version.
- Permission setup note.
- Known issues.

## Adaptive Compose Release Gate

A green pull request proves deterministic implementation checks; it does not certify Cloud Compose for release. Before describing Adaptive Compose as release-ready, complete `docs/adaptive-scribe-release-evidence.md` on one immutable candidate and attach its manifest.

The same candidate must prove:

- A signed, notarized, stapled, Gatekeeper-accepted Release DMG with matching `CadenceSourceCommit` on minimum macOS 14 and the current stable macOS, covering every packaged architecture.
- Live OpenAI Direct and OpenRouter synthetic checks against the installed app from the same DMG
- The live DeepSeek Flash quality and latency matrix (when DeepSeek remains a packaged profile), including 72 scored drafts and 100 production-shaped latency requests.
- Cursor, Slack, and Codex/OpenAI Desktop recognition and insertion checks
- Exact Slack behavior checks and the positive/negative certified Claude Code prompt signature in the signed current Claude Desktop build.
- Keyboard, VoiceOver, Increase Contrast, Reduce Transparency, and Reduce Motion checks.
- No-pre-consent-network, Keychain lifecycle, redirect refusal, egress allowlist, and privacy-canary evidence.
- Five workdays of dogfood with at least 40 genuine tasks and zero stale/misdirected insertion, silent environment switch, lost actionable draft, or privacy incident.
- One manifest binding every artifact and PASS/FAIL decision to the same git commit and DMG SHA-256.

Before attaching any evidence, run `scripts/test_adaptive_scribe_contracts.sh` on the candidate source, then `scripts/verify_scribe_privacy_canaries.sh` over the XCTest results, UI-test results, captured logs, diagnostics exports, and evidence directory. The scan includes transcript, selection, credential, origin, model, app, guidance, prompt, response, process-ID, filesystem-path, and bundle-identifier canaries; any match is a release blocker.

Do not weaken or mark an unrun gate complete. If the signed Claude Desktop app lacks a stable non-content Code-prompt signature, Claude Code recognition stays fail-closed to Other apps and the release gate fails.

## Minimum Release Notes Template

```markdown
## Cadence

Fast local dictation for macOS.

### Requirements

- macOS 14 or later
- Microphone, Accessibility, and Input Monitoring permissions for dictation
- Screen Recording permission for system audio meeting capture

### Install

1. Download `Cadence.dmg`.
2. Open the DMG.
3. Drag `Cadence.app` to Applications.
4. Open Cadence and complete the permissions wizard.
5. For system audio meeting capture, grant Screen Recording when prompted.

### Known Notes

- The speech model may download on first use.
- macOS may ask you to restart Cadence after granting permissions.
```
