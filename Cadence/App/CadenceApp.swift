import AppKit
import SwiftUI

@main
enum CadenceApplicationEntry {
    @MainActor
    static func main() {
        #if DEBUG
        if ScribeLaunchFixtures.usesServiceTestHost {
            CadenceServiceTestHost.main()
            return
        }
        if JourneyMeetingLoad.current != nil {
            CadenceMeetingLoadHost.main()
            return
        }
        switch SystemAudioSmoke.request(arguments: ProcessInfo.processInfo.arguments) {
        case .none: break
        case .run:
            SystemAudioSmokeHost.main()
            return
        case .invalid:
            SystemAudioSmoke.report("error=invalid-arguments")
            return
        }
        #endif
        CadenceApp.main()
    }
}

#if DEBUG
/// The command runs in its own Debug process. Never construct AppModel, start
/// a model warm-up, register shortcuts or open a user document for this check.
@MainActor
enum SystemAudioSmoke {
    enum Request { case none, invalid, run }

    static func request(arguments: [String]) -> Request {
        let option = "--cadence-system-audio-smoke"
        let options = arguments.dropFirst()
        guard options.contains(option) else { return .none }
        return options.elementsEqual([option]) ? .run : .invalid
    }

    static func measure(_ capture: any SystemAudioCaptureServing,
                        play: @MainActor () async throws -> Void) async -> String {
        do {
            try Task.checkCancellation()
            try await capture.startCapture { _, _ in }
        } catch {
            // A rejected start does not own an existing stream.
            return "error=capture-unavailable"
        }

        do {
            try Task.checkCancellation()
            try await play()
        } catch {
            _ = await capture.stopCapture()
            return "error=playback-incomplete"
        }
        let metrics = await capture.stopCapture()
        guard !Task.isCancelled else { return "error=cancelled" }
        guard metrics.frameCount > 0 else { return "error=no-frames" }
        return "frames=\(metrics.frameCount) speechDetected=\(metrics.speechDetected)"
    }

    static func playReference() async throws {
        // ScreenCaptureKit excludes Cadence's own process. Use the system
        // player directly and never start a login shell to generate the cue.
        for _ in 0..<4 {
            try Task.checkCancellation()
            let player = Process()
            player.executableURL = URL(fileURLWithPath: "/usr/bin/afplay")
            player.arguments = ["/System/Library/Sounds/Glass.aiff"]
            player.standardOutput = FileHandle.nullDevice
            player.standardError = FileHandle.nullDevice
            try player.run()
            defer { if player.isRunning { player.terminate() } }
            let clock = ContinuousClock()
            let deadline = clock.now.advanced(by: .seconds(3))
            while player.isRunning {
                guard clock.now < deadline else { throw CancellationError() }
                try await Task.sleep(for: .milliseconds(50))
            }
            guard player.terminationReason == .exit, player.terminationStatus == 0 else {
                throw CancellationError()
            }
        }
        try await Task.sleep(for: .milliseconds(700))
    }

    static func report(_ outcome: String) {
        FileHandle.standardOutput.write(Data((outcome + "\n").utf8))
    }
}

private struct SystemAudioSmokeHost: App {
    @NSApplicationDelegateAdaptor(Delegate.self) private var delegate
    var body: some Scene { Settings { EmptyView() } }

    @MainActor
    private final class Delegate: NSObject, NSApplicationDelegate {
        func applicationDidFinishLaunching(_ notification: Notification) {
            NSApp.setActivationPolicy(.accessory)
            Task { @MainActor in
                let outcome = await SystemAudioSmoke.measure(SystemAudioCaptureService(),
                                                             play: SystemAudioSmoke.playReference)
                SystemAudioSmoke.report(outcome)
                NSApp.terminate(nil)
            }
            // Even an unresponsive capture framework must release the process.
            DispatchQueue.main.asyncAfter(deadline: .now() + 25) {
                SystemAudioSmoke.report("error=timeout")
                NSApp.terminate(nil)
            }
        }
    }
}

/// Keep the synthetic meeting runner out of the real menu bar. The strict
/// argument, environment and fixture checks run before this host exists.
@MainActor
private struct CadenceMeetingLoadHost: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var appDelegate
    private let model = AppModel()
    var body: some Scene { Settings { EmptyView() } }
}

