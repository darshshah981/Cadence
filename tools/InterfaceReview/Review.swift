import AppKit
import CryptoKit
import Foundation
import SwiftUI
@testable import Cadence

/// The host never orders a window in, joins the menu bar, reads the display
/// or posts input. Scroll only the private NSScrollView instances below.
@main @MainActor
private enum InterfaceReview {
    enum Failure: Error { case isolation, bitmap, navigation, missingScroll, accessibility }
    struct Frame: Encodable {
        let name: String
        let width: Int
        let height: Int
        let scrollExtent: Int
        let scrollOffset: Int
        let scrollSteps: Int
        let sha256: String
        let accessibilityElementsChecked: Int?
    }

    static var frames: [Frame] = []
    static let root = URL(fileURLWithPath: FileManager.default.currentDirectoryPath, isDirectory: true)
    static let paragraph = "Please review the provisional schedule with Jo. Keep the 3:30 PM IST meeting tentative. "
    static let draft = String(repeating: paragraph + "\n", count: 15)
    static let warning = "The local folder is unavailable. Your changes are still in this window. Check storage and try saving again."

    static func main() {
        setbuf(stdout, nil)
        let app = NSApplication.shared
        app.setActivationPolicy(.prohibited)
        Task { @MainActor in
            do {
                guard ScribeLaunchFixtures.offscreenReview, ScribeLaunchFixtures.usesIsolatedRuntimeStorage,
                      let id = ScribeLaunchFixtures.meetingJourneyID,
                      root.lastPathComponent.hasPrefix("cadence-interface-"),
                      root.deletingLastPathComponent().resolvingSymlinksInPath().path ==
                        URL(fileURLWithPath: "/private/tmp", isDirectory: true).resolvingSymlinksInPath().path,
                      URL(fileURLWithPath: NSHomeDirectory()).resolvingSymlinksInPath().path ==
                        root.appendingPathComponent("home", isDirectory: true).resolvingSymlinksInPath().path
                else { throw Failure.isolation }
                let mode = ProcessInfo.processInfo.environment["CADENCE_REVIEW_MODE"] ?? "full"
                let meetingFolder = FileManager.default.temporaryDirectory
                    .appendingPathComponent("CadenceRecordingChecks", isDirectory: true)
                    .appendingPathComponent(id.uuidString, isDirectory: true)
                guard !FileManager.default.fileExists(atPath: meetingFolder.path),
                      meetingFolder.deletingLastPathComponent().resolvingSymlinksInPath().path ==
                        FileManager.default.temporaryDirectory.resolvingSymlinksInPath()
                            .appendingPathComponent("CadenceRecordingChecks", isDirectory: true).path
                else { throw Failure.isolation }
                guard let icon = NSImage(named: "AppIcon"), NSImage(named: "GoogleG") != nil else {
                    throw Failure.bitmap
                }
                app.applicationIconImage = icon
                let model = AppModel()
                guard let journey = model.recordingJourney, journey.id == id, journey.meetingReview,
                      journey.meetingDirectory.standardizedFileURL == meetingFolder.standardizedFileURL
                else { throw Failure.isolation }
                let enabled = ProcessInfo.processInfo.environment["CADENCE_GRANOLA_ENABLED"] == "1"
                guard ["full", "settings", "smoke", "disabled", "workspace"].contains(mode),
                      model.featureFlags.granolaEnabled == enabled,
                      model.featureFlags.scribeEnabled == (mode != "disabled")
                else { throw Failure.navigation }
                print("meetings", enabled, "compose", model.featureFlags.scribeEnabled)
                try await run(model, mode: mode)
                guard !frames.isEmpty, !NSApp.isActive, !NSApp.windows.contains(where: \.isVisible) else {
                    throw Failure.isolation
                }
                let encoder = JSONEncoder()
                encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
                try encoder.encode(frames).write(to: root.appendingPathComponent("frames/manifest.json"),
                                                 options: .withoutOverwriting)
                UserDefaults.standard.removePersistentDomain(forName: "com.darshshah.Cadence.debug.recording." + id.uuidString)
                print("saved", frames.count, "visible windows 0")
                exit(0)
            } catch {
                print("Review stopped", (error as? Failure).map(String.init(describing:)) ?? "platform")
                exit(1)
            }
        }
        app.run()
    }

