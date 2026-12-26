# TextEdit surface probe

This development probe opens two synthetic saved TextEdit documents with the
same filename in different directories. It exercises the production document
adapter, encrypted store, recovery service, insertion and selection replacement.
The basic mode uses a fixed draft and one temporary key in RAM. Speech modes
use generated audio and an installed recognition model. No mode records the
microphone or opens the user's memory registry or Keychain.

For a background build, run this from the repository root.

```sh
bash tools/ComposeTextEditSurfaceProbe/run.sh --check
```

Live modes take keyboard focus. Run them only in an authorized desktop
session with the relevant editors available. The runner stops after a failed
check. It does not retry a write, close another process or grant permissions.
Use [the headless suites](../ComposeHeadless/README.md) during ordinary work.

```sh
bash tools/ComposeTextEditSurfaceProbe/run.sh --run --allow-desktop-focus
# Or for the spoken words check
bash tools/ComposeTextEditSurfaceProbe/run.sh --words --allow-desktop-focus
bash tools/ComposeTextEditSurfaceProbe/run.sh --guarded --allow-desktop-focus
```

`--guarded` deliberately refuses the first progress check. It requires an exact
16-unit prefix, the precise unattempted suffix and refusal of a second post
using the original capture. A new message on a separate capture exercises
combining marks, a joined emoji with skin tone, several writing systems,
newlines, code and repeated spaces. The oracle compares UTF-8 bytes after
settling and checks the final UTF-16 caret, foreground PID and sibling.
It then selects that synthetic draft and stops a separate replacement after
the editor acknowledges 16 units. The first unattempted letter must be
“d”. Reusing the capture must fail before selection preflight, with no
additional keystrokes, document change or lost selection boundary. This
reproduces the historical prefix under a controlled stop. It cannot
identify the cause of the original interruption.

`--check` builds the current Debug module and probe without opening an app.
`--run` needs an unlocked desktop and Accessibility trust for the actual probe
executable. It creates two fresh synthetic files under `/tmp`, asks macOS to open
both files in a new TextEdit instance, verifies the owned process, exact app
path, focused editor and document URL, and sets a known caret position. The
probe approves a synthetic fact for A, switches to B, checks that A's original
target fails verification, and holds a draft under A's verified identity. B must
have no facts and cannot recover A's draft. After returning to A, recovery must
succeed exactly once. Both editors must still contain their original text.
The probe rechecks the saved facts before inserting the recovered text into A and
polls TextEdit's accessibility value for the exact expected synthetic result.
It selects a known phrase, captures it through the opted-in production reader,
revalidates the selection, posts a replacement through the guarded insertion
path, and checks the exact result again. B must remain unchanged throughout.
It terminates only the process returned by its own launch request. Temporary
synthetic files are left for the OS to clear; no user file is altered.

Each `--run` writes an immutable content-free report under
`Build/ComposeRoadmap/U17-textedit-surface/run.*/report.json`, including failed
and blocked attempts. It binds the observed result to source, Debug library
and probe hashes. `--run` exits nonzero unless the
exact readbacks pass. The wrapper scans its evidence directory for privacy
canaries. A passing development probe is narrower than signed installed-app
certification and does not test spoken commands, real Keychain access or model-written replacements.
The coordinator tests separately exercise the command, provider boundary,
refinement, Undo, deletion, expiration and single insertion.

## Local speech without a writing provider

Install the Base English model in Cadence before running `--words`. The wrapper
synthesizes a Thursday request with a Friday correction using macOS speech.
It runs the Debug probe with outbound IP connections denied to that process.
This does not change the Mac's network settings or isolate system services.

The probe feeds 16 kHz audio through the production Compose coordinator and
WhisperKit, bypassing microphone hardware and the shortcut. It fails if any
writing provider is resolved or called, if either document changes during
review, if the transcript loses the two days or “morning”, or if TextEdit's
readback differs from the reviewed transcript after explicit insertion.
The second file must stay unchanged. The timing for review to event posting
includes the verification reads before Insert. It excludes readback settling.
The `words.log` file contains only timings and status. This exercises the
transcript-only action directly. The unavailable-model button and cloud
transport error are covered separately by rendered fixtures and native tests.

## Spoken two-document workflow

Use an unlocked desktop, Base English, the Samantha system voice, and a Mac
with the local Apple writing provider ready. These modes require macOS 26
or later. Choose the route being checked.

