# Neutral fields in Chrome

This attended macOS check launches a separate installed browser process. It needs an unlocked desktop, Accessibility and permission to post keyboard events. Use a quiet desktop. The probe stops if it loses the target. Run one browser at a time with a matching, testable Cadence Debug build.

```sh
export CADENCE_INTEGRATION_DERIVED_DATA=/path/to/DebugDerivedData
tools/NeutralBrowserProbe/run.sh --chrome
tools/NeutralBrowserProbe/run.sh --chrome-beta
```

The browser uses a new temporary home, profile and local page. Sync, extensions and browser background networking are disabled. The page has no scripts, submissions or remote resources. The check uses no real account, no address bar input and no clipboard. It examines the Accessibility tree of its own process and requires a separate random label on every field before typing. It terminates that process and removes its temporary profile on normal completion.

The checks cover the installed browser's text input, search field, editable region, multiline area, settings-like input, inert button and empty password field. The last two must receive no events. The first five must contain exactly the generated text. A second attempt on the same capture must post nothing. The production Compose service checks its pinned target, verifies the focused field and emits Unicode events. The last event delivery step is restricted to the fixture process. Only the five randomly tagged ordinary fields are read back. Output contains case names, browser version, role and decision codes, counts and booleans.

These are browser controls on a synthetic page. The results cannot certify a particular website, third-party editor, terminal, chat client or the installed Cadence build. The probe does not submit a form or send a message.
