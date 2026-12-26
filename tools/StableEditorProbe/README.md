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