```sh
CADENCE_PROBE_DEVELOPMENT_SIGNING=1 bash tools/ComposeTextEditSurfaceProbe/run.sh --workflow --allow-desktop-focus
CADENCE_PROBE_DEVELOPMENT_SIGNING=1 bash tools/ComposeTextEditSurfaceProbe/run.sh --workflow-voice --allow-desktop-focus
CADENCE_PROBE_DEVELOPMENT_SIGNING=1 bash tools/ComposeTextEditSurfaceProbe/run.sh --workflow-refine --allow-desktop-focus
CADENCE_PROBE_DEVELOPMENT_SIGNING=1 bash tools/ComposeTextEditSurfaceProbe/run.sh --workflow-timeout --allow-desktop-focus
```

Each invocation creates two same-named files. Three independent probe
processes open them in newly launched instances of TextEdit. The first
compares storage approval and local writing approval, inspects a proposal,
checks that refusal leaves the store alone, corrects one client and sets up a
different fact in B. The second opens the encrypted store afresh, compiles a
request with the corrected fact and confirms an exact deletion. The third
checks the deletion after restart, forgets A independently of B and records
the approved synthetic fact for the spoken request.

- The menu route invokes the coordinator's menu entry point directly. The
  voice route recognizes a separate recovery utterance. Both switch focus
  before the first provider result, refuse recovery in B, check a fresh
  request in B, return to A and request exactly one reviewed insertion.
  The insertion observer forwards the approved text to the real system
  service, counts Return requests and never monitors global keystrokes.
- The refinement route checks the saved source, its deadline, a spoken
  request to shorten the draft, comparison, Undo, and a request without the
  fact. The retrieved record must still exist and both editors stay unchanged.

- The timeout route enables the original-cursor guard for this fixture. It
  holds a correctly bound local answer until the two-second timeout, chooses
  the original words and moves the actual TextEdit selection. It requires an
  insertion refusal before any event. A separate signed process changes a
  private pasteboard while the draft copy is pending. Only a fresh UUID with
  a matching synthetic sentinel is accepted. The runner then releases the
  old response, checks that the new clipboard content survives and verifies
  that the original words remain available until dismissal. No step reads
  or writes the general pasteboard.

The Python driver denies outbound IP connections to each child. A random
32-byte key goes through standard input. It uses an ephemeral key backend,
so this does not test Keychain prompts or relaunching the installed app.
The writing route can prepare a sentence locally. Its result does not
indicate that a generative model ran. The log admits only bounded status
information. Audio fixtures are discarded on exit. After an exact successful
readback the wrapper removes the two synthetic text files so a subsequent
TextEdit launch cannot restore them. Failed fixtures remain available for
diagnosis. An unrecognized window prevents the probe from quitting that
instance. No test sends a message or changes TextEdit preferences.

## Development signing

Set `CADENCE_PROBE_DEVELOPMENT_SIGNING=1` on the command that runs this probe or the standalone ComposeTestHost integration runner to use the project's Apple Development identity. The script verifies the Debug app, signs only its locally built executables and synthetic hosts, and compares their leaf certificates with the app's. A missing or unsuitable identity stops the run. No installation, permission change, notarization or publication occurs. The default build still works without an Apple Development identity.

## Window identity under pressure

The basic signed run also checks the explicit selection and current-application dictionary readers. A different document with the same filename must reject correction or deletion of the first document's fact.

Use `--focus --allow-desktop-focus` to check two windows, Find, minimize and restore, an active review panel, tab switching, a stalled Accessibility reply and a fresh TextEdit process. Use `--windows --allow-desktop-focus` to include the 16-window limit, the next document, replacement at the same path and retirement of a closed editor. Both use the English “Window” and “Merge All Windows” menu commands and require an unlocked, authorized Mac desktop.

These opt-in runs start their own TextEdit instance. The timeout check briefly suspends only that verified fixture process. It resumes it before evaluating the result. In the 17-document run, compare lost availability and latency separately from wrong-document access. The extra document must remain unavailable while all slots are occupied and must receive its own identity after a slot closes. No visible document is evicted just to make room.

## One-time local source checks

With permission to take focus and Accessibility already granted, run

```sh
bash tools/ComposeTextEditSurfaceProbe/run.sh --preview --allow-desktop-focus
```

This mode uses one new TextEdit instance and one controlled document. It sets the selection through Accessibility. It posts no key events and never copies, edits, records, invokes a model or changes a system permission. Its fixture contains composed and supplementary Unicode before the selection. Each separate production preview must return exactly its requested value. Moving the selection must refuse all four requests. Restoring the selection and withdrawing the in-memory grant must refuse all four again. Both the on-screen text and the file must remain byte-for-byte intact. The runner checks its owned window before closing. Existing documents are outside the fixture.

Filename access is explicitly disclosed as reading TextEdit's document URL to display the leaf. No file-system lookup, document memory key or filename fallback to the window title is permitted on this path. Code names come only from the previously authorized selection. The surrounding text query reads bounded ranges without reading the whole field. The independent test oracle may read the complete synthetic document to check its own input and unchanged result.