    static func run(_ model: AppModel, mode: String) async throws {
        let sample = mode == "smoke"
        let variants: [(String, Bool, Bool)] = sample ? [("light", false, false)]
            : [("light", false, false), ("dark", true, false), ("large", false, true)]
        for (label, dark, large) in variants {
            let render = Renderer(label: label, dark: dark, large: large)
            model.stageInterfaceReview(history: [], meetings: [], events: [], shortcuts: [])
            if mode == "workspace" {
                // Stock configuration: Compose on, meeting features off. Use
                // meaningful, synthetic examples as well as the long stress cases.
                guard !model.featureFlags.granolaEnabled, model.featureFlags.scribeEnabled else {
                    throw Failure.navigation
                }
                await model.stageVoiceGuideReview(permissionGranted: false)
                try await render.capture("home-permissions", 980, 640, MainWindowView.review(.home, model: model))
                try await render.capture("guide-permissions", 680, 246, CadenceVoiceGuide(appModel: model, openSettings: { _ in }))
                await model.stageVoiceGuideReview(permissionGranted: true, needsModel: true)
                try await render.capture("home-model", 980, 640, MainWindowView.review(.home, model: model))
                try await render.capture("guide-model", 680, 246, CadenceVoiceGuide(appModel: model, openSettings: { _ in }))
                await model.stageVoiceGuideReview(permissionGranted: true)
                let examples = [
                    "Can we move the design review to Thursday morning? I’ll send the updated sketches today.",
                    "Thanks for the notes, Sam. I’ve added your examples to the introduction and shortened the closing section.",
                    "Pick up coffee and oat milk on the way home.",
                    "The next chapter opens with the first train arriving at the coast."
                ]
                let history = examples.enumerated().map { index, text in
                    TranscriptHistoryItem(id: UUID(), text: text, createdAt: Date().addingTimeInterval(-Double(index * 780)),
                                          composeOriginalText: index == 1 ? "Thank Sam for the notes and summarize my edits." : nil)
                }
                model.stageInterfaceReview(history: history, meetings: [], events: [], shortcuts: [])
                try await render.capture("home-ready", 980, 640, MainWindowView.review(.home, model: model))
                try await render.capture("guide-ready", 680, 246, CadenceVoiceGuide(appModel: model, openSettings: { _ in }))
                try await render.capture("home-ready", 1228, 768, MainWindowView.review(.home, model: model))
                try await render.capture("history-ready", 980, 640, MainWindowView.review(.history, model: model))
                model.selectSettingsCategory(.general)
                try await render.capture("workspace-general", 980, 640, MainWindowView.review(.settings, model: model))
                model.selectSettingsCategory(.scribe)
                try await render.capture("workspace-compose", 1228, 768, MainWindowView.review(.settings, model: model))
                try await render.writingSettings(model)
                model.replayOnboarding()
                try await render.capture("workspace-welcome", 820, 560, OnboardingView(appModel: model))
                model.skipOnboarding()
                continue
            }
            if mode == "disabled" {
                try await render.capture("home-disabled", 980, 640, MainWindowView.review(.home, model: model))
                try await render.capture("disabled-menu", 340, 490, VStack(alignment: .leading, spacing: 8) {
                    CadenceMenuBarMenu(appModel: model)
                }.padding(10))
                model.selectSettingsCategory(.general)
                try await render.capture("disabled-settings", 720, 560, SettingsView(appModel: model))
                guard !model.availableOnboardingSteps.contains(.scribe),
                      !model.featureFlags.granolaEnabled else { throw Failure.navigation }
                continue
            }
            if mode != "settings" {
                try await render.capture("home-empty", 980, 640, MainWindowView.review(.home, model: model))
                try await render.capture("history-empty", 980, 640, MainWindowView.review(.history, model: model))
                try await render.capture("meeting-sidebar-empty", 220, 620, MeetingNotesView(appModel: model).reviewSidebar)
                try await render.capture("meeting-empty", 759, 640, MeetingNotesView(appModel: model, presentation: .embedded))
                if !sample {
                    try await render.capture("menu", 340, 490, VStack(alignment: .leading, spacing: 8) {
                        CadenceMenuBarMenu(appModel: model)
                    }.padding(10))
                    try await render.providerSetup()
                    model.replayOnboarding()
                    for (index, step) in model.availableOnboardingSteps.enumerated() {
                        guard step == model.currentOnboardingStep else { throw Failure.navigation }
                        try await render.capture("onboard-" + step.rawValue, 820, 560, OnboardingView(appModel: model))
                        if index + 1 < model.availableOnboardingSteps.count { model.advanceOnboarding() }
                    }
                    model.skipOnboarding()
                    let original = model.composeReadingSize
                    model.setComposeReadingSize(.largest)
                    guard model.composeReadingSize == .largest else { throw Failure.navigation }
                    try await render.overlayStates(localSize: model.composeReadingSize)
                    model.setComposeReadingSize(original)
                }
            }
            let history = (0..<18).map { n in
                var item = TranscriptHistoryItem(id: UUID(), text: n == 0 ? draft : "Review number \(n). " + paragraph,
                    createdAt: Date().addingTimeInterval(Double(-n * 900)), composeOriginalText: n % 2 == 0 ? paragraph : nil)
                if n % 3 == 0 { item.deliveryNotice = .checkEditor }
                return item
            }
            let meetings = (0..<14).map { n in
                MeetingNote(title: "Quarterly research review \(n) — " + paragraph, userNotes: draft,
                    transcriptSegments: [.init(text: paragraph, startTime: 12, endTime: 35)])
            }
            let events = (0..<6).map { n in
                GoogleCalendarEvent(id: "review-\(n)", title: "Planning review \(n) — " + paragraph,
                    startDate: Date().addingTimeInterval(3600 + Double(n * 60)),
                    endDate: Date().addingTimeInterval(5400 + Double(n * 60)),
                    meetingURL: nil, calendarURL: nil, attendeeEmails: ["a@example.invalid", "b@example.invalid"])
            }
            let shortcuts = (0..<8).map { n in
                PersonalShortcut(trigger: "share the weekly project update number \(n)", template: paragraph + paragraph,
                                 isEnabled: n % 2 == 0,
                                 scope: n % 3 == 0 ? .application("com.apple.TextEdit") : .global)
            }
            model.stageInterfaceReview(history: history, meetings: meetings, events: events,
                                       shortcuts: shortcuts, warning: warning, loading: true)
            if mode != "settings" && !sample {
                for (name, destination) in [("home-offline", MainWindowView.ReviewDestination.home),
                                            ("notes", .notes), ("ask", .ask), ("history", .history),
                                            ("history-detail", .historyDetail)] {
                    try await render.capture(name, 980, 640, MainWindowView.review(destination, model: model))
                }
                try await render.capture("menu-connected", 340, 580, VStack(alignment: .leading, spacing: 8) {
                    CadenceMenuBarMenu(appModel: model)
                }.padding(10))
                try await render.capture("meeting-sidebar", 260, 620, MeetingNotesView(appModel: model).reviewSidebar)
                model.stageInterfaceReview(history: history, meetings: meetings, events: events, shortcuts: shortcuts,
                                           warning: String(repeating: "Calendar synchronization was interrupted. ", count: 7)
                                             + "Check the connection and try again.")
                try await render.capture("meeting-sidebar-recovery", 220, 500, MeetingNotesView(appModel: model).reviewSidebar)
                try await render.capture("meeting-sidebar-message", 220, 500, MeetingNotesView(appModel: model).reviewSidebar)
                try await render.capture("meeting-detail", 759, 640,
                                         MeetingNotesView(appModel: model, presentation: .embedded))
                model.stageInterfaceReview(history: history, meetings: meetings, events: events, shortcuts: shortcuts)
                try await render.capture("calendar", 1228, 768, MainWindowView.review(.home, model: model))
            }
            for width in sample ? [520] : [384, 520, 560, 720] {
                let categories: [SettingsCategoryID] = sample ? [.general, .dictation] :
                    SettingsCategoryID.visibleCategories(scribeEnabled: model.featureFlags.scribeEnabled,
                                                         granolaEnabled: model.featureFlags.granolaEnabled)
                for category in categories {
                    model.selectSettingsCategory(category)
                    guard category == model.settingsPresentationState.selectedCategory else { throw Failure.navigation }
                    if category == .advanced { model.setAdvancedSettingsExpanded(true) }
                    try await render.capture("settings-" + category.rawValue, width, 560, SettingsView(appModel: model))
                }
                if mode != "settings" && [520, 720].contains(width) {
                    try await render.panelStates(width: width, sample: sample)
                }
            }
        }
    }

