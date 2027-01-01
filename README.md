# Cadence

Fast local dictation for macOS.

Cadence is a menu bar app for push-to-talk dictation. Hold a shortcut, speak, and release to insert your words at the cursor. Optional Compose mode can refine a transcript with a model provider you configure before you insert, copy, or discard it.

You can check another app while speaking. Return to the same cursor before releasing the shortcut and dictation continues as usual. Finish in another app and Cadence asks **Where should this go?** Choose the original app, the current cursor, or **Copy text**. If you see **Return to** instead of **Insert in**, place your cursor after switching back and confirm the insertion.

## Development status

Start with the [completion checklist](docs/research/wispr-flow/CADENCE_COMPLETION_CHECKLIST.md) and [169-item ledger](docs/cadence-169-ledger.md). The [platform and editor matrix](docs/cadence-capabilities.md) distinguishes available features from previews. The [verification record](docs/cadence-verification.md) identifies the builds used for native, signed desktop and recovery checks. The [private release candidate](docs/cadence-candidate-review.md) remains withheld. Context, memory and conversation adapters default off.

Open [the four-step walkthrough](docs/cadence-walkthrough.html) locally from the checkout to hear a synthetic request, compare an edit, replay a two-document recovery and inspect [paired timing measurements](docs/cadence-speech-comparison.md). It works offline. The simulated Slack and Claude screens illustrate review controls. The [candidate notes](docs/cadence-candidate-notes.md), [development history](docs/cadence-development-evidence.md) and [codebase guide](docs/codebase-guide.md) cover implementation and remaining limitations.

## Design

Cadence is designed as a quiet menu bar utility: recent transcripts stay front and center, shortcut controls stay compact, and the recording pill appears only while dictation is active.

![Cadence app design with compact transcript list and recording pill](docs/assets/cadence-design.png)

## Features

- Hold-to-talk and press-to-start dictation modes, enabled separately or together with different shortcuts.
- Local WhisperKit transcription.
- Direct text insertion into the focused Mac app.
- Optional app-aware Compose rewriting with user-configured model providers.
- Guided setup for Microphone, Accessibility, and Input Monitoring permissions.
- Simple quality presets with advanced model/audio controls when needed.
- Optional privacy-safe analytics. Audio and transcript text are not sent to analytics.

## Download

Cadence can be downloaded directly from this repository:

[Download Cadence.dmg](releases/Cadence.dmg)

Cadence will also be distributed through GitHub Releases as a DMG:

