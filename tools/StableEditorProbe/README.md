# Stable editor delivery

## Protocol for checklist 076 and 145

Freeze the plan after the [incident replay](../../docs/cadence-editor-replay.md) and before opening the scoring targets. Each trial makes one fresh capture, prepares one distinct message and allows at most one insertion call. No fallback paste, replay, field trimming, correction or replacement of a bad trial is allowed. Score from independently observed UTF-8 content in the receiving application, including all preceding text. Keep initial setup failures and incomplete attempts in the record.

| Trial IDs | Application | Field | Count |
|---|---|---|---:|
| 1–400 | TextEdit | Native plain text, same-name sibling untouched | 400 |
| 401–500 | Chrome | Single-line input | 100 |
| 501–600 | Chrome | Textarea | 100 |
| 601–700 | Chrome | Editable region | 100 |
| 701–800 | Chrome Beta | Single-line input | 100 |
| 801–900 | Chrome Beta | Textarea | 100 |
| 901–1000 | Chrome Beta | Editable region | 100 |

Every group cycles evenly through plain language, multilingual text, technical notation and structured prose. TextEdit and textarea samples include line breaks. Single-line fields and editable regions receive single-line text. A fixed trial number distinguishes repeated wording. This measures delivery after content preparation. It does not measure speech recognition, writing quality or intent inference.

Use process-addressed events from the tested implementation. A test wrapper may reject an unqualified route and observe the production call. It must never post, synthesize success or change a failed result. The isolated browser profile has no sync, active site scripts, extensions or form submissions. Only the new browser processes, specifically labelled page controls and two new disposable TextEdit documents are eligible. Do not use the clipboard, remote pages, accounts or real messages.

Check the foreground process and field during admission and readback. Require an exact match after settlement. Check the entire field again before the next trial and all owned test fields at the end of each app. Report every refusal, uncertain outcome, mismatch or loss of focus. Stop on a wrong or unknown field, changed content, departure from the expected process, or another unsafe outcome. A stopped block is incomplete. Never use a later retry to amend its original score.

Require at least 999 verified first attempts in **1,000 observed trials**, complete coverage of the table, and no wrong destination or duplicate. Separate any trial with a declined or uncertain result even if the expected text is present. Break down results by app and role. Include a binomial confidence interval as a scale estimate and disclose the correlation from sharing a session, machine and content pattern. Physical shortcuts, adversarial switches, secure surfaces, unknown apps and release distribution are outside this denominator.

## Reproduction

Use a signed testable Debug build. The two executables refuse a locked desktop, missing Accessibility trust, active VoiceOver or missing focus argument. The build step alone opens no apps. Use an unlocked desktop only with permission for interactive tests. Stop when a block exits unsuccessfully. Allow an additional block only after making sure the intended foreground target is clear. Keep the unedited first logs, including any blocked or stopped block.

```sh
set -euo pipefail
umask 077
out="$(mktemp -d /private/tmp/cadence-stable-study.XXXXXXXX)"
CADENCE_PROBE_DEVELOPMENT_SIGNING=1 bash tools/StableEditorProbe/build.sh "$DERIVED" "$out/bin"
export NSUnbufferedIO=YES
"$out/bin/native" --textedit --allow-desktop-focus > "$out/textedit.log"
"$out/bin/browser" --chrome --allow-desktop-focus > "$out/chrome.log"
"$out/bin/browser" --chrome-beta --allow-desktop-focus > "$out/chrome-beta.log"
python3 -B tools/StableEditorProbe/score.py "$out/textedit.log" "$out/chrome.log" "$out/chrome-beta.log" > "$out/results.json"
```

The clients use the signed application library directly. TextEdit opens only the disposable pair. Each browser opens a fresh profile with its own local test page. The score records successful first attempts, every nonexact row and a digest over each application's ordered observations. The timer includes preparation, capture, the additional test guards, delivery and the first exact readback. It excludes the extra settlement delay and any speech processing.

## First scored run

All 1,000 scheduled trials delivered the intended content on the first attempt. None was skipped, repeated, refused, uncertain, missing or mismatched. Each app passed its final sibling checks and closed its disposable instance. This meets the sample threshold in [145](../../docs/research/wispr-flow/CADENCE_COMPLETION_CHECKLIST.md#task-145).

The [observations and per-app row digests](../../docs/evidence/editor-stability-ee19768d.json) include 1,000 individual timings, all seven blocks and the nonexact lists. The report digest is `cb5fe2068cb6d916d8ff5bde40d76ec92c978c29f18317bb2b312ee8cc5891c7`. The four-artifact privacy scan passed. The input library was signed arm64 Debug `ee19768d450fba610e47791e0cc287f08b298439` on macOS 26.6.2. Its SHA-256 is `67c3bf21bae862605849113433ba9ee0a50836d31fb616cc7ea4143b39995989`. Commit `d99849ec` froze the protocol and clients. Application source was unchanged between the two revisions.

| App and field | Exact / scheduled | Median ms | p95 ms | Maximum ms |
|---|---:|---:|---:|---:|
| TextEdit 1.20 (415), plain text | 400 / 400 | 30.73 | 46.33 | 121.21 |
| Chrome 159.0.8154.113, input | 100 / 100 | 40.04 | 59.77 | 530.10 |
| Chrome, textarea | 100 / 100 | 40.93 | 57.35 | 63.65 |
| Chrome, editable region | 100 / 100 | 37.16 | 50.81 | 163.55 |
| Chrome Beta 161.0.8219.4, input | 100 / 100 | 42.49 | 57.60 | 291.00 |
| Chrome Beta, textarea | 100 / 100 | 41.22 | 63.74 | 201.64 |
| Chrome Beta, editable region | 100 / 100 | 33.69 | 44.89 | 65.72 |
| **All** | **1,000 / 1,000** | **35.03** | **56.14** | **530.10** |

The longest case was Chrome input 403. All seven observations above 150 ms are included. Each number begins at field admission and ends at first exact external readback. The additional 30 ms stability check, subsequent full-field rechecks and final 150 ms settlement remain required for success. The timer does not include releasing a shortcut, decoding audio or waiting for the model. It cannot close the speech-latency target.

A two-sided 95% Wilson interval for the pooled proportion would be 99.617%–100% under independent sampling. The corresponding lower limits are 99.049% for TextEdit and 98.736% for each browser. Shared sessions, growing fields, the small template set and two channels of one browser limit extrapolation. This does not establish a 99.9% population rate or cover the installed release, other editors, unqualified custom roles or real web applications.

The scorer also passed three offline tests covering the threshold, accepted-versus-uncertain results, missing applications and eleven mutations of complete rows or receipts. These fixtures contributed no live observations.