    struct Renderer {
        let label: String
        let dark: Bool
        let large: Bool

        @MainActor func writingSettings(_ model: AppModel) async throws {
            // Only synthetic app references and instructions enter the gallery.
            try await capture("writing-textedit", 520, 560, SettingsView.reviewTextEdit(model))
            for (name, identifier, family) in [
                ("Slack", "com.tinyspeck.slackmacgap", ScribeEnvironmentFamilyID.messaging),
                ("ChatGPT", "com.openai.codex", .coding)
            ] {
                let isCustom = family == .messaging
                let config = try ApplicationConfiguration(
                    application: ApplicationReference(
                        bundleIdentifier: identifier, lastKnownBundleURL: URL(fileURLWithPath: "/Applications/" + name + ".app"),
                        lastKnownDisplayName: name
                    ),
                    isEnabled: true, familyID: family, presetSelection: .familyDefault,
                    customGuidance: isCustom ? try ScribeCustomGuidance("Use one short paragraph.") : nil,
                    revision: 1
                )
                try await capture("writing-" + family.rawValue, 522, 496,
                                  ApplicationPromptEditorSheet.review(config, expanded: false))
                if isCustom {
                    try await capture("writing-advanced", 522, 560,
                                      ApplicationPromptEditorSheet.review(config, expanded: true))
                }
            }
            for (name, visual, cue) in [
                ("listening", HUDVisualState.recording(triggerMode: .holdToTalk, showsHint: false), HUDWritingCue.cleanupEnabled),
                ("polished", .success, .polished),
                ("keys-sent", .keysSent, .polished),
                ("compose", .scribeRecording, .composing)
            ] {
                let hud = HUDViewModel()
                hud.setReducedMotion(true)
                hud.position = name == "keys-sent" ? .bottomRight : .bottomCenter
                hud.applyApplicationPresentation(.init(
                    identity: nil, displayName: "Editor", icon: NSImage(named: "AppIcon"), iconSource: nil,
                    kind: .knownApplication, presentationRevision: 1, pinID: nil
                ))
                hud.apply(.init(visualState: visual, subtitle: "", level: 0.42, waveformLevels: [0.1, 0.7, 0.9, 0.46],
                                isVisible: true, showsSubtitle: false, writingCue: cue))
                hud.finishMorph()
                try await capture("writing-" + name, 308, 50, HUDView(model: hud))
            }
        }