/// Swift Testing still needs a real AppKit run loop. Service tests create
/// their own windows and audio pipelines only when a case explicitly needs
/// them. Starting AppModel here also starts global listeners and model loading.
private struct CadenceServiceTestHost: App {
    var body: some Scene { Settings { EmptyView() } }
}
#endif

struct CadenceApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var appDelegate
    private let rootModel: AppModel
    @StateObject private var appModel: AppModel

    @MainActor
    init() {
        let model = AppModel()
        self.rootModel = model
        _appModel = StateObject(wrappedValue: model)
    }

    var body: some Scene {
        MenuBarExtra {
            CadenceMenuBarMenu(appModel: appModel)
        } label: {
            CadenceMenuBarIcon(activity: appModel.recordingActivity)
        }
        .menuBarExtraStyle(.menu)

        Settings {
            SettingsView(appModel: appModel)
                .padding(18)
                .frame(minWidth: 420, idealWidth: 720, maxWidth: 980,
                       minHeight: 480, idealHeight: 660, maxHeight: 960)
                .background(FlowTheme.background)
                .preferredColorScheme(appModel.appearancePreference.colorScheme)
        }
    }
}

private struct CadenceMenuBarIcon: View {
    let activity: String?

    var body: some View {
        Image(systemName: activity != nil ? "waveform.circle.fill" : "waveform.circle")
            .symbolRenderingMode(.monochrome)
            .imageScale(.medium)
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(activity.map { "Cadence, " + $0 } ?? "Cadence")
    }
}

/// The menu keeps only a short-lived handle. The model revalidates it
/// when the selected command is delivered, even if the menu stayed open.
struct PausedComposeDraftMenuContent: View {
    let draft: PausedDraftHandle
    let review: (PausedDraftHandle) -> Void
    let discard: (PausedDraftHandle) -> Void

    var body: some View {
        Text("Available until " + draft.expiresAt.formatted(date: .omitted, time: .standard))
        Button("Review in original document") { review(draft) }
        Button("Discard draft", role: .destructive) { discard(draft) }
    }
}

struct CadenceMenuBarMenu: View {
    @ObservedObject var appModel: AppModel

