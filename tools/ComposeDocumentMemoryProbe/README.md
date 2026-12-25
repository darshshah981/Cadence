# Local document memory comparison

Build the current Debug module from the repository root on a Mac with Xcode.
Use a separate DerivedData directory so an old binary cannot supply the result.

```sh
export CADENCE_INTEGRATION_DERIVED_DATA="$(mktemp -d /tmp/cadence-memory-build.XXXXXX)"
xcodebuild build -project Cadence.xcodeproj -scheme Cadence -configuration Debug \
  -destination 'platform=macOS' -derivedDataPath "$CADENCE_INTEGRATION_DERIVED_DATA" \
  CODE_SIGNING_ALLOWED=NO
bash tools/ComposeDocumentMemoryProbe/run.sh
bash tools/ComposeDocumentMemoryProbe/run.sh --generate
bash tools/ComposeDocumentMemoryProbe/run.sh --generate --model-rewrite
```

The first command after the build warms each path once, alternates order over
100 paired rounds, checks identical compiler output and prints median and p95
milliseconds. It times request compilation only. It excludes document lookup,
encrypted reads, microphone, transcription, model inference, UI and insertion.

The generation step uses the local provider and prints two synthetic drafts,
their elapsed times and whether each draft was prepared locally. The ordinary
path can prepare the revised day alone or bind it to one matching role, plan
and status. Both pass through the same direct-draft checks. Add
`--model-rewrite` to require Apple Intelligence generation on both samples
using the correction retry. This comparison does not simulate user repair.
A nonzero exit signals an error or a missed sample check. Read the output for meaning, completeness and tone.
A one-word response can contain the correct day and still be a poor update.
This exposed sample cannot establish general writing quality.

For the store and action path, run the ScribeCoordinatorTests and
ScribeConversationActionScopeTests suites. For physical editor behavior, use
[the TextEdit probe](../ComposeTextEditSurfaceProbe/README.md). Neither
substitutes for the signed-app verification below.

## Signed-app verification

Use a disposable macOS account and synthetic files. Record the exact build,
signing identity, permissions, OS and Apple Intelligence availability. Leave
the installed daily-use app alone.

1. Create two saved TextEdit files named Update.txt in different folders.
   Enable only the saved-memory preview, confirm local retention for TextEdit,
   and separately allow local draft use. Choose Apple Intelligence.
2. In A say “Cadence, remember for later that the client is Nila and the pilot
   is tentative.” Confirm the exact proposal. Request the short update from
   the [development prompt](../../docs/research/wispr-flow/README.md).
   Inspect the source. Check that only Friday remains and no launch is promised.
3. Say “Shorter.” Undo and compare bytes. Insert once into A and inspect both
   files and history. In a second run, switch to B during generation. Confirm
   neither document changes without a deliberate insertion. Try a new request
   in B. It must have no source from A. Say “Cadence, recover my draft” in B
   and verify that no draft or facts appear. Before the displayed deadline, return to A,
   repeat the recovery command and check the original draft and provenance.
   Shorten it, undo, insert once, then check that recovery cannot repeat.
4. Return to A and correct the full fact using “Cadence, correct saved memory
   the client is Nila and the pilot is tentative should be the client is Neela
   and the pilot is tentative.” Confirm, quit, reopen and inspect. Forget the
   saved facts for A, confirm, reopen and inspect again.
5. Repeat with a duplicate, renamed file, Save As, unsaved window, switched
   selection, disabled local use and revoked Accessibility. Record uncertainty
   and failures separately. No guessed identity, clipboard overwrite, automatic
   send, or second paste after an uncertain result is acceptable.

## Review policy after change 7275897f

The two-arm comparison and correction pairs now use the same direct-draft review as Compose. Each arm is evaluated against the original speech and the facts provided for that arm. The synthetic sample checks remain additional review prompts. A forced retry is still a counterfactual. Record a user-initiated repair separately, including whether the earlier draft was available and which instruction was actually used. The observations below predate this change.

## Observed development run

On macOS 26.6.2 arm64 with Xcode 27.3, the exposed example initially returned
the speaker’s correction and writing instruction verbatim without context. With
the fact, it added an unsupported follow-up promise and a placeholder signature.
After the correction checks and signature handling, one Apple Intelligence run
produced the following reviewed text with the fact.

> Hi Nila,
>
> I wanted to give you an update on the pilot. It is tentatively scheduled for Friday.