        @MainActor func panelStates(width: Int, sample: Bool) async throws {
            let setup = ScribeProviderSetupView(onDeviceUnavailableReason: "Local writing is unavailable on this Mac.",
                onSelectOnDevice: {}, onConnectDeepSeek: { _ in }, onConnectOpenAI: { _, _ in },
                onConnectOpenRouter: { _, _ in }, onAcceptDisclosure: { _, _ in }, onDiscoverModels: { _, _, _, _ in [] },
                onConnectAdvanced: { _, _, _ in }, onGeneratePractice: { "" }, onSwitchProvider: { _ in }, onDismiss: {})
            try await capture("provider", width, 520, setup)
            let result = ScribeResult(requestID: UUID(), text: draft)
            let variants: [(String, ScribeSessionState)] = [
                ("review", .reviewing(result)), ("waiting", .generatingSlow(requestID: UUID())),
                ("offline", .failed(requestID: UUID(), error: .offline)), ("recovery", .insertionRecovery(result))]
            for (key, state) in variants.prefix(sample ? 1 : 4) {
                let model = ScribePanelViewModel()
                model.setPanelWidth(CGFloat(width))
                model.apply(state: state, failureMessage: key == "offline" ? ScribeProviderError.offline.userMessage : nil,
                            literalTranscript: paragraph, environmentCue: "Email · Professional",
                            targetDisplayName: "Research planning and follow-up", exactLiterals: [], canRetryGeneration: true)
                try await capture("panel-" + key, width, 460, ScribePanelView(model: model))
            }
        }