    var body: some View {
        Button("Open Cadence") {
            appModel.showMainWindow()
        }
        .keyboardShortcut("o")

        if let missed = appModel.missedDictation {
            Button("Copy dictation that wasn’t inserted") { appModel.copyMissedDictation(missed) }
                .help("Copy the last dictation, then paste it into the field you want.")
                .accessibilityIdentifier("copy-missed-dictation")
        }

        if appModel.canFocusComposeReview {
            Button("Focus Compose review") { appModel.focusComposeReview() }
        }

        if let activity = appModel.recordingActivity { Text(activity) }
        if let id = appModel.endingCaptureID {
            if appModel.isRecordingEnding {
                Button("Stop and review ending") { appModel.stopEndingCapture(id: id) }
            }
            Button("Cancel ending recording") { appModel.cancelEndingCapture(id: id) }
        }
        if let question = appModel.dictationDestination {
            Section(question.purpose == .cursorRecovery ? question.heading : "Where should this dictation go?") {
                if question.originalName != nil {
                    Button(question.originalTitle) { appModel.chooseDictationDestination(.original, for: question.id) }
                }
                if let title = question.currentMenuTitle {
                    Button(title) { appModel.chooseDictationDestination(.current, for: question.id) }
                }
                Button("Copy text") { appModel.chooseDictationDestination(.copy, for: question.id) }
                Button("Dismiss") { appModel.chooseDictationDestination(.dismiss, for: question.id) }
            }
        } else if let id = appModel.cancellableDictationID {
            Button("Cancel dictation", role: .destructive) { appModel.cancelDictation(sessionID: id) }
        }

        if appModel.localRecordingActions.contains(.recordWords), !appModel.projectStyles.isEmpty {
            Menu("Compose with project style") {
                Text("One recording · Uses your writing provider")
                ForEach(appModel.projectStyles) { style in
                    Button("\(style.name) — \(style.summary)…") { appModel.recordWithProjectStyle(style) }
                }
            }
        }

        ForEach(appModel.localRecordingActions, id: \.self) { action in
            switch action {
            case .recordWords:
                Button("Record words only…") { appModel.performLocalRecordingAction(action) }
                    .help("Transcribe on this Mac and review before inserting. No writing provider is used.")
            case .recordMemory:
                Button("Record saved memory command…") { appModel.performLocalRecordingAction(action) }
                    .help("Use saved memory for this document without a writing provider.")
            case .cancelStart:
                Button("Cancel recording startup") { appModel.performLocalRecordingAction(action) }
            case .stop:
                Button("Stop and review") { appModel.performLocalRecordingAction(action) }
            }
        }

        #if DEBUG
        if let journey = appModel.recordingJourney, !ScribeLaunchFixtures.offscreenReview {
            RecordingJourneyMenu(journey: journey, model: appModel)
        }
        #endif
        if let draft = appModel.keptComposeDraft {
            Menu("Paused Compose draft") {
                PausedComposeDraftMenuContent(
                    draft: draft, review: appModel.reviewKeptComposeDraft, discard: appModel.discardKeptComposeDraft
                )
            }
        }

        if appModel.isCadenceBarHidden {
            Button("Show Cadence bar") {
                appModel.showCadenceBar()
            }
        }

        if appModel.featureFlags.granolaEnabled {
            Divider()
            if let recordingID = appModel.stoppableMeetingRecordingID {
                if appModel.systemAudioCaptureState == .capturing {
                    Button("Pause meeting recording") { appModel.pauseMeetingCapture(recordingID: recordingID) }
                }
                Button(appModel.systemAudioCaptureState == .starting ? "Cancel meeting start" : "Stop meeting recording") {
                    appModel.stopMeetingCapture(recordingID: recordingID)
                }
            } else if let pause = appModel.pausedMeeting, !appModel.systemAudioCaptureState.isCaptureBusy {
                Button("Resume meeting · " + pause.source.displayName) { appModel.resumeMeetingCapture(pause) }
                    .disabled(appModel.unsavedMeetingNoteIDs.contains(pause.noteID))
                Button("Finish paused meeting") { appModel.finishPausedMeeting(pause) }
            }
            upcomingSection
        }

        Divider()

        transcriptMenu

        Divider()

        Menu("Keyboard shortcuts") {
            if let message = appModel.shortcutReconnectNotice { Text(message) }
            shortcutStatus("Dictation", binding: appModel.holdToTalkBinding)
            shortcutStatus("Toggle recording", binding: appModel.tapToStartStopBinding)
            if appModel.featureFlags.scribeEnabled {
                shortcutStatus("Compose", binding: appModel.scribeBinding)
            }
            Divider()
            Button("Reconnect shortcuts") { appModel.reconnectKeyboardShortcuts() }
                .disabled(!appModel.canReconnectKeyboardShortcuts)
        }
        SettingsLink {
            Label("Settings…", systemImage: "gearshape")
        }
        .keyboardShortcut(",", modifiers: .command)

        Button("Quit Cadence") {
            NSApp.terminate(nil)
        }
        .keyboardShortcut("q")
    }

    private func shortcutStatus(_ title: String, binding: HotkeyBinding) -> some View {
        let enabled = binding.isEnabled && !binding.shortcut.isEmpty
        let state = appModel.shortcutReceipts[binding.action]?.rawValue ?? "No press detected yet"
        return Text(enabled ? "\(title) · \(binding.shortcut.displayName) · \(state)" : "\(title) · Off")
    }

