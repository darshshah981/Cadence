# Compose writing study

This is a repeatable development check on macOS 26 with Apple Intelligence available. All 17 synthetic requests and their scoring expectations are public to the developer. This set cannot establish blind writing quality.

Build the arm64 Debug app with testability and the Debug dylib enabled. From the same checkout, run

```sh
scratch=$(mktemp -d /private/tmp/cadence-compose.XXXXXXXX)
python3 -B tools/ComposeWritingProbe/run.py "$DERIVED_DATA" "$scratch"
```

The tool binds its input to the exact bytes of [cases.json](cases.json), verifies the loaded library and uses a disposable home. It does not inspect the current editor, screen or preferences. It has no clipboard, microphone, API-provider or dispatch step. Screen cases use synthetic OCR lines, a synthetic target and invocation-scoped local consent. They do not grant the app access to the screen.

Each attempt stores the exact synthetic system and user messages in its private output folder. The index checks the prompt digest, route, attempt number, provider, execution kind, output digest and review change. Request hashes use the same NUL-separated bytes as the version 2 evaluator. A prepared draft adds the literal tag `preparedDraft` between NULs followed by the draft bytes. The provider is the production `FoundationModelsScribeProvider`. The generator uses a new greedy Apple language model session with the system default model. Its internal weights build is not exposed here.

- A primary attempt is a compiler, provider and review replay. A prepared result returns before model inference. Model time is never credited to a prepared draft.
- A challenge explicitly removes a prepared result and generates from the same messages. It is a counterfactual. It does not represent a user retry.
- The document correction uses the actual retry compiler. This is a requested probe of a second attempt, even when the first result was good.
- A missing-source challenge deliberately bypasses the coordinator. The separate hosted test `missingBulletSourceDoesNotReachTheProvider` establishes that without a selection the real request stops before generation and retains its transcript for recovery.
- Edits use the actual in-memory version, token, no-change handling and output checks. The base messages are fixed examples. A mechanical change after an unchanged response is attributed to local review.
- An explicit literal command can bypass writing altogether. The hosted test `explicitLiteralReviewCannotExecuteItsPayload` covers that separate path with a capturing provider and zero requests.

Keep the private trace folder local. Grade the final draft and the generated alternative separately against the expected meanings, including refusals and omissions. Tool completion alone does not imply a passing grade. Timing begins after compilation and ends after review. It excludes recording, transcription, UI, editing by a person and insertion.

## Paired local replay

The comparison uses the same 17 system and user message pairs that reached Apple's model. Leave the twelve prepared drafts outside the model denominator. The second path is an offline experiment using the already cached MLX Community conversion of Llama 3.2 3B Instruct at revision `7f0dc925e0d0afb0322d96f9255cfddf2ba5636e`. It is independent of the application's provider settings. The script verifies the six model files before loading, requests no remote code and does not install dependencies or download weights. Use an existing Python 3.11+ environment with mlx-lm. Keep network access disabled.

```sh
"$MLX_PYTHON" -B tools/ComposeWritingProbe/matched.py "$DERIVED_DATA" "$APPLE_STUDY" "$LOCAL_WEIGHTS"
```

Set `APPLE_STUDY` to the printed run directory inside the private scratch directory. Supply the same compiled app to both runs. The model's chat template and greedy sampler produce at most 512 tokens per call. The Swift driver reconstructs each request using the app's compiler and verifies its mode, ID and prompt digest. It normalizes the response and applies the app's output checks. Original replies remain in `responses.json` including any whitespace that normalization changes. A generation that stops at the token limit cannot pass. A returned draft can still contain an error. A rejection can be correct. Apple measurement includes provider and review time, while MLX timing ends at generation. No relative speed inference is supported.

## Blind scoring

Save the Apple index and paired summary separately before preparing packets. The output directory must be new, private and outside version control. Use Python 3.10+.

```sh
python3 -B tools/ComposeWritingProbe/blind.py prepare "$APPLE_STUDY" "$MLX_STUDY" \
  "$APPLE_INDEX" "$PAIRED_SUMMARY" "$PRIVATE_OUTPUT"
```

The owner retains `private/` and the original two blank reviewer folders. Give each reviewer a copy of only their own folder. Open the static HTML locally, work alone and fill in the matching CSV. Each reviewer has independent opaque tickets and a different order. The earlier response and the returned response appear separately when they differ. Equal byte sequences from one attempt share a card. Every withheld draft has its own card. The sheets ask reviewers about need for a retry or fallback. Observed retries and actual provider fallbacks must come from the traces. An explicit challenge is neither.

```sh
python3 -B tools/ComposeWritingProbe/blind.py collect "$PRIVATE_OUTPUT" \
  "$REVIEWER_A_CSV" "$REVIEWER_B_CSV" "$NEW_PRIVATE_RATINGS_JSON"
```

The collector checks the archived records, original sheets, ticket sets and required fields before joining. Preserve both returned score sheets, their digests, the independent ratings and any separate adjudication. Ticket checks cannot establish that different humans worked independently. Confirm this before reporting grades. Analyze critical disagreements individually and keep prepared, primary, challenged, missing-source and correction cases apart.

## A fresh speech reserve

Generate a new cohort only before tuning. Use a private local directory and an independent custodian. The Mac needs the named macOS voices installed. Synthesis writes files without playing sound. No microphone or remote service is needed.

```sh
python3 -B tools/ComposeWritingProbe/holdout.py freeze "$NEW_RESERVE"
cp "$NEW_RESERVE/receipt.json" "$SEPARATE_RECEIPT"
python3 -B tools/ComposeWritingProbe/holdout.py verify "$NEW_RESERVE" --receipt "$SEPARATE_RECEIPT"
```

The freeze creates four examples in each of nine groups. Voices and generated noise approximate specific conditions. The manifest contains the spoken material, expected meaning and raw clip hashes. Only the digest receipt may leave the private directory before scoring. Keep the generator version fixed during verification. The receipt is a change detector. Independent custody and real speakers are separate evidence requirements.