The no-fact control produced only “Friday.” It avoided leaking the client and
project, but was too terse to be useful. Generation took 11.60 seconds without
the fact and 7.71 seconds with it. These single samples ran in fixed order and
cannot establish a speedup. Warm compilation alone measured 0.491 ms median
and 0.619 ms p95 without the fact, and 0.197 ms median and 0.273 ms p95 with
the fact. The paths have different parsing work. These measurements say nothing
about microphone-to-insertion latency.

## Correction pairs

Use the same Debug build and DerivedData variable as above. These commands
use only the eight synthetic examples embedded in the probe.

```sh
nice -n 15 bash tools/ComposeDocumentMemoryProbe/run.sh --correction-pairs --compile-only
nice -n 15 bash tools/ComposeDocumentMemoryProbe/run.sh --correction-pairs --prepared-only --show-synthetic
nice -n 15 bash tools/ComposeDocumentMemoryProbe/run.sh --correction-pairs --show-synthetic
```

The last command runs the on-device provider serially. Omit `--show-synthetic`
to hide the drafts. Both arms use the original speech for validation.
Arm 0 compiles the original request and arm 1 compiles the explicit
correction retry. The order alternates by example. This exercises both
possibilities even when normal operation would never offer a retry.
Generation errors and rejected drafts both produce a nonzero exit and are
counted separately. For the two-message Apple and MLX writing comparisons,
a prepared sample uses the explicit model rewrite on both engines. The
summary must show one model response per attempted comparison.
Inspect the wording separately from the acceptance counts.

### Development observation on macOS 26.6.2, build 25G83

A first run at the production baseline `21b5ec4` stopped before the fourth
pair because the noun “quote” disabled the correction detector. It also
exposed a sendability error. “Tell Joel our call is at 14:00, actually
15:30. Ask whether that still works.” became “Call Joel at 15:30.”
The retry added “Ask if that still works.” Both passed the original checks.
The probe now checks the corpus before starting generation.

After fixing the appointment and price-quote recognition, the following
paired run used the local Apple model except for the prepared appointment.
The model declined one counterfactual retry. The run exited nonzero.

| Synthetic case | Original | Correction retry |
| --- | --- | --- |
| Tentative pilot with a saved fact | Accepted | Provider declined |
| Lesson fee and deposit | Accepted | Accepted |
| Appointment question | Prepared, accepted | Prepared, accepted |
| Monthly spending limit | Accepted, wrong speaker role | Accepted, wrong speaker role |
| Rehearsal and show | Rejected | Accepted |
| Annual seat price | Accepted | Accepted |
| Pending approval | Rejected | Accepted |
| Tour day and ticket price | Rejected | Accepted |

All three rejected initial drafts retained discarded values. Each retry
preserved the final terms. The day-chain retry kept the show on Saturday,
the pending pilot kept the word “might” and the need for approval, and
the tour retained Saturday, 10 AM and £20. These are exposed development
examples, with one sample per arm. They do not measure general success rates.

Both spending-limit drafts told Ravi to ask for a quote. After adding
the local question formatter, the prepared-only replay returned “Ravi,
we can spend at most $850 per month. Could you send a quote?” and
“Joel, our call is at 15:30. Does that still work for you?” in both arms.
All four passed validation without model generation. The first provider
call took 13 ms and the other three took under 1 ms each, excluding request
compilation. The probe does not capture audio or perform insertion.

## First-attempt replay with resolved corrections

After the paired observation above, the direct local compiler began resolving
recognized corrections before the first model call for ordinary Compose
requests. Existing prepared drafts, configured writing preferences, the
short-update contract, cloud requests and requests with memory keep their
original first-attempt paths. The input transcript, fact lookup and output
checks always retain the original speech. An explicit retry on the new path
includes a checklist of all recognized surviving values from the speech.

Run the same eight development examples once each with

```sh
nice -n 15 bash tools/ComposeDocumentMemoryProbe/run.sh --correction-pairs --first-only --show-synthetic
```

This mode fails on an empty run, a provider error or any rejected draft.
On macOS 26.6.2 build 25G83, all eight first attempts passed the direct
draft checks. Six used model generation and two used prepared text. The
three earlier correction failures now produced the following first drafts.

| Case | Observed first draft | Provider time |
| --- | --- | ---: |
| Days | Kim, the rehearsal is Thursday. The show stays Saturday. | 679 ms |
| Pending approval | Max, the pilot might start Friday. We still need approval. | 744 ms |
| Tour | Ana, followed by a paragraph break and “The tour is Saturday at 10 AM. Tickets are £20.” | 10,551 ms |