        @MainActor func overlayStates(localSize: ComposeReadingSize) async throws {
            let result = ScribeResult(requestID: UUID(), text: paragraph)
            let request = result.requestID
            let ready = ScribeNotchPresentation(content: .ready(result), pill: .scribed)
            let states: [(String, ScribeNotchPresentation)] = [
                ("", .init(content: .ready(ScribeResult(requestID: UUID(), text: draft)), pill: .scribed)),
                ("-versions", ready),
                ("-size", ready),
                ("-edit", ready),
                ("-copy-only", ready),
                ("-partial", .init(content: .insertionRecovery(
                    message: "Check the editor before continuing. Some words may already be there.", result: result
                ), pill: .failed)),
                ("-save", .init(content: .persistentMemoryProposal(.init(
                    requestID: request, proposalID: UUID(), fact: paragraph
                )), pill: .scribed)),
                ("-replace", .init(content: .persistentMemoryProposal(.init(
                    requestID: request, proposalID: UUID(), fact: paragraph, replacingFact: "Original project schedule."
                )), pill: .scribed)),
                ("-forget-all", .init(content: .persistentMemoryForgetProposal(.init(
                    requestID: request, proposalID: UUID(), factCount: 2
                )), pill: .scribed)),
                ("-forget", .init(content: .persistentMemoryForgetProposal(.init(
                    requestID: request, proposalID: UUID(), factCount: 2, selectedFact: paragraph
                )), pill: .scribed)),
                ("-paused", .init(content: .memoryNotice(.init(
                    requestID: request, title: "Draft paused", detail: "The previous draft is still available.",
                    lifetime: .init(source: .pausedDraft, expiresAt: Date().addingTimeInterval(600))
                )), pill: .scribed)),
                ("-retry", .init(content: .failure(
                    message: "The provider could not finish. Your words are still available.",
                    literalTranscript: paragraph, recovery: .retryGeneration
                ), pill: .failed, literalFailureGeneration: 1))
            ]
            for hardware in [false, true] {
                for (suffix, state) in states {
                    let model = ScribeNotchViewModel()
                    model.configureDisplay(hasHardwareNotch: hardware)
                    model.setReducedMotion(large)
                    model.apply(state)
                    if ["-versions", "-copy-only", "-partial"].contains(suffix) {
                        model.revisionNavigation = .init(current: request, previous: UUID(), next: UUID())
                        model.updateRefinement(canRefineReviewedDraft: true, canUndoRefinement: true,
                                               unavailableReason: nil, isRefining: false)
                    }
                    if ["-size", "-edit"].contains(suffix) { model.readingSize = localSize }
                    if ["-versions", "-edit"].contains(suffix) {
                        model.updateEditableDraft(.init(id: request, ordinal: 2, text: paragraph,
                                                        source: .voiceRefinement, revisionInstruction: nil))
                    }
                    if suffix == "-edit" {
                        model.beginEditing(request)
                        guard model.editingID == request else { throw Failure.navigation }
                    }
                    if suffix == "-copy-only" { model.cursorCopyReason = .missingRange }
                    if suffix == "-partial" {
                        model.updateInsertionOutcomeUncertain(true)
                        model.unsentRecovery = .init(id: UUID(), postedUTF16: 16, usedOriginalWords: false,
                                                     requestID: request, versionID: request)
                    }
                    try await Task.sleep(for: .milliseconds(190))
                    let size = ScribeNotchMotion.canvasSize
                    let name = (hardware ? "notch" : "notch-floating") + suffix
                    try await capture(name, Int(size.width), Int(size.height),
                                      ScribeNotchView(model: model).environment(\.colorScheme, .dark),
                                      heading: suffix == "-edit" ? "Local edit" : model.statusText)
                }
            }
            let hud = HUDViewModel()
            var overlay = HUDRecordingOverlay()
            hud.position = .bottomRight
            guard let state = overlay.set(.meeting(.microphoneAndSystemAudio)) else { throw Failure.navigation }
            hud.apply(state)
            try await capture("bar", Int(HUDMetrics.compactWidth), 44, HUDView(model: hud))
        }

