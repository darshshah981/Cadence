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
        #endif
        CadenceApp.main()
    }
}

#if DEBUG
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
                .frame(width: 420, height: 560)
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

private struct CadenceMenuBarMenu: View {
    @ObservedObject var appModel: AppModel

    var body: some View {
        Button("Open Cadence") {
            appModel.showMainWindow()
        }
        .keyboardShortcut("o")

        if let activity = appModel.recordingActivity { Text(activity) }
        if let id = appModel.endingCaptureID {
            if appModel.isRecordingEnding {
                Button("Stop and review ending") { appModel.stopEndingCapture(id: id) }
            }
            Button("Cancel ending recording") { appModel.cancelEndingCapture(id: id) }
        }
        if let id = appModel.cancellableDictationID {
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
        if let journey = appModel.recordingJourney {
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

        Button("Quit Cadence") {
            NSApp.terminate(nil)
        }
        .keyboardShortcut("q")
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
                                        .disabled(appModel.systemAudioCaptureState.isCaptureBusy)
                                    }
                                    if event.calendarURL != nil {
                                        Button("Open calendar event") { appModel.openCalendarEvent(event) }
                                    }
                                    Button("Start recording") { _ = appModel.startCalendarEventCapture(event) }
                                        .disabled(appModel.systemAudioCaptureState.isCaptureBusy)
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
                            .renderingMode(.original)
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
                    if let notice = item.deliveryNotice,
                       notice == .interrupted || notice == .checkEditor || notice == .returnSkipped {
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