The other model calls took 9,801 ms for the pilot, 6,890 ms for the fee
and 728 ms for the seat price. The prepared questions took 1 ms and under
1 ms. Timing excludes compilation, recording, recognition and insertion.
These single observations include variable model warmup. They cannot
establish a speedup. All eight examples were exposed during development.
The previous counterfactual refusal remains unresolved and this run did
not test the changed retry instruction against the live model.

## Tentative plans and estimates

Use `--correction-pairs --first-only --uncertainty --show-synthetic` with
the probe for six synthetic messages covering venue approval, an estimated
repair, travel, two events, volume pricing and an unconfirmed room. At
`6be966e`, all six on-device responses preserved the relevant qualifiers.
All used model generation. Provider times in that order were 8,178, 6,889,
813, 694, 10,480 and 6,834 ms. These examples were authored for this check
after development of the first-attempt compiler. They were not independently
graded and are now exposed regression examples.

The same validator accepted seven deliberately misleading alternatives.
For example, “The call is Tuesday. We might ship Friday, sorry Saturday.”
could become “The call might be Tuesday. We ship Saturday.” A document-wide
count of “might” would miss the change.

The correction check now compares tentative language in the clause around
each recognized value. It keeps spoken correction chains together, accepts
common alternatives such as “Friday is possible” and checks for phrases
such as “no longer tentative”. This is an English heuristic. A single clause
can cover several subjects, polite “could” can be ambiguous, and a valid
rewrite that moves a qualifier to a separate sentence can be rejected.
The check does not prove that a dependency, an approval or a negation was
preserved elsewhere.

Replay the six fixed model outputs and seven adversarial cases without model
inference using `bash tools/ComposeHeadless/run.sh --draft-only --no-parallel`.
The full headless suite also checks that a rejected commitment can be retried
with the original transcript and one simulated recording.

## Quick writing review

For routine prompt edits, use the existing Debug build instructions above and
run the two-message sample with the local provider.

```sh
nice -n 15 bash tools/ComposeDocumentMemoryProbe/run.sh --correction-pairs --writing-smoke --show-synthetic
```

Read both drafts. The client update should connect the tentative pilot to
Friday in natural language. The other message should distinguish a confirmed
briefing from an inspection that might move. Both examples use synthetic text.
A passing exit status alone cannot judge the prose.

Edit `ScribeRequestPolicy.writingPrinciples` for shared writing behavior.
Direct drafts, local rewrites, revisions, selected text,
grounded replies and screen-based drafts use it. Keep source permissions
and the task definition specific to each path. No model receives additional
context through the shared instructions.

A prompt guides generation. It cannot guarantee factual consistency.
During development a simulated provider returned a confirmed pilot from a
tentative saved fact and the existing checks accepted it. The document-fact path
retains its previous dedicated prompt. In the two-message trial the shared
prompt first stranded Friday on its own line. A revised version changed the
pilot into a launch and added “See you Friday.” The earlier dedicated prompt
had kept the tentative pilot and Friday together. The other sample preserved
the distinction between the two events in both runs.

### Reviewing tentative facts

On the notch and panel, **Check facts · This Mac** opens the existing fact
inspector. It marks tentative source facts when the current draft appears to
lack tentative language. Use voice refinement to adjust the draft, or exclude
a fact and regenerate. Undo restores the cue associated with the earlier wording.
The check uses the English uncertainty vocabulary from spoken corrections.
It runs on the frozen facts and reviewed text locally, without another provider
call. It stores only the affected indices alongside the existing source data.

This is a review cue. Omitted facts can cause a warning, and unrelated hedging
elsewhere in the draft can mask an error. The check cannot establish which event
a qualifier modifies. It never changes the draft or blocks insertion.
The simulated provider case is covered by
`savedFactCertaintyCueFollowsRefinementAndUndo`.

## Local Llama comparison

The MLX adapter is a development tool. It uses two fixed synthetic messages,
the same compiled system and user messages as the Apple writing sample, and
the same Swift output checks. It does not read Cadence preferences, user
documents, recordings or API credentials. It runs a local Python interpreter
with Hugging Face offline mode and remote model code disabled. No model
weights or Python dependency are bundled with Cadence.