        @MainActor func providerSetup() async throws {
            for (name, choice) in [("deepseek", ScribeProviderSetupChoice.deepSeek),
                                   ("openai", .openAI), ("router", .openRouter), ("advanced", .advanced)] {
                for stage in ["disclosure", "key"] {
                    let setup = ScribeProviderSetupModel()
                    setup.choose(choice)
                    if choice == .advanced {
                        setup.advancedBaseURL = "https://provider.example/api/v1"
                        setup.advancedModel = "example-model"
                        setup.submitAdvancedConfiguration()
                    }
                    guard setup.stage == .disclosure else { throw Failure.navigation }
                    if stage == "key" {
                        setup.acceptDisclosure()
                        setup.validationFailed("Could not validate the model. Check the key and try again.")
                    }
                    let view = ScribeProviderSetupView(
                        model: setup, onDeviceUnavailableReason: nil,
                        onSelectOnDevice: { throw Failure.isolation },
                        onConnectDeepSeek: { _ in throw Failure.isolation },
                        onConnectOpenAI: { _, _ in throw Failure.isolation },
                        onConnectOpenRouter: { _, _ in throw Failure.isolation },
                        onAcceptDisclosure: { _, _ in throw Failure.isolation },
                        onDiscoverModels: { _, _, _, _ in [] },
                        onConnectAdvanced: { _, _, _ in throw Failure.isolation },
                        onGeneratePractice: { throw Failure.isolation },
                        onSwitchProvider: { _ in }, onDismiss: {}
                    )
                    try await capture("setup-\(name)-\(stage)", 520, 480, view)
                }
            }
        }

        // Query only the local, generated view. SwiftUI children implement
        // AppKit's public selectors without always declaring the full protocol.
        // Never request the value of an editable field or follow another window.
        @MainActor func checkAccessibility(_ host: NSView, name: String, heading: String?) throws -> Int? {
            let calendar = name.hasPrefix("meeting-sidebar")
            // In a never-ordered panel, AppKit can return a scroll area with
            // zero AX children. Check the workspace shell and mount the exact
            // same guide separately to inspect its controls, never private text.
            let home = ["home-ready", "home-model", "home-permissions"].contains(name)
            let guide = ["guide-ready", "guide-model", "guide-permissions"].contains(name)
            guard heading != nil || calendar || home || guide || ["meeting-empty", "bar", "history", "history-detail"].contains(name) else { return nil }
            var seen = Set<ObjectIdentifier>()
            var elements = [AnyObject]()
            func visit(_ node: AnyObject) throws {
                guard seen.insert(ObjectIdentifier(node)).inserted else { return }
                guard seen.count < 2_000 else { throw Failure.accessibility }
                elements.append(node)
                for child in node.accessibilityChildren?() ?? [] { try visit(child as AnyObject) }
            }
            try visit(host)
            func require(_ condition: Bool, line: Int = #line) throws {
                guard condition else {
                    print("Accessibility mismatch", label, name, "line", line)
                    throw Failure.accessibility
                }
            }
            func named(_ identifier: String, _ spoken: String? = nil) -> Bool {
                let matches = elements.filter { $0.accessibilityIdentifier?() == identifier }
                guard matches.count == 1, let node = matches.first,
                      let text = node.accessibilityLabel?() ?? node.accessibilityTitle?(), !text.isEmpty else { return false }
                return spoken == nil || spoken == text
            }
            // All standalone images on these fixtures are decorative. Checks
            // on actual controls prevent an empty hierarchy from passing.
            try require(!elements.contains { $0.accessibilityRole?() == .image })
            if let heading {
                let matches = elements.filter { node in
                    guard node.accessibilityRole?() == .staticText else { return false }
                    let value: (() -> Any?)? = node.accessibilityValue
                    return value?() as? String == heading || node.accessibilityLabel?() == heading
                }
                try require(matches.count == 1)
                if name.contains("-forget") {
                    try require(named("scribe-notch-memory-forget-cancel", "Keep facts"))
                    try require(named("scribe-notch-memory-forget-confirm", name.hasSuffix("-all") ? "Forget facts" : "Forget fact"))
                } else if name.hasSuffix("-save") || name.hasSuffix("-replace") {
                    try require(named("scribe-notch-memory-discard", "Discard") && named("scribe-notch-memory-save"))
                } else if name.hasSuffix("-partial") {
                    try require(named("scribe-copy-unsent", "Copy unsent"))
                    try require(!elements.contains { $0.accessibilityIdentifier?() == "scribe-notch-insert" })
                } else if name.hasSuffix("-copy-only") {
                    try require(named("scribe-notch-copy", "Copy"))
                    try require(!elements.contains { $0.accessibilityIdentifier?() == "scribe-notch-insert" })
                } else if ["notch", "notch-floating"].contains(name) {
                    try require(named("scribe-notch-insert", "Insert"))
                    try require(named("scribe-notch-copy", "Copy"))
                } else if name.hasSuffix("-retry") {
                    try require(named("scribe-notch-retry", "Try again"))
                }
            } else if home {
                try require(named("sidebar-home", "Today") && named("sidebar-settings", "Settings"))
                try require(named("sidebar-speech-to-text", "Dictation history"))
                try require(!named("sidebar-all-notes") && !named("toolbar-new-note"))
                try require(elements.contains { $0.accessibilityRole?() == .scrollArea })
            } else if guide {
                try require(named("home-shortcuts-dictation", "Edit Dictation settings"))
                try require(named("home-shortcuts-scribe", "Edit Compose settings"))
                try require(named("home-setup-general", "Review permissions") == (name == "guide-permissions"))
                try require(named("home-setup-dictation", "Speech model settings") == (name == "guide-model"))
            } else if calendar {
                try require(named("meeting-notes-calendar-card"))
                try require(named(name.hasSuffix("-empty") ? "calendar-sign-in-button" : "calendar-refresh-button"))
            } else if name == "meeting-empty" {
                try require(named("empty-meeting-new-note-button", "New meeting note"))
            } else if name == "history" {
                try require(elements.contains { $0.accessibilityRole?() == .textField })
            } else if name == "history-detail" {
                try require(named("dictation-history-back", "Back to dictation history"))
                try require(!elements.contains { $0.accessibilityRole?() == .textField })
            } else {
                try require(named("cadence-floating-bar", "Recording meeting · Microphone and system audio"))
            }
            return elements.count
        }