    @ViewBuilder
    private var upcomingSection: some View {
        if appModel.googleCalendarConnectionState.isConnected {
            Section("Upcoming") {
                Button(appModel.isRefreshingCalendar ? "Refreshing Calendar..." : "Refresh Calendar") {
                    appModel.refreshUpcomingCalendarMeetingsFromUI()
                }
                .disabled(appModel.isRefreshingCalendar)

                let groups = CalendarEventDashboard.groups(events: appModel.upcomingCalendarMeetings)
                if groups.isEmpty {
                    Text("No meetings today or tomorrow")
                } else {
                    ForEach(groups) { group in
                        Menu(group.title) {
                            ForEach(group.events.prefix(6)) { event in
                                Menu(calendarMenuTitle(for: event)) {
                                    if event.meetingURL != nil {
                                        Button("Join meeting") { appModel.joinCalendarEvent(event) }
                                        Button("Join and record") {
                                            _ = appModel.startCalendarEventCapture(event, join: true)
                                        }
                                        .disabled(!appModel.canStartCalendarRecording)
                                    }
                                    if event.calendarURL != nil {
                                        Button("Open calendar event") { appModel.openCalendarEvent(event) }
                                    }
                                    Button("Start recording") { _ = appModel.startCalendarEventCapture(event) }
                                        .disabled(!appModel.canStartCalendarRecording)
                                }
                            }
                        }
                    }
                }
            }
        } else {
            Section("Upcoming") {
                Button {
                    appModel.connectGoogleCalendar()
                } label: {
                    Label {
                        Text(appModel.isConnectingGoogleCalendar ? "Opening Google..." : "Sign in with Google")
                    } icon: {
                        Image("GoogleG")
                            .resizable()
                            .renderingMode(.original)
                            .scaledToFit()
                            .frame(width: 16, height: 16)
                            .accessibilityHidden(true)
                    }
                }
                .disabled(appModel.isConnectingGoogleCalendar || !appModel.isGoogleCalendarSignInAvailable)

                if appModel.isConnectingGoogleCalendar {
                    Button("Cancel sign-in") { appModel.cancelGoogleCalendarSignIn() }
                }
                if let error = appModel.googleCalendarConnectionState.errorMessage, !error.isEmpty {
                    Text(Self.menuText(error))
                } else if !appModel.isGoogleCalendarSignInAvailable {
                    Text("Google Sign-In not configured")
                }
            }
        }
    }

    private var transcriptMenu: some View {
        Menu("Recent Transcripts") {
            if appModel.transcriptHistory.isEmpty {
                Text("No recent transcripts")
            } else {
                ForEach(appModel.transcriptHistory.prefix(8)) { item in
                    if let notice = item.deliveryNotice, notice.needsCopyReview {
                        Menu(transcriptMenuTitle(for: item)) {
                            Text(notice.title)
                            if item.unsentText != nil {
                                Button("Copy unsent text") {
                                    announceCopy(appModel.copyUnsentText(item), success: "Unsent text copied. Check the editor before pasting.")
                                }
                            }
                            Button(item.copyActionTitle) {
                                announceCopy(appModel.copyTranscript(item), success: "Transcript copied. Check before pasting.")
                            }
                        }
                    } else {
                        Button(transcriptMenuTitle(for: item)) {
                            announceCopy(appModel.copyTranscript(item), success: "Transcript copied.")
                        }
                    }
                }
            }
        }
    }

    private func calendarMenuTitle(for event: GoogleCalendarEvent) -> String {
        let time = event.startDate.formatted(.dateTime.hour().minute())
        return Self.menuText("\(time) \(event.title)")
    }

    private func announceCopy(_ copied: Bool, success: String) {
        NSAccessibility.post(
            element: NSApp as Any, notification: .announcementRequested,
            userInfo: [.announcement: copied ? success : "Couldn’t copy. Review this entry in History."]
        )
    }

    private func transcriptMenuTitle(for item: TranscriptHistoryItem) -> String {
        let status = appModel.transcriptCopyFeedback.status(for: item.id)
        let prefix = status == .idle ? "" : status.title("") + " · "
        let composeLabel = item.isComposeResult ? "Compose · " : ""
        return Self.menuText(prefix + composeLabel + item.text)
    }

    private static func menuText(_ raw: String, maxLength: Int = 30) -> String {
        let normalized = raw
            .replacingOccurrences(of: "\\s+", with: " ", options: .regularExpression)
            .trimmingCharacters(in: .whitespacesAndNewlines)
        guard normalized.count > maxLength else {
            return normalized.isEmpty ? "Untitled" : normalized
        }
        let index = normalized.index(normalized.startIndex, offsetBy: maxLength - 1)
        return normalized[..<index].trimmingCharacters(in: .whitespacesAndNewlines) + "..."
    }
}
