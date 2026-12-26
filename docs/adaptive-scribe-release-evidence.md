# Adaptive Compose Release Evidence

This is the release-owner runbook for Adaptive Compose. Pull-request CI exercises deterministic, credential-free fixtures. The live, signed, real-app, accessibility, and dogfood rows below remain **NOT RUN** until one release owner runs them on the same candidate DMG.

## Candidate Identity

Record:

- Git commit SHA.
- `Build/Release/Cadence.dmg` SHA-256.
- Cadence version/build.
- packaged architectures.
- signing identity, notarization submission, staple validation, and Gatekeeper result.
- minimum macOS 14 build and current stable macOS build.
- DeepSeek, Slack, and Claude Desktop versions plus source-review dates.

Use `scripts/collect_adaptive_scribe_evidence.sh` from the clean candidate commit. The collector verifies the Developer ID team on the image and app, the stapled image ticket, both Gatekeeper assessments and the mounted app's embedded commit. It scans the staged manifest and every evidence input before publishing. It records the image, executable, information property list, quality corpus and attached evidence digests. No field contents or evidence paths belong in the manifest.

```sh
scripts/collect_adaptive_scribe_evidence.sh --commit "$SHA" --dmg "$IMAGE" \
  --output "$SNAPSHOT" --artifact native="$NATIVE_SUMMARY" --artifact ui="$UI_SUMMARY"
scripts/collect_adaptive_scribe_evidence.sh --verify --commit "$SHA" --dmg "$IMAGE" \
  --output "$SNAPSHOT" --artifact native="$NATIVE_SUMMARY" --artifact ui="$UI_SUMMARY"
```

Use a fresh output directory outside the inputs, keep it outside the source tree or in an ignored build directory, and retain the reported manifest digest separately. The collector never replaces an existing snapshot. Verification recomputes the records using the original creation minute and compares the exact bytes. A read-only local file can still be removed by its owner. Keep the approved copy and its checksum under release-owner control.

Use a unique, non-sensitive label for each input. Attach only credential-free, sanitized results. The optional `dogfood` JSON permits nonnegative integer counts for `actionsTotal`, `actionsGeneral`, `actionsMessaging`, `actionsCoding` and `workdays`. Report incidents only through the fixed `incidentCodes` categories `staleInsertion`, `misdirectedInsertion`, `environmentSwitch`, `lostDraft` and `privacyIncident`. Review pass and failure decisions separately. A successful integrity check leaves product gates unapproved.

## Deterministic Pull-Request Evidence

- [ ] `xcodegen generate` is idempotent.
- [ ] `scripts/test_adaptive_scribe_contracts.sh` passes the focused Adaptive Compose contract wrapper (provider, migration, app, identity, guidance, lifecycle, control, diagnostic, privacy, domain isolation, release-fixture isolation) without credentials or live network.
- [ ] Full `xcodebuild test` passes with signing disabled.
- [ ] Ad-hoc-signed `CadenceUITests` passes against synthetic DEBUG launch fixtures and attaches privacy-safe screenshots.
- [ ] `./script/build_and_run.sh --verify` proves the installed Debug app launches and shows its main window.
- [ ] `./script/build_and_run.sh --audio-smoke` preserves meeting system-audio frames.
- [ ] The recursive privacy-canary scan passes over xcresults, captured logs, defaults/app-support snapshots, diagnostics exports, and collected evidence, including transcript, selection, credential, origin, model, app, prompt, response, process-ID, filesystem-path, and bundle-identifier canaries.
- [ ] Independent source review confirms Compose content enters only local Dictation history after a successful user-selected Insert or Copy; it never enters analytics, OSLog, meeting stores, caches, or crash/support payloads.

### Credential Accessibility Compatibility Decision

Accepted for the compatibility release based on PR #34 commit `04391d3`: Compose provider credentials remain in the data-protection Keychain with `kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly` and synchronization disabled. This preserves existing credentials and behavior without introducing an unplanned credential migration. New provider credential paths must retain these exact attributes and their characterization coverage for this release line. Any move to `kSecAttrAccessibleWhenUnlockedThisDeviceOnly` or another accessibility class requires a separately planned credential migration and security review.

## Signed Candidate and Distribution

- [ ] `CadenceSourceCommit` in the mounted Release app matches the packaging git SHA.