Use an existing trusted local copy of
[MLX Community Llama 3.2 3B Instruct 4-bit](https://huggingface.co/mlx-community/Llama-3.2-3B-Instruct-4bit/tree/7f0dc925e0d0afb0322d96f9255cfddf2ba5636e).
The directory must include the config, tokenizer files and model weights.
Use a Python environment with mlx-lm. After the Debug build described above,
run each command separately. Both commands print only synthetic drafts.
A rejected output makes the command exit nonzero.

```sh
MLX_PYTHON=/path/to/venv/bin/python nice -n 15 bash tools/ComposeDocumentMemoryProbe/run.sh --mlx-writing /path/to/model
nice -n 15 bash tools/ComposeDocumentMemoryProbe/run.sh --correction-pairs --writing-smoke --show-synthetic
```

### Observed comparison

On macOS 26.6.2 build 25G83 with mlx-lm 0.32.2 and MLX 0.33.0,
the quantized model loaded in 1,751 ms after Python imports. Generation
used the model's chat template and greedy decoding with a 256-token ceiling.
A length stop fails the run. Both models used generation on both examples.

| Message | MLX Llama 3.2 3B | Apple Foundation Models |
| --- | --- | --- |
| Tentative pilot | 2,412 ms, rejected | 8,927 ms, accepted |
| Two dates | 841 ms, rejected | 9,989 ms, accepted |

Llama framed Friday as the day of the status report and introduced a claim
about launch confirmation. The automated check rejected the launch wording.
Apple connected Friday to the tentative pilot. Llama also moved the confirmed
Tuesday briefing to Friday along with the inspection. Apple kept Tuesday and
made only the Friday inspection tentative.

These are two exposed examples, one pass per model in fixed order. Timings
cover the provider call, including the MLX pipe and chat template, and exclude
prompt compilation, the separate MLX load, audio and insertion. The comparison
does not establish a general accuracy ranking or a sustained latency advantage.
Keep Llama experimental until it can preserve the original meaning reliably.

### Compact prompt experiment

Append `--compact-writing` to the MLX command above to replay the
experimental prompt. The same option is available with
`--correction-pairs --writing-smoke` on Apple. The experiment is confined
to the two synthetic samples. No installed provider or default is changed.

The regular compiler can show the model a resolved message with two days
and then repeat only the corrected day in a separate reminder. The compact
variant supplies the resolved request once, separates background as JSON,
and puts the editing directions in the system message. The two prompts vary
in several ways, so this comparison cannot isolate the effect of repetition.

On the same Mac and cached weights, the first compact version preserved
both scheduling dates but invented a Friday discussion and added a signature
placeholder. Both outputs passed automated validation. The revised minimal
editing prompt reduced the pilot input from 1,464 to 596 UTF-8 bytes and the
scheduling input from 1,503 to 564. After 1,513 ms of model loading, the
two responses were

| Sample | Provider time | Synthetic output |
| --- | ---: | --- |
| Pilot | 970 ms | Nila, The pilot's tentative status remains unchanged as of Friday. |
| Schedule | 829 ms | Caleb, The briefing is confirmed for Tuesday, and the inspection might move to Friday. |

The scheduling draft preserves the two events and their certainty. The
pilot draft still changes the meaning. Friday becomes the reporting date,
and “unchanged” assumes a prior status. Both passed the automated checks.
For this reason the compact prompt remains an experiment. A zero exit code
only establishes that the existing validators accepted the outputs.

## Replay the refused pilot

Build two clean Debug products in separate DerivedData directories using the command above. Build the first from a separate checkout of `b82a80dc04e98153fefad3fe818725f79042beb8`, which recorded the refusal. Build the second at the current checkout's HEAD. From the current checkout run

```sh
export CADENCE_PILOT_BASELINE_DERIVED_DATA=/path/to/old/DerivedData
export CADENCE_INTEGRATION_DERIVED_DATA=/path/to/current/DerivedData
bash tools/ComposeDocumentMemoryProbe/compare_pilot.sh --run
```

The runner checks each app's source stamp, links the same fixture to each product separately and runs each case in a new process with outbound IP connections denied. The order reverses for the second round. The historical fixture follows the checks used by that revision's correction probe. Current drafts use Compose's direct review. Only the fixed synthetic speech and fact enter the comparison.

Inspect `revisions.txt` and `results.jsonl` in the printed directory. Each row identifies the revision arm, prepared or generated path, input byte counts and digests, provider outcome, and available draft and review text. Read the result to check who, what and when, and whether the plan remains tentative. A provider decline and a rejected draft are different results. Neither establishes a cause. This replays the old software on today's local model assets.

Run `ScribeCoordinatorTests.localPilotComparesPreparedDraftForcedGenerationAndCoordinatorRetry` with `TEST_RUNNER_CADENCE_EVAL_DOCUMENT_RETRY=1` separately to exercise the user's retry action after a controlled wrong answer. The [comparison record](../../docs/cadence-verification.md#item-092) preserves the old refusal and distinguishes these paths.
