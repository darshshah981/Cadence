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