[Download the latest Cadence release](https://github.com/darshshah981/Cadence/releases/latest)

The release artifact should always be the production DMG:

```text
Cadence.dmg
```

Do not distribute:

```text
Cadence Debug.app
Cadence Debug.dmg
```

Create the GitHub release DMG with:

```zsh
scripts/package_release.sh
```

The script builds the Release configuration, creates a DMG, notarizes it, staples the notarization ticket, validates Gatekeeper acceptance, and writes:

```text
Build/Release/Cadence.dmg
```

## Setup

On first launch, Cadence asks for the permissions macOS requires for dictation:

- **Microphone** to record while you dictate.
- **Accessibility** to insert text into the focused app.
- **Input Monitoring** so global shortcuts work outside Cadence.

In the current development source, choose **Download** during onboarding or under **Settings → Dictation → Speech and cleanup** if the speech model is missing. Check the model name and estimated size. Meetings use Base English separately when another model is selected for Dictation. Existing installations may still use an earlier setup flow.

Dictation and Compose can share one prepared speech model. **Fast** and **Accurate** change the recognition effort while keeping that selection. For newer words, people and product names, see the [built-in vocabulary](docs/cadence-speech-vocabulary.md). You can turn it off under **Settings → Dictation → Dictionary** and keep your own spellings.

Cadence may ask you to restart the app after granting permissions because macOS sometimes requires a relaunch before new trust settings take effect.

Cadence uses [PermissionFlow](https://github.com/jaywcjlove/PermissionFlow) to open the correct System Settings pane and present a draggable Cadence app card when macOS requires the app to be added manually.

## What will Cadence write in this app?

Open **Settings → By app** to compare the two shortcuts. Choose **View or add an app** to look up another editor. You can preview a rule and cancel without saving it.

| Shortcut | What happens | Where to change it |
| --- | --- | --- |
| **Dictation** | Types your words. Cleanup can adjust spelling, punctuation and spacing. For example, Slack skips the final space when app cleanup is enabled. | **Settings → Dictation** |
| **Compose** | Drafts text for review using the app where you started. Slack can get a short message and Codex a coding prompt. | **Settings → By app → Edit** |

The switches beside apps control Compose only. An enabled saved rule takes priority over your default Compose style. Choose **Extra instructions for Compose** for a preference such as “Use one paragraph.” Open **Full instructions** only to view or replace the underlying prompt.

**Apple TextEdit only** groups options specific to Apple’s TextEdit app. A **project style** is a tone and length you choose from the menu bar for one recording. Opening a folder or workspace never selects it. Archived writing profiles are kept for reference.

The sparkle beside the app name means Cadence may clean up the transcript or draft a message. **Polished** means the output differs from the recognized words. For a local transcript you can review first, choose **Record words only…** from the menu bar.

| After dictating | What to do |
| --- | --- |
| **Done** or **Polished** | The cursor advanced as expected. Read the result before sending. |
| **Keys sent** | Cadence sent all the keystrokes, but the editor didn't report a cursor position. If your words are there, you're done. |
| **Check editor** | Typing may have stopped partway. Compare the result with History and copy only the missing words. |
| **Not inserted** | Cadence stopped before typing. Choose **Copy dictation that wasn’t inserted** from the Cadence menu and paste in the intended field. |
| **Copied** | Your words are on the clipboard. Paste them where you want them. |

## Privacy

Cadence transcribes dictation locally. Cloud Compose can send speech-derived text, expanded shortcuts, writing instructions and exact literals to the provider you explicitly configure. Project labels stay in local preferences. Optional analytics are disabled by default and do not include audio, transcript text, vocabulary terms, exact shortcut keys, or dictated app names.

Read the privacy note: [docs/privacy.md](docs/privacy.md)

## Development

Build and launch the debug app:

```zsh
./script/build_and_run.sh
```

### Google sign-in

Google Calendar sign-in uses a Google OAuth desktop client owned by the app.
Users only see `Continue with Google`; they should never enter OAuth developer
credentials or their Gmail password into Cadence.

For local development, create this ignored file:

```zsh
mkdir -p local
$EDITOR local/google-oauth.env
```

Add:

```sh
GOOGLE_OAUTH_CLIENT_ID=your-desktop-oauth-client-id.apps.googleusercontent.com
GOOGLE_OAUTH_CLIENT_SECRET=your-desktop-oauth-client-secret
```

Cadence uses Google's desktop-app loopback flow. The app starts a temporary
`127.0.0.1` callback listener only while sign-in is active, so no custom
redirect URI needs to be registered in Google Cloud.
The desktop OAuth client secret is app-owned local build configuration; users
never enter it, and they should never enter their Gmail password into Cadence.

Check the local Google config:

```zsh
./script/build_and_run.sh --google-config
```

Install the debug app locally:

```zsh
scripts/install_dev_app.sh
```

Run tests:

```zsh
xcodebuild test -project Cadence.xcodeproj -scheme Cadence -configuration Debug -destination 'platform=macOS' -quiet
```

Regenerate the Xcode project after changing `project.yml`:

```zsh
xcodegen generate
```

## Release Checklist

Before publishing a GitHub Release:

- Build `Release`, not `Debug`.
- Confirm the app name is `Cadence.app`, not `Cadence Debug.app`.
- Sign with `Developer ID Application`.
- Notarize and staple.
- Verify with `spctl`.
- Upload `Build/Release/Cadence.dmg`.
