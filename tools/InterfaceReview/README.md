# Private interface gallery

Run from the checkout with the testable macOS Debug product and modules from the same revision. The output must be new. The tool does not build Cadence, open a visible window, use the microphone, send keystrokes or read the screen.

```sh
python3 -B tools/InterfaceReview/review.py "$CADENCE_INTEGRATION_DERIVED_DATA" \
  "$PWD/Build/CadenceEvidence/interface-review-01"
```

Each of the three processes gets a temporary home, an isolated meeting journey, a unique defaults domain and a separate background-only bundle containing the real app icons. The sandbox blocks outbound IP connections, access to regular Cadence storage, Documents and Desktop, and writes into the real home directory. Only generated notes, calendar entries, profiles, vocabulary and review text are staged. The host stops if its own windows ever become visible during layout or it becomes active. No global hotkey registration is needed.

The workspace group renders the default configuration with Compose enabled and meetings off. It includes Today at 980 and 1228 points, permission and model setup, history with example dictations, Settings and onboarding. The full group enables meetings and Compose. The disabled group hides both. The provider and model states in these examples are simulated.

The workspace group also captures the expanded TextEdit options, Slack and Codex Compose examples, advanced instructions and the recording pill during listening, Compose, successful polishing and keyboard delivery without cursor evidence. The editor uses synthetic instructions with saving disabled.

Settings runs at 384, 520, 560 and 720 points. The smallest width is the content area of the 420-point Settings window after padding. The native category picker switches to tabs at 560 points. Each Settings capture checks the scroll view bounds and rejects content that requires horizontal scrolling.

Open `index.html` locally to compare light, dark and high-contrast Aqua. The third column requests a larger SwiftUI type size, reduced motion, reduced transparency and differentiation without color. Fixed fonts may stay the same size. Preferences on the Mac are unchanged. Select an image for the full-size view. The receipt includes the binary, source, resource and manifest hashes. Each manifest includes the PNG hashes, point dimensions, scroll extent and actual offset. The renderer moves the underlying scroll view and checks each reached offset before saving. It separately visits the long calendar message, the meeting list and the frontmost History detail.

The menu shows the actual menu content in a stack. The meeting split view is inspected as a sidebar and a detail surface. The gallery is evidence for the layout and content audit. It cannot establish system menu chrome, focus traversal, speech output, live permissions, animation timing or second-display behavior. Check those separately.

The Compose views include the floating and attached overlays with undo and redo, incomplete insertion, copy-only recovery, paused drafts, saved-fact removal and retry. The size example uses the local Largest setting. The editor uses the same draft and size. The larger accessibility request can enlarge it further. The 520- and 720-point standalone panels are test fixtures. The normal app uses the overlay.

A column with larger text may have more pages. Every top, intermediate and bottom frame declares the total number of steps for its own view. The gallery rejects missing or extra steps, a missing appearance, changed images and changed inputs. Shorter columns mark where they end. The renderer requires overlapping positions and stops above 64 scroll steps. Preserve a frozen build while the gallery is rendering.

The full gallery also exercises all four remote provider setup choices at the 520 × 480 point minimum. Each appearance includes the first and last reachable disclosure text and a failed validation with an empty key. Model selection, connection and practice closures are inert. The Advanced example uses a reserved domain. No request is sent and the fixture never owns a credential.

## Accessibility of local views

The renderer requests SwiftUI accessibility inside the synthetic views. It uses the public AppKit child, role, identifier and label methods on its own hosting view. It compares only static text values to the visible phase heading. It never requests an editable value, changes a system preference, starts VoiceOver or inspects another process.

The full group requires 32 hierarchies per appearance. These cover 12 states each for attached and floating Compose, the recording indicator, dictation history list and detail, the empty meeting view and four calendar sidebars. The checks reject decorative images exposed as separate items and require the corresponding status, action or field. They include the Keep and Forget controls for a single fact and for the whole document. A missing hierarchy fails the run. A top frame records the number of local elements visited. The receipt gives the number of checked hierarchies.

The workspace group adds seven local checks per appearance. Four cover navigation in the full window. Three mount the same shortcut guide separately because the offscreen scroll view can hide its children. They check the Dictation and Compose actions and which setup link is present. The combined run covers 117 local hierarchies. In the Compose overlays, a copy-only review must have one Copy control and no Insert control.

These observations cannot establish traversal order, focus, speech, live announcements or the complete assistive-technology tree of a visible application. In particular, an offscreen scroll view can expose only some of its descendants. Use the separate signed keyboard and VoiceOver checks for those requirements.

History and the meeting lists can initially report an estimated height. Before scoring these lists the runner traverses the rows, returns to the top and requires a stable pass. The capture checks the live extent throughout. The manifest records distance from the top and validates the expected position of every frame. A scroll offset of zero cannot certify a nonempty bottom. Earlier galleries retained the initial estimate and can stop short of the last row.