        @MainActor func capture<V: View>(_ name: String, _ width: Int, _ height: Int,
                                         _ content: V, heading: String? = nil) async throws {
            let key = "\(label)-\(name)-\(width)"
            let view = content
                .environment(\.accessibilityEnabled, true)
                .environment(\.colorScheme, dark ? .dark : .light)
                .environment(\.dynamicTypeSize, large ? .accessibility2 : .large)
                .environment(\.cadenceAccessibility, .init(reduceMotion: large, reduceTransparency: large,
                                                          differentiateWithoutColor: large, increasedContrast: large))
                .background(FlowTheme.background)
            let bounds = NSRect(x: 0, y: 0, width: width, height: height)
            let panel = NSPanel(contentRect: bounds, styleMask: [.borderless, .nonactivatingPanel],
                                backing: .buffered, defer: false)
            panel.isReleasedWhenClosed = false
            panel.ignoresMouseEvents = true
            panel.appearance = NSAppearance(named: dark ? .darkAqua : (large ? .accessibilityHighContrastAqua : .aqua))
            let host = NSHostingView(rootView: view)
            host.sizingOptions = []
            host.frame = bounds
            host.appearance = panel.appearance
            panel.contentView = host
            defer { panel.contentView = nil; panel.close() }
            func settle() async throws {
                host.layoutSubtreeIfNeeded()
                try await Task.sleep(for: .milliseconds(75))
                host.layoutSubtreeIfNeeded()
                host.displayIfNeeded()
                guard !NSApp.isActive, !panel.isVisible, !panel.isKeyWindow, !NSApp.windows.contains(where: \.isVisible)
                else { throw Failure.isolation }
            }
            try await settle()
            let exposed = try checkAccessibility(host, name: name, heading: heading)
            func scrolls(_ view: NSView) -> [NSScrollView] {
                if let scroll = view as? NSScrollView { return [scroll] }
                return view.subviews.flatMap(scrolls)
            }
            // History deliberately keeps the hidden list mounted behind
            // an open record. Only scroll the frontmost detail in that state.
            let scrollViews = scrolls(host)
            if name.hasPrefix("settings-") {
                // A selector wider than the card can push every other control
                // beyond the right edge, even when vertical scrolling works.
                for scroll in scrollViews {
                    let rect = scroll.convert(scroll.bounds, to: host)
                    guard rect.minX >= -1, rect.maxX <= bounds.width + 1,
                          (scroll.documentView?.bounds.width ?? 0) <= scroll.contentSize.width + 1 else {
                        print("Settings overflow", label, name, width, rect, scroll.contentSize.width)
                        throw Failure.missingScroll
                    }
                }
            }
            let candidates = scrollViews.filter { extent($0) > 0 }
            let scroll: NSScrollView?
            if name == "history-detail" {
                scroll = candidates.last
            } else if name == "meeting-sidebar-message" {
                guard candidates.count == 2, let message = candidates.min(by: {
                    $0.contentView.bounds.height < $1.contentView.bounds.height
                }), message.contentView.bounds.height <= 96 else { throw Failure.missingScroll }
                scroll = message
            } else {
                scroll = candidates.max { extent($0) < extent($1) }
            }
            // Lazy stacks and NSOutlineView can revise estimated row heights
            // in either direction. Visit the rows before measuring. Never
            // accept a stale offset as proof of reaching the real bottom.
            if ["history", "meeting-sidebar", "meeting-sidebar-recovery"].contains(name) {
                guard let scroll, let document = scroll.documentView else { throw Failure.missingScroll }
                let stride = max(1, scroll.contentView.bounds.height * 0.82)
                var settledRange = false
                for _ in 0..<4 {
                    let prior = extent(scroll)
                    let count = max(1, Int(ceil(prior / stride)))
                    guard count <= 64 else { throw Failure.missingScroll }
                    var changed = false
                    for index in Array(1...count) + [0] {
                        let distance = extent(scroll)
                        let offset = distance * CGFloat(index) / CGFloat(count)
                        let y = document.isFlipped ? offset : distance - offset
                        scroll.contentView.scroll(to: .init(x: 0, y: y))
                        scroll.reflectScrolledClipView(scroll.contentView)
                        try await settle()
                        if abs(extent(scroll) - prior) > 1.5 { changed = true }
                    }
                    if !changed { settledRange = true; break }
                }
                guard settledRange else { throw Failure.missingScroll }
            }
            let distance = scroll.map(extent) ?? 0
            let stride = max(1, (scroll?.contentView.bounds.height ?? 0) * 0.82)
            let steps = distance > 1 ? Int(ceil(distance / stride)) : 0
            guard steps <= 64 else { throw Failure.missingScroll }
            func save(_ suffix: String) throws {
                let y = scroll?.contentView.bounds.minY ?? 0
                let fromTop = scroll?.documentView?.isFlipped == false ? distance - y : y
                guard abs((scroll.map(extent) ?? 0) - distance) <= 1.5,
                      suffix != "top" || abs(fromTop) <= 1.5 else { throw Failure.missingScroll }
                guard let bitmap = host.bitmapImageRepForCachingDisplay(in: host.bounds) else { throw Failure.bitmap }
                host.cacheDisplay(in: host.bounds, to: bitmap)
                guard let png = bitmap.representation(using: .png, properties: [:]) else { throw Failure.bitmap }
                let filename = key + "-" + suffix + ".png"
                try png.write(to: root.appendingPathComponent("frames/" + filename), options: .withoutOverwriting)
                frames.append(Frame(name: filename, width: width, height: height, scrollExtent: Int(distance.rounded()),
                                     scrollOffset: Int(fromTop.rounded()),
                                     scrollSteps: steps,
                                     sha256: SHA256.hash(data: png).map { String(format: "%02x", $0) }.joined(),
                                     accessibilityElementsChecked: suffix == "top" ? exposed : nil))
            }
            try save("top")
            print(key, "scroll", Int(distance))
            if let scroll, let document = scroll.documentView, distance > 1 {
                for step in 1...steps {
                    let offset = distance * CGFloat(step) / CGFloat(steps)
                    let target = document.isFlipped ? offset : distance - offset
                    scroll.contentView.scroll(to: .init(x: 0, y: target))
                    scroll.reflectScrolledClipView(scroll.contentView)
                    try await settle()
                    let actual = scroll.contentView.bounds.minY
                    guard abs(actual - target) <= 1.5 else { throw Failure.missingScroll }
                    try save(step == steps ? "bottom" : "middle-\(step)")
                }
            }
        }
        @MainActor func extent(_ scroll: NSScrollView) -> CGFloat {
            max(0, (scroll.documentView?.frame.height ?? 0) - scroll.contentView.bounds.height)
        }
    }
}