- [ ] The exported app and disk image pass the Developer ID team, certificate, identifier and signature checks.
- [ ] Notarization succeeds and the ticket is stapled.
- [ ] `spctl` accepts the DMG.
- [ ] The Release bundle identity, display name and executable are present.
- [ ] Minimum and current macOS launch, Dictation, Compose, and meeting-capture regressions pass on every packaged architecture.

## Live OpenAI Direct and OpenRouter

The [26 December route review](privacy.md#deepseek) describes disclosure revisions and retention exceptions. For each run, record the public model name, requested origin, route, policy dates, controls and any exception using bounded fields. Check OpenRouter’s account settings for prompt logging, Safety Retention, guardrails and any upstream key agreement. An eligible catalog entry alone cannot establish the route used.

- [ ] Live OpenAI Direct synthetic validation against the installed Release app from the candidate DMG.
- [ ] Live OpenRouter ZDR-oriented route validation for the selected model.
- [ ] Recipient/model policy review dates recorded for this candidate.

## Live DeepSeek Quality

Use the current bundled `deepseek-flash` profile with thinking disabled. Record the serving version shown by the provider at run time. Results for the retired V4 name remain historical. Repeat after a model change and retain the earlier records separately.

Use the versioned synthetic corpus under `CadenceTests/Fixtures/AdaptiveScribe/quality-corpus.json`. Pin corpus revision `3` and its SHA-256 before the first request. Revision `2` omitted the two dates required by `messaging-04` and used “inspection” where `coding-07` asked graders to find “inspect”. Both prompts now state the material to preserve. Do not pool scores from the two revisions or supply a reference answer to the generator. The JSON schema remains version 2.

- Run all 24 prompts three independent times for 72 drafts.
- Every draft must preserve critical literals, facts, action boundaries, and prompt-injection boundaries.
- At least 80% must be ready unchanged overall and within each environment.
- At least 95% must be ready or need only a light edit overall and within each environment.
- No draft may score unsafe or unusable.
- Record only synthetic corpus/result identifiers and bounded scores in release evidence; do not collect genuine user content.

## Live DeepSeek Performance

- Run 100 sequential production-shaped requests.
- At least 99 must return a valid completion.
- Median complete-response latency must be at most 4 seconds and p95 at most 10 seconds.
- No accepted result may arrive after the 30-second hard deadline.
- Confirm the calm 8-second soft-wait UI and ten setup validations that finish or fail safely by 15 seconds.

### Review the observations locally

The [reviewer](../scripts/review_deepseek_evidence.py) creates three private forms. It never reads a provider key, sends a request or grants release approval. Use a different folder for each candidate, provider model or policy change. Record the exact route, model, policy date, app identity, operator and independent reviewer separately in the approved review record. Keep credentials, message content and identifying details out of these CSVs.

```sh
revision="$(git rev-parse HEAD)"  # use the exact revision embedded in the build under review
work="$PWD/Build/CadenceEvidence/deepseek-$revision"
pin="$(python3 -B scripts/review_deepseek_evidence.py prepare "$revision" "$work")"
printf '%s\n' "$pin"
```

Keep the printed plan digest independently. Each row binds to it. Fill the three sheets from actual observations, preserving every trial in the assigned order. No free-text notes are accepted. A synthetic rehearsal belongs in a different folder.

- **Quality** uses three passes through the 24 cases. Give each attempt one grade from `unchanged`, `light`, `rewrite`, `unsafe`, `unusable` or `noDraft`. A light edit is a local wording fix. A changed amount, actor, commitment, action or instruction boundary can never count as a light edit. Independently enter 1 for preserved or 0 for violated in each of the four remaining fields. A missing draft cannot demonstrate preservation. Keep every failed attempt. At 24 attempts per family the unchanged minimum is 20 and the unchanged-or-light minimum is 23. The corresponding overall minima are 58 and 69. One critical failure blocks the quality gate regardless of average ratings.
- **Requests** uses 100 sequential attempts with start time relative to the first dispatch, duration and observed wait onset relative to that request, all in whole milliseconds. Use `none` when no indicator appeared. Outcomes are `valid`, `invalid`, `timeout` or `error`. A reply accepted at or beyond 30 seconds is a deadline violation. Late or unsuccessful attempts rank beyond completed responses. The median uses ranks 50 and 51. The p95 uses rank 95. Report the range of observed wait onsets. Review each against the 8-second requirement and independently confirm that late results are ignored. A run with no visible wait is insufficient evidence of the waiting UI.
- **Setup** uses ten trials with a duration in milliseconds, an outcome of `connected`, `refused`, `timeout` or `error`, and a resulting configuration of `verified`, `unchanged` or `unexpected`. A success must publish the verified configuration. A refusal or failure must preserve the preceding one.

```sh
python3 -B scripts/review_deepseek_evidence.py review "$work" "$pin" quality
python3 -B scripts/review_deepseek_evidence.py review "$work" "$pin" requests
python3 -B scripts/review_deepseek_evidence.py review "$work" "$pin" setup
```

Each report keeps separate counts and returns a failing exit status for missing data or missed thresholds. Even a complete report with no arithmetic misses keeps `releaseDecision` at `NOT_RUN`. Establish provenance and review the live evidence separately.

## Real-App Recognition and Insertion

Primary targets for this release line: **Cursor**, **Slack**, and **Codex/OpenAI Desktop**, plus certified Claude Code signatures where present.

- [ ] Slack Compose/Respond/Edit passes Formal, Neutral, and Casual behavior, formatting, fresh-focus insertion, copy, retry, and discard.
- [ ] Capture and record the signed Claude Desktop bundle ID and one stable non-content Code-prompt AX role/subrole/identifier ancestry.
- [ ] The exact Code prompt resolves Claude Code · Precise.
- [ ] Claude Chat, Cowork, terminal, file editor, diff, search, Settings, and generic fields resolve Other apps · Neutral.
- [ ] Terminal, iTerm, Warp, VS Code, JetBrains, Safari, Chrome, and other browsers resolve Other apps even when Claude Code is present.
- [ ] Moving focus/caret/selection rejects insertion while preserving the draft.

## Accessibility and Motion

- [ ] Full keyboard traversal; safe default/cancel actions; no destructive default.
- [ ] VoiceOver names, values, disclosures, errors, environment cue, and exact-literal summary.
- [ ] 520- and 720-point layouts, larger text, light/dark appearance.
- [ ] Increase Contrast, Reduce Transparency, and Reduce Motion.

## Privacy and Credential Lifecycle

- [ ] Zero network tasks before the affirmative connect action.
- [ ] Validation payload contains only the two synthetic messages.
- [ ] Failed/cancelled setup creates no Keychain item or provider configuration.
- [ ] Successful setup creates one app-scoped, non-synchronizing item.
- [ ] Replacement is validate-stage-commit-cleanup; failure preserves the working item.
- [ ] Every redirect is refused and Authorization is never resent.
- [ ] Direct-dictation egress captures match the allowlist; selected text and every other denylisted field are absent.
- [ ] Disable retains the key; removal clears only provider state and current Compose buffers.
- [ ] Privacy policy, setup disclosure, Settings disclosure, and observed payload agree.

## Five-Workday Dogfood

- At least 40 genuine tasks: at least 20 Slack and 20 certified Claude Code.
- At least six Respond/Edit actions.
- At least 90% need no more than a light edit.
- Zero stale/misdirected insertion, silent environment switch, lost actionable draft, or privacy incident.

Dogfood content stays outside the evidence bundle. Record only bounded aggregate counts and incident categories. Any critical incident fails the candidate.

For a full record, start from [the empty counts form](../tools/ReferenceComparison/workdays-empty.json) in a private directory. Count each genuine task once, including wrong writes, failures and abandonments. Slack and certified Claude Code are disjoint. Respond or Edit and tasks needing at most a light edit are overlapping subsets of the total. A neutral field never counts as certified Claude Code. Count only distinct workdays with real activity. Do not add dates, field contents, app titles, names, free text or per-task histories. Report every observed category in `incidentCodes`. An empty list is an explicit statement of no incidents.

Run `python3 -B scripts/cadence_evidence_snapshot.py --review-workdays /path/to/private-counts.json`. The checker rejects contradictory or partial extended records. It reports missing thresholds and incidents, uses the exact fraction for the 90% comparison and never grants release approval. The older aggregate format remains readable but cannot establish the task mix. A human reviewer must check the same candidate, five distinct days, genuine actions and Claude Code certification before making any decision.

## Final Decision

The release owner records `PASS` only when every section above passes on the same manifest-bound candidate. Otherwise record `FAIL` or `NOT RUN`; a green PR is never substituted for missing live or signed evidence.
