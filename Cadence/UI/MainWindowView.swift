import AppKit
import OSLog
import SwiftUI

private let mainWindowLogger = Logger(
    subsystem: Bundle.main.bundleIdentifier ?? "Cadence",
    category: "MainWindow"
)

@MainActor
final class MainWindowController: NSWindowController {
    private var hostingController: NSHostingController<MainWindowView>?

    var hasVisibleWindow: Bool {
        window?.isVisible == true
    }

    convenience init() {
        #if DEBUG
        let fixtureContentWidth = ScribeLaunchFixtures.settingsContentWidth
        let fixtureWindowWidth = fixtureContentWidth.map { $0 + 221 }
        #endif
        let window = NSWindow(
            contentRect: NSRect(
                x: 0, y: 0,
                width: {
                    #if DEBUG
                    fixtureWindowWidth ?? 1228
                    #else
                    1228
                    #endif
                }(),
                height: 768
            ),
            styleMask: [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView],
            backing: .buffered,
            defer: false
        )
        window.title = "Cadence"
        window.isReleasedWhenClosed = false
        #if DEBUG
        window.minSize = NSSize(width: fixtureWindowWidth ?? 980, height: 640)
        #else
        window.minSize = NSSize(width: 980, height: 640)
        #endif
        window.titlebarAppearsTransparent = true
        self.init(window: window)
    }

    func show(appModel: AppModel) {
        if hostingController == nil {
            let view = MainWindowView(appModel: appModel)
            let hostingController = NSHostingController(rootView: view)
            self.hostingController = hostingController
            window?.contentViewController = hostingController
            window?.center()
        }

        NSApp.setActivationPolicy(.regular)
        NSApp.activate()
        showWindow(nil)
        window?.makeKeyAndOrderFront(nil)
        window?.orderFrontRegardless()
        mainWindowLogger.info("Main window visible=\(self.window?.isVisible ?? false, privacy: .public) key=\(self.window?.isKeyWindow ?? false, privacy: .public) appWindows=\(NSApp.windows.count, privacy: .public)")
    }
}

private enum MainWindowDestination: Hashable {
    case dashboard
    case meetings
    case ask
    case speechToText
    case speechToTextItem(UUID)
    case meetingNote(UUID)
    case settings
}

private enum MainSidebarItem: Hashable {
    case home
    case allNotes
    case ask
    case speechToText
    case settings
}

private enum StenoLayout {
    static let toolbarHeight: CGFloat = 48
    static let contentMaxWidth: CGFloat = 720
    static let contentTopPadding: CGFloat = 56
    static let contentHorizontalPadding: CGFloat = 52
    static let contentBottomPadding: CGFloat = 56
    static let settingsTopPadding: CGFloat = 16
}

private func accessibilityIdentifierSuffix(_ rawValue: String) -> String {
    let allowedCharacters = CharacterSet.alphanumerics.union(CharacterSet(charactersIn: "-_"))
    let characters = rawValue.unicodeScalars.map { scalar -> Character in
        allowedCharacters.contains(scalar) ? Character(scalar) : "-"
    }
    let suffix = String(characters).trimmingCharacters(in: CharacterSet(charactersIn: "-"))
    return suffix.isEmpty ? "unknown" : suffix
}

struct MainWindowView: View {
    @ObservedObject var appModel: AppModel
    @State private var selection: MainWindowDestination = .dashboard
    @State private var activeSidebarItem: MainSidebarItem = .home

    var body: some View {
        HStack(spacing: 0) {
            StenoSidebar(
                appModel: appModel,
                selection: $selection,
                activeItem: $activeSidebarItem,
                onNewNote: createAndOpenNote
            )
            .frame(width: 220)

            Rectangle()
                .fill(FlowTheme.border.opacity(0.45))
                .frame(width: 1)

            ZStack(alignment: .topTrailing) {
                detail
                    .safeAreaInset(edge: .bottom, spacing: 0) {
                        EndingCaptureControls(appModel: appModel)
                    }
                    .clipped()

                if showsTopToolbar {
                    StenoTopToolbar(
                        appModel: appModel,
                        showsNewNote: showsNewNoteInToolbar,
                        onNewNote: createAndOpenNote
                    )
                    .padding(.top, 10)
                    .padding(.trailing, 22)
                    .frame(height: StenoLayout.toolbarHeight, alignment: .topTrailing)
                    .background(FlowTheme.background.opacity(0.98))
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        .background(FlowTheme.background)
        .buttonStyle(.cadenceBordered)
        .preferredColorScheme(appModel.appearancePreference.colorScheme)
        .task {
            await appModel.refreshPermissions()
        }
        .sheet(
            isPresented: Binding(
                get: { appModel.isOnboardingPresented },
                set: { if !$0 { appModel.skipOnboarding() } }
            )
        ) {
            OnboardingView(appModel: appModel)
        }
        .sheet(
            isPresented: $appModel.isScribeProviderSetupPresented,
            onDismiss: appModel.dismissScribeProviderSetup
        ) {
            ScribeProviderSetupView(
                onDeviceUnavailableReason: appModel.onDeviceScribeUnavailableReason,
                onSelectOnDevice: { try await appModel.selectOnDeviceScribeProvider() },
                onConnectDeepSeek: { try await appModel.connectDeepSeekForScribe(credential: $0) },
                onConnectOpenAI: { try await appModel.connectOpenAIForScribe(model: $0, credential: $1) },
                onConnectOpenRouter: { try await appModel.connectOpenRouterForScribe(model: $0, credential: $1) },
                onAcceptDisclosure: { provider, advancedBaseURL in
                    try await appModel.acceptScribeProviderSetupDisclosure(
                        for: provider,
                        advancedBaseURL: advancedBaseURL
                    )
                },
                onDiscoverModels: { provider, credential, accepted, query in
                    await appModel.discoverScribeModels(
                        for: provider,
                        credential: credential,
                        disclosureAccepted: accepted,
                        matching: query
                    )
                },
                onConnectAdvanced: {
                    try await appModel.connectAdvancedScribeProvider(
                        baseURL: $0,
                        model: $1,
                        credential: $2
                    )
                },
                onGeneratePractice: { try await appModel.generateScribePracticeDraft() },
                onSwitchProvider: appModel.switchScribeProviderSetup,
                onDismiss: appModel.dismissScribeProviderSetup
            )
        }
    }

    private var showsTopToolbar: Bool {
        switch selection {
        case .meetingNote, .settings:
            return false
        case .dashboard, .meetings, .ask, .speechToText, .speechToTextItem:
            return true
        }
    }

    private var showsNewNoteInToolbar: Bool {
        guard appModel.featureFlags.granolaEnabled else { return false }
        switch selection {
        case .speechToText, .speechToTextItem:
            return false
        case .dashboard, .meetings, .ask, .meetingNote, .settings:
            return true
        }
    }

    @ViewBuilder
    private var detail: some View {
        switch selection {
        case .dashboard:
            StenoHomeContent(appModel: appModel) {
                selection = .meetings
                activeSidebarItem = .allNotes
            } onOpenNote: { note in
                appModel.selectMeetingNote(id: note.id)
                selection = .meetingNote(note.id)
                activeSidebarItem = .allNotes
            } onOpenSettings: {
                openSettings()
            } onJoinCalendarEvent: { event in
                appModel.joinCalendarEvent(event)
            } onOpenTranscript: { item in
                selection = .speechToTextItem(item.id)
                activeSidebarItem = .speechToText
            }
        case .meetings:
            StenoAllNotesContent(appModel: appModel) { note in
                appModel.selectMeetingNote(id: note.id)
                selection = .meetingNote(note.id)
                activeSidebarItem = .allNotes
            }
        case .ask:
            StenoGlobalAskContent(appModel: appModel) { note in
                appModel.selectMeetingNote(id: note.id)
                selection = .meetingNote(note.id)
                activeSidebarItem = .allNotes
            }
        case .speechToText, .speechToTextItem:
            speechHistoryContent
        case .meetingNote(let noteID):
            MeetingNoteSelectionDetail(appModel: appModel, noteID: noteID) {
                selection = .meetings
                activeSidebarItem = .allNotes
            }
        case .settings:
            SettingsView(
                appModel: appModel,
                maxContentWidth: .infinity,
                contentPadding: EdgeInsets(
                    top: StenoLayout.settingsTopPadding,
                    leading: 24,
                    bottom: 24,
                    trailing: 24
                )
            )
            #if DEBUG
            // Fixture windows include the main sidebar and its divider. Pin the
            // settings detail itself so GeometryReader receives the requested
            // 520/559/560/720 content width without a one-point split-view loss.
            .frame(width: ScribeLaunchFixtures.settingsContentWidth)
            #endif
            .background(FlowTheme.background)
        }
    }

    private func createAndOpenNote() {
        guard let note = appModel.createMeetingNote(openWindow: false) else { return }
        selection = .meetingNote(note.id)
        activeSidebarItem = .allNotes
    }

    private func openSettings() {
        selection = .settings
        activeSidebarItem = .settings
    }

    private var speechHistoryContent: some View {
        let selectedID: UUID? = {
            if case .speechToTextItem(let id) = selection { return id }
            return nil
        }()
        return StenoSpeechHistoryContent(appModel: appModel, selectedID: selectedID, onBack: {
            selection = .speechToText
        }) { item in
            selection = .speechToTextItem(item.id)
            activeSidebarItem = .speechToText
        }
    }
}

private struct StenoSidebar: View {
    @ObservedObject var appModel: AppModel
    @Binding var selection: MainWindowDestination
    @Binding var activeItem: MainSidebarItem
    let onNewNote: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            Text("Cadence")
                .font(.system(size: 18, weight: .regular, design: .serif))
                .foregroundStyle(FlowTheme.brandText)
            .padding(.top, 18)
            .padding(.horizontal, 16)
            .padding(.bottom, 14)

            Rectangle()
                .fill(FlowTheme.border.opacity(0.45))
                .frame(height: 1)
                .padding(.horizontal, 12)
                .padding(.bottom, 10)

            VStack(spacing: 1) {
                StenoSidebarRow(
                    title: "Today",
                    count: nil,
                    systemImage: "house",
                    isSelected: activeItem == .home,
                    accessibilityIdentifier: "sidebar-home"
                ) {
                    selection = .dashboard
                    activeItem = .home
                }

                if appModel.featureFlags.granolaEnabled {
                    StenoSidebarRow(
                        title: "All notes",
                        count: appModel.meetingNotes.count,
                        systemImage: "tray",
                        isSelected: activeItem == .allNotes,
                        accessibilityIdentifier: "sidebar-all-notes"
                    ) {
                        selection = .meetings
                        activeItem = .allNotes
                    }

                    StenoSidebarRow(
                        title: "Ask notes",
                        count: nil,
                        systemImage: "sparkle.magnifyingglass",
                        isSelected: activeItem == .ask,
                        accessibilityIdentifier: "sidebar-ask"
                    ) {
                        selection = .ask
                        activeItem = .ask
                    }
                }

                if appModel.canFocusComposeReview {
                    StenoSidebarRow(
                        title: "Focus Compose review",
                        count: nil,
                        systemImage: "text.cursor",
                        isSelected: false,
                        accessibilityIdentifier: "sidebar-compose-review",
                        action: appModel.focusComposeReview
                    )
                    .keyboardShortcut("r", modifiers: [.command, .shift])
                    .help("Move to the open review (⇧⌘R)")
                }

                StenoSidebarRow(
                    title: "Dictation history",
                    count: nil,
                    systemImage: "clock.arrow.circlepath",
                    isSelected: activeItem == .speechToText,
                    accessibilityIdentifier: "sidebar-speech-to-text"
                ) {
                    selection = .speechToText
                    activeItem = .speechToText
                }

                StenoSidebarRow(
                    title: "Settings",
                    count: nil,
                    systemImage: "gearshape",
                    isSelected: activeItem == .settings,
                    accessibilityIdentifier: "sidebar-settings"
                ) {
                    selection = .settings
                    activeItem = .settings
                }
            }
            .padding(.horizontal, 8)
            .focusSection()

            Spacer()
        }
        .background(FlowTheme.subtle)
    }
}

private struct StenoSidebarRow: View {
    let title: String
    let count: Int?
    let systemImage: String
    let isSelected: Bool
    let accessibilityIdentifier: String
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            HStack(spacing: 10) {
                Image(systemName: systemImage)
                    .font(.system(size: 14, weight: .medium))
                    .foregroundStyle(isSelected ? FlowTheme.textPrimary : FlowTheme.textSecondary)
                    .frame(width: 18)

                Text(title)
                    .font(.system(size: 13, weight: isSelected ? .semibold : .regular))
                    .foregroundStyle(FlowTheme.textPrimary)
                    .lineLimit(1)

                Spacer()

                if let count {
                    Text("\(count)")
                        .font(.system(size: 12))
                        .foregroundStyle(FlowTheme.textSecondary)
                        .monospacedDigit()
                }
            }
            .padding(.horizontal, 10)
            .frame(height: 30)
            .frame(maxWidth: .infinity, alignment: .leading)
            .contentShape(Rectangle())
            .background(isSelected ? FlowTheme.elevated : Color.clear, in: RoundedRectangle(cornerRadius: 6, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: 6, style: .continuous)
                    .stroke(isSelected ? FlowTheme.border.opacity(0.8) : Color.clear, lineWidth: 1)
            )
        }
        .buttonStyle(.cadencePlain)
        .accessibilityLabel(accessibilityLabel)
        .accessibilityAddTraits(isSelected ? .isSelected : [])
        .accessibilityIdentifier(accessibilityIdentifier)
    }

    private var accessibilityLabel: String {
        if let count {
            return "\(title), \(count)"
        }
        return title
    }
}

private struct StenoTopToolbar: View {
    @ObservedObject var appModel: AppModel
    let showsNewNote: Bool
    let onNewNote: () -> Void

    var body: some View {
        HStack(spacing: 8) {
            Button {
                appModel.cycleAppearancePreference()
            } label: {
                toolbarIconLabel(appModel.appearancePreference.toolbarSystemImage)
            }
            .buttonStyle(.cadencePlain)
            .help("Appearance: \(appModel.appearancePreference.displayName)")
            .accessibilityLabel("Appearance")
            .accessibilityValue(appModel.appearancePreference.displayName)
            .accessibilityIdentifier("toolbar-appearance-toggle")

            if showsNewNote {
                Button(action: onNewNote) {
                    HStack(spacing: 8) {
                        Image(systemName: "pencil")
                            .font(.system(size: 13, weight: .medium))
                        Text("New note")
                    }
                }
                .buttonStyle(CadenceActionButtonStyle(role: .secondary))
                .controlSize(.large)
                .accessibilityLabel("New note")
                .accessibilityIdentifier("toolbar-new-note")
            }
        }
    }

    private func toolbarIconLabel(_ systemImage: String) -> some View {
        Image(systemName: systemImage)
            .font(.system(size: 15, weight: .semibold))
            .foregroundStyle(FlowTheme.textSecondary)
            .frame(width: 28, height: 28)
            .background(Color.clear, in: RoundedRectangle(cornerRadius: 6, style: .continuous))
    }
}

private struct StenoHomeContent: View {
    @ObservedObject var appModel: AppModel
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var showsOtherTodayEvents = false
    let onOpenAllNotes: () -> Void
    let onOpenNote: (MeetingNote) -> Void
    let onOpenSettings: () -> Void
    let onJoinCalendarEvent: (GoogleCalendarEvent) -> Void
    let onOpenTranscript: (TranscriptHistoryItem) -> Void

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 0) {
                #if DEBUG
                if appModel.recordingJourney != nil, ProcessInfo.processInfo.arguments.contains("--citation-review") {
                    CitationNavigationJourney()
                        .padding(.bottom, 16)
                }
                #endif
                Text(Date.now.formatted(.dateTime.weekday(.wide).month(.wide).day()))
                    .font(.system(size: 13))
                    .foregroundStyle(FlowTheme.textSecondary)
                    .padding(.bottom, appModel.featureFlags.granolaEnabled ? 20 : 30)

                if appModel.featureFlags.granolaEnabled {
                    upcomingSectionHeader
                        .padding(.bottom, 14)

                    upcomingContent
                        .padding(.bottom, 46)

                    if appModel.needsMeetingRecovery {
                        Button(action: onOpenAllNotes) {
                            Label("Review meeting recovery", systemImage: "waveform.badge.exclamationmark")
                        }
                        .accessibilityHint("Review pending notes and recordings in All notes.")
                        .accessibilityIdentifier("home-meeting-recovery")
                        .padding(.bottom, 12)
                    }

                    StenoSectionHeader(title: "Recent notes", count: appModel.meetingNotes.count)
                        .padding(.bottom, 8)

                    previousRows
                }

                StenoSectionHeader(title: "Recent dictations", count: appModel.transcriptHistory.count)
                    .padding(.top, appModel.featureFlags.granolaEnabled ? 38 : 0)
                    .padding(.bottom, 8)

                if appModel.temporaryTranscriptID != nil {
                    TemporaryTranscriptControls(appModel: appModel).padding(.bottom, 12)
                }
                DictationOriginalReview(appModel: appModel)
                recentDictationRows
            }
            .frame(maxWidth: StenoLayout.contentMaxWidth, alignment: .topLeading)
            .padding(.top, StenoLayout.contentTopPadding)
            .padding(.bottom, StenoLayout.contentBottomPadding)
            .padding(.horizontal, StenoLayout.contentHorizontalPadding)
            .frame(maxWidth: .infinity, alignment: .top)
        }
        .background(FlowTheme.background)
    }

    @ViewBuilder
    private var upcomingSectionHeader: some View {
        HStack(spacing: 10) {
            Text("Upcoming")
                .font(.system(size: 14, weight: .semibold))
                .foregroundStyle(FlowTheme.textPrimary)
            Text("\(upcomingEventCount)")
                .font(.system(size: 13))
                .foregroundStyle(FlowTheme.textTertiary)
            Spacer()

            if appModel.googleCalendarConnectionState.isConnected {
                Button {
                    appModel.refreshUpcomingCalendarMeetingsFromUI()
                } label: {
                    Image(systemName: appModel.isRefreshingCalendar ? "hourglass" : "arrow.clockwise")
                        .font(.system(size: 12, weight: .semibold))
                        .foregroundStyle(FlowTheme.textSecondary)
                        .frame(width: 24, height: 24)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.cadencePlain)
                .disabled(appModel.isRefreshingCalendar)
                .help("Refresh calendar")
                .accessibilityLabel(
                    appModel.isRefreshingCalendar ? "Refreshing calendar" : "Refresh calendar"
                )
                .accessibilityIdentifier("home-calendar-refresh-button")
            }
        }
        .padding(.bottom, 14)
        .overlay(alignment: .bottom) {
            Rectangle()
                .fill(FlowTheme.border.opacity(0.55))
                .frame(height: 1)
        }
    }

    private var upcomingEventCount: Int {
        todayEvents.count
    }

    private var todayEvents: [GoogleCalendarEvent] {
        CalendarEventDashboard.todayEvents(events: appModel.upcomingCalendarMeetings)
    }

    @ViewBuilder
    private var upcomingContent: some View {
        if !appModel.googleCalendarConnectionState.isConnected {
            StenoCalendarSignInCard(
                state: appModel.googleCalendarConnectionState,
                isConnecting: appModel.isConnectingGoogleCalendar,
                onSignIn: appModel.connectGoogleCalendar
            )
            if appModel.isConnectingGoogleCalendar {
                Button("Cancel sign-in") { appModel.cancelGoogleCalendarSignIn() }
            }
        } else if appModel.isRefreshingCalendar && appModel.upcomingCalendarMeetings.isEmpty {
            StenoEmptyLine(text: "Loading calendar...")
        } else {
            if todayEvents.isEmpty {
                StenoEmptyLine(text: "No more events today")
            } else {
                VStack(alignment: .leading, spacing: 8) {
                    if let nextEvent = todayEvents.first {
                        upcomingCard(nextEvent)
                    }

                    if todayEvents.count > 1 {
                        Button {
                            withAnimation(reduceMotion ? nil : .easeInOut(duration: 0.2)) {
                                showsOtherTodayEvents.toggle()
                            }
                        } label: {
                            HStack(spacing: 6) {
                                Text("\(todayEvents.count - 1) others today")
                                    .font(.system(size: 12.5, weight: .semibold))
                                Image(systemName: showsOtherTodayEvents ? "chevron.up" : "chevron.down")
                                    .font(.system(size: 10, weight: .bold))
                            }
                            .foregroundStyle(FlowTheme.textSecondary)
                            .padding(.horizontal, 4)
                            .frame(height: 30)
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.cadencePlain)
                        .accessibilityLabel(
                            showsOtherTodayEvents
                                ? "Collapse \(todayEvents.count - 1) other events today"
                                : "Expand \(todayEvents.count - 1) other events today"
                        )
                        .accessibilityIdentifier("calendar-other-events-toggle")

                        if showsOtherTodayEvents {
                            VStack(alignment: .leading, spacing: 8) {
                                ForEach(Array(todayEvents.dropFirst())) { event in
                                    upcomingCard(event)
                                }
                            }
                            .transition(.opacity)
                            .accessibilityIdentifier("calendar-other-events-list")
                        }
                    }
                }
            }
        }
    }

    private func upcomingCard(_ event: GoogleCalendarEvent) -> some View {
        let input = appModel.meetingCaptureSource
        let detected = appModel.detectedCalendarMeeting == event
        return StenoUpcomingCard(
            event: event, source: input, detected: detected,
            canRecord: appModel.canStartCalendarRecording,
            onJoinCalendarEvent: onJoinCalendarEvent
        ) {
            // A stale card must never record with a different set of inputs.
            guard input == appModel.meetingCaptureSource,
                  !detected || appModel.detectedCalendarMeeting == event,
                  let note = appModel.startCalendarEventCapture(event) else { return }
            onOpenNote(note)
        }
    }

    private var previousRows: some View {
        VStack(alignment: .leading, spacing: 0) {
            if appModel.meetingNotes.isEmpty {
                StenoEmptyLine(text: "No notes yet")
            } else {
                ForEach(Array(appModel.meetingNotes.prefix(8).enumerated()), id: \.element.id) { index, note in
                    StenoPreviousNoteRow(note: note, showsTopSeparator: index > 0) {
                        onOpenNote(note)
                    }
                }
            }
        }
    }

    private var recentDictationRows: some View {
        VStack(alignment: .leading, spacing: 0) {
            if appModel.transcriptHistory.isEmpty {
                StenoEmptyLine(text: "No saved dictations")
            } else {
                ForEach(
                    Array(appModel.transcriptHistory.prefix(6).enumerated()),
                    id: \.element.id
                ) { index, item in
                    StenoTranscriptHistoryRow(
                        item: item,
                        showsTopSeparator: index > 0,
                        copyStatus: appModel.transcriptCopyFeedback.status(for: item.id),
                        onOpen: { onOpenTranscript(item) },
                        onCopy: { appModel.copyTranscript(item) }
                    )
                }
            }
        }
    }
}

private struct StenoAllNotesContent: View {
    @ObservedObject var appModel: AppModel
    let onOpenNote: (MeetingNote) -> Void

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 0) {
                Text("All notes")
                    .font(.system(size: 26, weight: .regular, design: .serif))
                    .foregroundStyle(FlowTheme.textPrimary)
                    .padding(.bottom, 6)

                Text("Recordings, notes, and transcripts in one place.")
                    .font(.system(size: 13))
                    .foregroundStyle(FlowTheme.textSecondary)
                    .padding(.bottom, 28)

                if appModel.needsMeetingRecovery || !appModel.keptOrphanedRecordings.isEmpty {
                    MeetingRecoveryControls(appModel: appModel)
                        .padding(.bottom, 18)
                }
                if appModel.meetingNotes.isEmpty {
                    StenoEmptyLine(text: "No notes yet")
                } else {
                    ForEach(noteGroups) { group in
                        VStack(alignment: .leading, spacing: 0) {
                            StenoSectionHeader(title: group.title, count: group.notes.count)
                                .padding(.bottom, 4)

                            ForEach(Array(group.notes.enumerated()), id: \.element.id) { index, note in
                                StenoPreviousNoteRow(note: note, showsTopSeparator: index > 0) {
                                    onOpenNote(note)
                                }
                            }
                        }
                        .padding(.bottom, 24)
                    }
                }
            }
            .frame(maxWidth: StenoLayout.contentMaxWidth, alignment: .topLeading)
            .padding(.top, StenoLayout.contentTopPadding)
            .padding(.bottom, StenoLayout.contentBottomPadding)
            .padding(.horizontal, StenoLayout.contentHorizontalPadding)
            .frame(maxWidth: .infinity, alignment: .top)
        }
        .background(FlowTheme.background)
    }

    private var noteGroups: [StenoNoteGroup] {
        let calendar = Calendar.current
        let groups = Dictionary(grouping: appModel.meetingNotes) { note in
            calendar.startOfDay(for: note.updatedAt)
        }

        return groups.keys.sorted(by: >).map { date in
            StenoNoteGroup(
                date: date,
                title: groupTitle(for: date, calendar: calendar),
                notes: groups[date, default: []].sorted { $0.updatedAt > $1.updatedAt }
            )
        }
    }

    private func groupTitle(for date: Date, calendar: Calendar) -> String {
        if calendar.isDateInToday(date) {
            return "Today"
        }
        if calendar.isDateInYesterday(date) {
            return "Yesterday"
        }
        return date.formatted(.dateTime.month(.wide).day().year())
    }
}

private struct StenoNoteGroup: Identifiable {
    let date: Date
    let title: String
    let notes: [MeetingNote]

    var id: Date { date }
}

private struct StenoGlobalAskContent: View {
    @ObservedObject var appModel: AppModel
    let onOpenNote: (MeetingNote) -> Void
    @State private var question = ""
    @State private var answer: GlobalAskAnswer?
    @State private var submittedQuestion: String?
    @State private var notesChanged = false
    @State private var requestID = UUID()
    @State private var isSearching = false

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 18) {
                Text("Ask notes")
                    .font(.system(size: 26, weight: .regular, design: .serif))
                    .foregroundStyle(FlowTheme.textPrimary)

                askField

                if isSearching {
                    ProgressView("Searching local notes…")
                    Button("Cancel search") { cancelLookup() }
                        .keyboardShortcut(.cancelAction)
                } else if notesChanged {
                    Button("Notes changed. Search again") { submit() }
                        .disabled(question.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                } else if let answer, answer.revision == appModel.meetingNotesRevision {
                    globalAnswerView(answer)
                } else {
                    VStack(alignment: .leading, spacing: 10) {
                        Text("\(appModel.meetingNotes.count) notes available on this Mac")
                            .font(.system(size: 12, weight: .medium))
                            .foregroundStyle(FlowTheme.textSecondary)

                        ViewThatFits(in: .horizontal) {
                            HStack(spacing: 8) { suggestions }
                            VStack(alignment: .leading, spacing: 8) { suggestions }
                        }
                    }
                }
            }
            .frame(maxWidth: StenoLayout.contentMaxWidth, alignment: .topLeading)
            .padding(.top, StenoLayout.contentTopPadding)
            .padding(.bottom, StenoLayout.contentBottomPadding)
            .padding(.horizontal, StenoLayout.contentHorizontalPadding)
            .frame(maxWidth: .infinity, alignment: .top)
        }
        .background(FlowTheme.background)
        .onChange(of: appModel.meetingNotesRevision) {
            guard submittedQuestion != nil else { return }
            cancelLookup()
            notesChanged = true
        }
        .onChange(of: Data(question.utf8)) {
            notesChanged = false
            guard let submittedQuestion else { return }
            let text = question.trimmingCharacters(in: .whitespacesAndNewlines)
            if !text.utf8.elementsEqual(submittedQuestion.utf8) { cancelLookup() }
        }
        .task(id: requestID) {
            guard let submittedQuestion else { return }
            let id = requestID
            let revision = appModel.meetingNotesRevision
            let result = await GlobalAskAnswer.search(
                question: submittedQuestion, notes: appModel.meetingNotes, revision: revision
            )
            guard !Task.isCancelled, id == requestID, revision == appModel.meetingNotesRevision,
                  question.trimmingCharacters(in: .whitespacesAndNewlines).utf8.elementsEqual(submittedQuestion.utf8)
            else { return }
            answer = result
            isSearching = false
        }
    }

    private var askField: some View {
        HStack(spacing: 10) {
            Image(systemName: "sparkle.magnifyingglass")
                .font(.system(size: 13, weight: .semibold))
                .foregroundStyle(FlowTheme.textTertiary)

            TextField("Ask across notes", text: $question)
                .textFieldStyle(.plain)
                .font(.system(size: 14))
                .onSubmit(submit)
                .accessibilityLabel("Ask across notes")
                .accessibilityIdentifier("global-ask-field")

            Button {
                submit()
            } label: {
                Image(systemName: "arrow.up")
                    .font(.system(size: 13, weight: .bold))
                    .frame(width: 26, height: 26)
                    .foregroundStyle(canSubmit ? FlowTheme.background : FlowTheme.textTertiary)
                    .background(canSubmit ? FlowTheme.textPrimary : FlowTheme.subtle, in: RoundedRectangle(cornerRadius: 6, style: .continuous))
            }
            .buttonStyle(.cadencePlain)
            .disabled(!canSubmit)
            .accessibilityLabel("Ask notes")
            .accessibilityIdentifier("global-ask-submit-button")
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 10)
        .background(FlowTheme.elevated, in: RoundedRectangle(cornerRadius: 8, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 8, style: .continuous)
                .stroke(FlowTheme.border, lineWidth: 1)
        )
    }

    private var canSubmit: Bool {
        !question.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    @ViewBuilder
    private var suggestions: some View {
        askSuggestion("Find open questions")
        askSuggestion("Find action items")
        askSuggestion("Find decisions")
    }

    private func askSuggestion(_ text: String) -> some View {
        Button {
            question = text
            submit()
        } label: {
            Text(text)
                .font(.system(size: 12.5, weight: .medium))
                .foregroundStyle(FlowTheme.textPrimary)
                .padding(.horizontal, 10)
                .frame(height: 28)
                .background(FlowTheme.subtle, in: RoundedRectangle(cornerRadius: 6, style: .continuous))
        }
        .buttonStyle(.cadencePlain)
    }

    private func globalAnswerView(_ answer: GlobalAskAnswer) -> some View {
        VStack(alignment: .leading, spacing: 14) {
            Text(answer.answer)
                .font(.system(size: 14))
                .foregroundStyle(FlowTheme.textPrimary)
                .lineSpacing(3)
                .fixedSize(horizontal: false, vertical: true)

            if !answer.matches.isEmpty {
                StenoSectionHeader(title: "Sources", count: answer.matches.count)
                    .padding(.bottom, 2)

                VStack(alignment: .leading, spacing: 0) {
                    ForEach(Array(answer.matches.enumerated()), id: \.element.id) { index, match in
                        Button {
                            guard answer.revision == appModel.meetingNotesRevision,
                                  let current = appModel.meetingNotes.first(where: { $0.id == match.noteID }),
                                  current.updatedAt == match.revision else { return }
                            onOpenNote(current)
                        } label: {
                            VStack(alignment: .leading, spacing: 5) {
                                Text(verbatim: match.title)
                                    .font(.system(size: 13.5, weight: .semibold))
                                    .foregroundStyle(FlowTheme.textPrimary)
                                Text(verbatim: match.source)
                                    .font(.system(size: 11.5, weight: .medium))
                                    .foregroundStyle(FlowTheme.textSecondary)
                                    .fixedSize(horizontal: false, vertical: true)
                                Text(verbatim: match.snippet)
                                    .font(.system(size: 12.5))
                                    .foregroundStyle(FlowTheme.textSecondary)
                                    .fixedSize(horizontal: false, vertical: true)
                            }
                            .padding(.horizontal, 16)
                            .padding(.vertical, 13)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .contentShape(Rectangle())
                            .overlay(alignment: .top) {
                                if index > 0 {
                                    Rectangle()
                                        .fill(FlowTheme.border.opacity(0.48))
                                        .frame(height: 1)
                                }
                            }
                        }
                        .buttonStyle(.cadencePlain)
                    }
                }
            }
        }
    }

    private func cancelLookup() {
        answer = nil
        submittedQuestion = nil
        requestID = UUID()
        isSearching = false
    }

    private func submit() {
        let trimmed = question.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        answer = nil
        notesChanged = false
        submittedQuestion = trimmed
        isSearching = true
        requestID = UUID()
    }
}

/// Describe otherwise invisible content without substituting display
/// markers into the actual clipboard payload.
private struct RecoveryTail: View {
    let text: String
    var isPrecedingContext = false

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            if text.allSatisfy(\.isWhitespace) {
                let breaks = text.filter(\.isNewline).count
                let tabs = text.filter { $0 == "\t" }.count
                let spaces = text.count - breaks - tabs
                let label = isPrecedingContext ? "The attempted ending contains only whitespace." : "Only whitespace remains."
                Text("\(label) Line breaks \(breaks), tabs \(tabs), other spaces \(spaces).")
                    .fixedSize(horizontal: false, vertical: true)
            } else {
                Text(verbatim: text)
                    .textSelection(.enabled)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .privacySensitive()
    }
}

private struct DictationRemainderReview: View {
    // Text is a comparison value only. Keep it out of SwiftUI identifiers.
    private struct Version: Equatable {
        let text: String
        static func == (lhs: Self, rhs: Self) -> Bool {
            lhs.text.utf8.elementsEqual(rhs.text.utf8)
        }
    }

    let text: String
    let copy: (String, Int?) -> Bool
    @State private var ending = ""
    @State private var selected: Int?
    @State private var copied: Bool?
    @AccessibilityFocusState private var spokenMatch: Int?

    var body: some View {
        DisclosureGroup("Find where typing stopped") {
            VStack(alignment: .leading, spacing: 6) {
                Text("Enter the last few characters visible in your editor, including punctuation. Cadence searches only this version of the text. It cannot see your editor.")
                    .fixedSize(horizontal: false, vertical: true)
                TextField("Last words in the editor", text: Binding(
                    get: { ending },
                    set: { value in
                        ending = value
                        spokenMatch = nil
                        selected = nil
                        copied = nil
                    }
                ))
                .textFieldStyle(.roundedBorder)
                .autocorrectionDisabled()
                .accessibilityIdentifier("dictation-remainder-query")
                if !ending.isEmpty {
                    let preview = DictationRemainder.preview(after: ending, in: text, occurrence: selected)
                    let matches = preview.choices
                    if matches.isEmpty {
                        Text("No exact match. Check capitalization, punctuation and spacing.")
                    } else if matches.count > DictationRemainder.previewLimit {
                        Text("More than \(DictationRemainder.previewLimit) matches. Include a few earlier words.")
                    } else {
                        if matches.count > 1 {
                            Text("Choose where typing stopped. Compare both sides of each match, or press Command and its number (1–\(matches.count)).")
                                .fixedSize(horizontal: false, vertical: true)
                            ForEach(Array(matches.enumerated()), id: \.element.id) { index, match in
                                Button {
                                    selected = match.id
                                    spokenMatch = index
                                    copied = nil
                                } label: {
                                    HStack(alignment: .firstTextBaseline, spacing: 6) {
                                        Image(systemName: selected == match.id ? "checkmark.circle.fill" : "circle")
                                        Text("\(index + 1).")
                                        (Text(verbatim: match.before) + Text(verbatim: ending).bold()
                                         + Text(verbatim: match.after).foregroundColor(.secondary))
                                            .multilineTextAlignment(.leading)
                                            .fixedSize(horizontal: false, vertical: true)
                                            .frame(maxWidth: .infinity, alignment: .leading)
                                    }
                                    .contentShape(Rectangle())
                                }
                                .buttonStyle(.cadencePlain)
                                .accessibilityLabel("Match \(index + 1) of \(matches.count). \(match.before)\(ending). Following text: \(match.after)")
                                .accessibilityAddTraits(selected == match.id ? .isSelected : [])
                                .accessibilityIdentifier("dictation-remainder-match-\(index + 1)")
                                .accessibilityFocused($spokenMatch, equals: index)
                                .keyboardShortcut(KeyEquivalent(Character(String(index + 1))), modifiers: .command)
                            }
                        }
                        if matches.count == 1 || selected != nil {
                            let choice = matches.count == 1 ? nil : selected
                            switch preview.result {
                            case .complete:
                                Text("That’s the end of this entry.")
                            case .found(let tail):
                                Text("Text to copy").fontWeight(.semibold)
                                RecoveryTail(text: tail)
                                ViewThatFits(in: .horizontal) {
                                    HStack { copyControls(choice) }
                                    VStack(alignment: .leading) { copyControls(choice) }
                                }
                            case .missing, .repeated:
                                Text("Choose a match again.")
                            }
                        }
                    }
                }
            }
            .font(.callout)
            .padding(.vertical, 6)
        }
        .privacySensitive()
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("dictation-remainder-review")
        .onChange(of: Version(text: text)) { _, _ in
            spokenMatch = nil
            ending = ""
            selected = nil
            copied = nil
        }
    }

    @ViewBuilder
    private func copyControls(_ choice: Int?) -> some View {
        let query = ending
        Button("Copy remaining text") {
            guard query.utf8.elementsEqual(ending.utf8), choice == selected else { return }
            copied = copy(query, choice)
        }
        .accessibilityIdentifier("dictation-copy-after-match")
        if let copied { Text(copied ? "Copied" : "Could not copy. Reopen the entry and check the ending again.") }
    }
}

private struct UnsentDictationReview: View {
    let unsent: DictationUnsentText
    let copy: () -> Bool
    @State private var copied: Bool?

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text("Check where typing stopped").font(.callout.weight(.semibold))
            Text("Cadence tried to type through the text below. Check the editor for missing words before pasting.")
                .font(.caption)
                .fixedSize(horizontal: false, vertical: true)
            RecoveryTail(text: unsent.precedingContext, isPrecedingContext: true)
                .foregroundStyle(FlowTheme.textSecondary)
            Button("Copy unsent text") { copied = copy() }
                .accessibilityIdentifier("dictation-copy-unsent")
            if let copied {
                Text(copied ? "Copied" : "Copy failed. Reopen the entry and check where typing stopped.")
                    .font(.caption)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Text("Text Cadence did not try to type").font(.caption.bold())
            RecoveryTail(text: unsent.remainder)
        }
        .onChange(of: unsent) { copied = nil }
        .foregroundStyle(FlowTheme.textPrimary)
        .padding(10)
        .background(FlowTheme.elevated, in: RoundedRectangle(cornerRadius: 8))
        .task(id: copied) {
            guard copied != nil else { return }
            do { try await Task.sleep(for: .seconds(1.5)) } catch { return }
            copied = nil
        }
    }
}

private struct InterruptedCopyEditor: View {
    let original: String
    let copy: (String) -> Bool
    @Environment(\.controlActiveState) private var controlState
    @StateObject private var recorder: DictationEndingRecorder

    init(original: String, appModel: AppModel, source: InterruptedDictationSource) {
        self.original = original
        self.copy = { appModel.copyReviewedDictation($0, from: source) }
        _recorder = StateObject(wrappedValue: appModel.makeEndingRecorder(for: source))
    }

    @State private var editing = false
    @State private var draft = ""
    @State private var copied: Bool?

    @ViewBuilder private var editor: some View {
        if #available(macOS 15, *) {
            TextEditor(text: $draft).writingToolsBehavior(.disabled)
        } else {
            TextEditor(text: $draft)
        }
    }

    private var warning: String? {
        do {
            _ = try ScribeOutputPolicy.validatedManualEdit(draft)
            return nil
        } catch ScribeProviderError.emptyResult { return "Enter some text." }
        catch ScribeProviderError.resultTooLarge { return "Shorten the copy to 64 KB." }
        catch { return "Remove unsupported control characters." }
    }

    @ViewBuilder private var endingControls: some View {
        switch recorder.phase {
        case .idle, .failed:
            if case .failed(let message) = recorder.phase {
                Text(message).font(.caption).foregroundStyle(FlowTheme.error)
            }
            Button("Record ending") { recorder.start() }
                .accessibilityHint("Transcribe locally and review before appending")
                .accessibilityIdentifier("interrupted-record-ending")
        case .starting, .recording:
            // The fixed controls own Stop and Cancel for this take.
            EmptyView()
        case .processing:
            HStack {
                Text("Transcribing ending…")
                if let take = recorder.takeID {
                    Button("Cancel") { recorder.discard(takeID: take) }
                }
            }
        case .cancelling:
            Text("Stopping…").font(.caption)
        case .review(let words, let interrupted):
            Text(interrupted ? "Ending interrupted. Check for missing words." : "Review the ending before appending.")
                .font(.caption).fixedSize(horizontal: false, vertical: true)
            ScrollView {
                Text(verbatim: words).textSelection(.enabled)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
            .frame(maxHeight: 100)
            if let take = recorder.takeID {
                HStack {
                    Button("Discard ending") { recorder.discard(takeID: take) }
                    Button("Append") {
                        if let updated = recorder.appendReviewedEnding(takeID: take, to: draft) { draft = updated }
                    }
                    .accessibilityIdentifier("interrupted-append-ending")
                }
            }
        }
    }

    private var endingPending: Bool {
        switch recorder.phase {
        case .idle, .failed: false
        default: true
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            if editing {
                Text("Check for missing words and finish the ending. Edits disappear when you close this review.")
                    .font(.caption).fixedSize(horizontal: false, vertical: true)
                editor
                    .font(.body)
                    .foregroundStyle(FlowTheme.textPrimary)
                    .autocorrectionDisabled()
                    .frame(minHeight: 72, idealHeight: 108, maxHeight: 160)
                    .accessibilityLabel("Edit a copy of the partial transcript")
                    .help("Control Tab moves to the next control. Control Shift Tab goes back.")
                    .accessibilityHint("Use Control Tab to move to the next control or Control Shift Tab to go back.")
                    .accessibilityIdentifier("interrupted-copy-editor")
                    .onChange(of: draft) { _, _ in copied = nil }
                endingControls
                if let warning {
                    Text(warning).font(.caption).foregroundStyle(FlowTheme.error)
                } else if copied == false {
                    Text("Couldn’t copy. Check that the recording is still available.")
                        .font(.caption).fixedSize(horizontal: false, vertical: true)
                }
                HStack {
                    Button("Discard edits") { discard() }
                        .accessibilityIdentifier("interrupted-discard-edits")
                    Spacer()
                    Button(copied == true ? "Copied" : "Copy edited text") { copied = copy(draft) }
                        .disabled(warning != nil || endingPending)
                        .accessibilityIdentifier("interrupted-copy-edited")
                }
            } else {
                Button("Finish a copy…") {
                    draft = original
                    editing = true
                }
                .accessibilityIdentifier("interrupted-finish-copy")
            }
        }
        .privacySensitive()
        .onDisappear { discard() }
        .onChange(of: controlState) { _, state in
            if state == .inactive { cancelCapture() }
        }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didResignActiveNotification)) { _ in
            cancelCapture()
        }
    }

    private func cancelCapture() {
        if recorder.phase == .starting || recorder.phase == .recording { recorder.discard() }
    }

    private func discard() {
        recorder.discard()
        editing = false
        draft = ""
        copied = nil
    }
}

struct TemporaryTranscriptControls: View {
    @State private var revealedID: UUID?
    @ObservedObject var appModel: AppModel
    @State private var copiedID: UUID?
    @State private var failedID: UUID?

    var body: some View {
        VStack(alignment: .leading, spacing: 7) {
            if !appModel.savesTranscriptHistory {
                Label("History saving is off", systemImage: "lock")
                    .font(.callout.weight(.medium))
            }
            if let id = appModel.temporaryTranscriptID {
                if let notice = appModel.temporaryDeliveryNotice {
                    DictationDeliveryLabel(notice: notice)
                }
                Text("Temporary result · Available for up to two minutes. Excluded from search and export.")
                    .font(.callout)
                    .fixedSize(horizontal: false, vertical: true)
                if revealedID == id, let text = appModel.temporaryTranscriptText(id) {
                    ScrollView {
                        VStack(alignment: .leading, spacing: 8) {
                            if appModel.temporaryDeliveryNotice?.offersRemainder == true {
                                DictationRemainderReview(text: text) {
                                    appModel.copyDictationRemainder(after: $0, occurrence: $1, from: .temporary(id))
                                }
                                .id(id)
                            }
                            if let unsent = appModel.temporaryUnsentText(id) {
                                UnsentDictationReview(unsent: unsent) {
                                    appModel.copyTemporaryUnsentText(id, reviewed: unsent)
                                }
                                .id("unsent-\(id)")
                                Text("Full transcript").font(.caption.bold())
                            }
                            Text(verbatim: text)
                                .textSelection(.enabled)
                                .frame(maxWidth: .infinity, alignment: .leading)
                                .foregroundStyle(FlowTheme.textPrimary)
                        }
                        .privacySensitive()
                    }
                    .frame(minHeight: 44, maxHeight: 156)
                    .accessibilityIdentifier("temporary-transcript-preview")
                    if appModel.temporaryDeliveryNotice == .interrupted {
                        InterruptedCopyEditor(original: text, appModel: appModel, source: .temporary(id))
                            .id(id)
                    }
                }
                HStack(spacing: 10) {
                    Button(revealedID == id ? "Hide" : "Review") {
                        revealedID = revealedID == id ? nil : id
                    }
                    .accessibilityIdentifier("temporary-transcript-review")
                    Button(copiedID == id ? "Copied" : (appModel.temporaryDeliveryNotice == .interrupted ? "Copy partial" : "Copy last result")) {
                        let copied = appModel.copyTemporaryTranscript(id)
                        copiedID = copied ? id : nil
                        failedID = copied ? nil : id
                    }
                    Button("Forget") { appModel.forgetTemporaryTranscript(id) }
                }
                .task(id: copiedID) {
                    guard copiedID == id else { return }
                    do { try await Task.sleep(for: .seconds(1.2)) } catch { return }
                    copiedID = nil
                }
                if failedID == id { Text("Could not copy").font(.caption) }
            }
        }
        .foregroundStyle(FlowTheme.textSecondary)
        .onDisappear { revealedID = nil }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didResignActiveNotification)) { _ in
            revealedID = nil
        }
    }
}

private struct StenoSpeechHistoryContent: View {
    @ObservedObject var appModel: AppModel
    let selectedID: UUID?
    let onBack: () -> Void
    let onOpenTranscript: (TranscriptHistoryItem) -> Void
    @State private var query = ""
    @State private var scope = TranscriptHistorySearch.Scope.all
    @State private var includesOriginals = true
    @State private var retryFeedback: String?
    @State private var limit = TranscriptHistoryPolicy.initialPreviewCount
    @State private var completed: TranscriptHistorySearch?
    @State private var matches = [TranscriptHistorySearch.Match]()

    private var search: TranscriptHistorySearch {
        .init(text: query.trimmingCharacters(in: .whitespacesAndNewlines),
              scope: scope, revision: appModel.transcriptHistoryRevision, includesOriginals: includesOriginals,
              unsavedIDs: scope == .unsaved ? appModel.unsavedHistoryIDs : [])
    }

    var body: some View {
        let selected = selectedID.flatMap { id in appModel.transcriptHistory.first { $0.id == id } }
        // Keep the list mounted so returning from a long entry preserves the
        // query, filter, expanded pages and scroll position.
        historyList
            .opacity(selected == nil ? 1 : 0)
            .disabled(selected != nil)
            .allowsHitTesting(selected == nil)
            // Apply visibility to the list as a whole. Propagating “visible”
            // to each child also exposes the decorative search symbol.
            .accessibilityElement(children: .contain)
            .accessibilityHidden(selected != nil)
            .overlay {
                if let selected {
                    TranscriptHistoryDetailView(
                        appModel: appModel, item: selected, search: search, copyStatus: appModel.transcriptCopyFeedback.status(for: selected.id),
                        onBack: onBack, onCopy: { appModel.copyTranscript(selected) },
                        onCopyUnsent: { appModel.copyUnsentText(selected) },
                        onDelete: appModel.deleteHistoryEntry
                    )
                    .id(selected.id)
                }
            }
    }

    private func recoveryControls(_ request: TranscriptHistorySearch) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            // The list stays mounted behind detail. Remove its recorder
            // explicitly so a hidden review cannot keep the microphone.
            if selectedID == nil && (!appModel.savesTranscriptHistory || appModel.temporaryTranscriptID != nil) {
                TemporaryTranscriptControls(appModel: appModel)
            }
            if let notice = appModel.historyStorageNotice {
                Label(notice, systemImage: "exclamationmark.triangle")
                    .font(.callout)
                    .fixedSize(horizontal: false, vertical: true)
            }
            if !appModel.unsavedHistoryIDs.isEmpty {
                let unsaved = appModel.unsavedHistoryIDs
                if appModel.canRetryHistorySave {
                    Button("Retry saving all unsaved entries") {
                        let saved = appModel.retryHistorySave(revision: request.revision, unsaved: unsaved)
                        retryFeedback = saved ? "History update confirmed." : "Couldn’t confirm the save. Review the current entries."
                    }
                    .help("Retry the full history update, including stored Compose originals. No temporary results are added.")
                    .accessibilityIdentifier("history-retry-save")
                }
                Button("Export unsaved results (\(unsaved.count))…") {
                    appModel.exportTranscriptHistory(includeOriginals: false, limitingTo: unsaved,
                                                     expectedRevision: request.revision) { appModel.unsavedHistoryIDs == unsaved }
                }
                .help("Saves only unsaved entries, without separate Compose originals. Search filters do not apply.")
            }
            if let retryFeedback {
                Text(retryFeedback).font(.callout).fixedSize(horizontal: false, vertical: true)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private var historyList: some View {
        let request = search
        let count = request.isActive ? (completed == request ? matches.count : nil) : appModel.transcriptHistory.count
        return VStack(alignment: .leading, spacing: 0) {
            VStack(alignment: .leading, spacing: 14) {
                HStack(alignment: .firstTextBaseline, spacing: 10) {
                    Text("Dictation history")
                        .font(.system(size: 26, weight: .regular, design: .serif))
                        .foregroundStyle(FlowTheme.textPrimary)
                    if let count, !appModel.transcriptHistory.isEmpty {
                        Text(request.isActive ? "\(count) of \(appModel.transcriptHistory.count)" : "\(count)")
                            .font(.system(size: 13, weight: .medium))
                            .foregroundStyle(FlowTheme.textSecondary)
                    }
                }
                if !appModel.transcriptHistory.isEmpty || request.isActive {
                    searchControls
                    if !includesOriginals {
                        Button("Results only · Show originals") { includesOriginals = true }
                            .buttonStyle(.link)
                            .font(.caption)
                            .help("This view hides original Compose dictation from search, details and export choices. Stored entries are unchanged.")
                            .accessibilityIdentifier("history-show-originals")
                    }
                }
            }
            .frame(maxWidth: StenoLayout.contentMaxWidth, alignment: .leading)
            .padding(.horizontal, StenoLayout.contentHorizontalPadding)
            .padding(.top, StenoLayout.contentTopPadding)
            .padding(.bottom, 16)
            .frame(maxWidth: .infinity)

            ScrollView {
                VStack(alignment: .leading, spacing: 0) {
                    recoveryControls(request)
                        .padding(.bottom, 12)
                    if request.isActive {
                        if completed != request {
                            StenoEmptyLine(text: "Searching history…")
                        } else if matches.isEmpty {
                            StenoEmptyLine(text: "No matching entries")
                            Button("Clear search and filters", action: resetSearch)
                        } else {
                            LazyVStack(alignment: .leading, spacing: 0) {
                                ForEach(matches.prefix(limit)) { match in
                                    row(match.item, first: match.id == matches.first?.id, match: match)
                                }
                            }
                        }
                    } else {
                        DictationOriginalReview(appModel: appModel)
                        if let latest = appModel.transcriptHistory.first {
                            StenoLatestTranscriptCard(
                                item: latest,
                                copyStatus: appModel.transcriptCopyFeedback.status(for: latest.id),
                                onOpen: { onOpenTranscript(latest) },
                                onCopy: { appModel.copyTranscript(latest) }
                            )
                            .padding(.bottom, 28)
                            let earlier = appModel.transcriptHistory.prefix(limit).dropFirst()
                            if !earlier.isEmpty {
                                StenoSectionHeader(title: "Earlier", count: earlier.count)
                                    .padding(.bottom, 4)
                                LazyVStack(alignment: .leading, spacing: 0) {
                                    ForEach(earlier) { item in
                                        row(item, first: item.id == earlier.first?.id)
                                    }
                                }
                            }
                        } else {
                            StenoEmptyLine(text: "No saved dictations")
                        }
                    }
                    if let count, count > limit {
                        CadenceActionButton(title: "Show more", role: .secondary,
                                            accessibilityIdentifier: "dictation-history-show-more") {
                            limit = limit == TranscriptHistoryPolicy.initialPreviewCount
                                ? TranscriptHistoryPolicy.expandedPreviewCount
                                : limit + TranscriptHistoryPolicy.expandedPreviewCount
                        }
                        .padding(.top, 20)
                    }
                    if request.isActive, completed == request, !matches.isEmpty {
                        Button("Export matching results (\(matches.count))…") {
                            guard completed == request, request == search else { return }
                            appModel.exportTranscriptHistory(includeOriginals: false, limitingTo: Set(matches.map(\.id)),
                                                             expectedRevision: request.revision) { completed == request && request == search }
                        }
                        .help(request.includesOriginals
                              ? "Exports results even when only the original matched. Separate originals are excluded."
                              : "Exports matching results only. Original Compose dictation is excluded.")
                        .padding(.top, 16)
                    } else if !request.isActive, !appModel.transcriptHistory.isEmpty {
                        Menu("Export history") {
                            Button("Results only…") {
                                guard request == search else { return }
                                appModel.exportTranscriptHistory(includeOriginals: false, expectedRevision: request.revision) { request == search }
                            }
                            if request.includesOriginals {
                                Button("Include original Compose dictation…") {
                                    guard request == search else { return }
                                    appModel.exportTranscriptHistory(includeOriginals: true, expectedRevision: request.revision) { request == search }
                                }
                            }
                        }
                        .fixedSize()
                        .modifier(CadenceMenuActivation(identifier: "dictation-history-export"))
                        .padding(.top, 16)
                    }
                }
                .frame(maxWidth: StenoLayout.contentMaxWidth, alignment: .topLeading)
                .padding(.bottom, StenoLayout.contentBottomPadding)
                .padding(.horizontal, StenoLayout.contentHorizontalPadding)
                .frame(maxWidth: .infinity, alignment: .top)
            }
        }
        .onChange(of: request.revision) { _, _ in retryFeedback = nil }
        .background(FlowTheme.background)
        .task(id: request) {
            limit = TranscriptHistoryPolicy.initialPreviewCount
            completed = nil
            matches = []
            guard request.isActive else { return }
            if !request.text.isEmpty { try? await Task.sleep(for: .milliseconds(150)) }
            guard !Task.isCancelled, request == search else { return }
            guard let result = await request.currentMatches(in: appModel.transcriptHistory, current: { search }),
                  !Task.isCancelled, request == search else { return }
            matches = result
            completed = request
        }
        .onDisappear {
            matches = []
            completed = nil
        }
    }

    private func row(_ item: TranscriptHistoryItem, first: Bool, match: TranscriptHistorySearch.Match? = nil) -> some View {
        StenoTranscriptHistoryRow(
            item: item, showsTopSeparator: !first,
            copyStatus: appModel.transcriptCopyFeedback.status(for: item.id),
            onOpen: { onOpenTranscript(item) }, onCopy: { appModel.copyTranscript(item) },
            match: match
        )
    }

    private var searchControls: some View {
        HStack(spacing: 12) {
            HStack(spacing: 8) {
                Image(systemName: "magnifyingglass")
                    .foregroundStyle(FlowTheme.textSecondary)
                    .accessibilityHidden(true)
                TextField("Search transcripts and drafts", text: $query)
                    .textFieldStyle(.plain)
                    .accessibilityLabel("Search dictation history")
                    .accessibilityIdentifier("dictation-history-search")
                if !query.isEmpty {
                    Button { query = "" } label: { Image(systemName: "xmark.circle.fill") }
                        .buttonStyle(.cadencePlain)
                        .accessibilityLabel("Clear search")
                }
            }
            .padding(10)
            .background(FlowTheme.subtle, in: RoundedRectangle(cornerRadius: 8))
            Menu {
                Picker("Filter history", selection: $scope) {
                    ForEach(TranscriptHistorySearch.Scope.allCases, id: \.self) { value in
                        Text(value.rawValue).tag(value)
                    }
                }
                Divider()
                Toggle("Include original Compose dictation", isOn: $includesOriginals)
            } label: {
                Label(scope.rawValue, systemImage: "line.3.horizontal.decrease.circle")
            }
            .fixedSize()
            .accessibilityLabel("Filter history")
            .accessibilityValue(scope.rawValue + (includesOriginals ? ", includes originals" : ", results only"))
            .modifier(CadenceMenuActivation(identifier: "dictation-history-filter"))
        }
    }

    private func resetSearch() {
        query = ""
        scope = .all
    }
}

private struct StenoSectionHeader: View {
    let title: String
    let count: Int

    var body: some View {
        HStack(spacing: 10) {
            Text(title)
                .font(.system(size: 14, weight: .semibold))
                .foregroundStyle(FlowTheme.textPrimary)
            Text("\(count)")
                .font(.system(size: 13))
                .foregroundStyle(FlowTheme.textTertiary)
            Spacer()
        }
        .padding(.bottom, 14)
        .overlay(alignment: .bottom) {
            Rectangle()
                .fill(FlowTheme.border.opacity(0.55))
                .frame(height: 1)
        }
    }
}

private struct StenoCalendarSignInCard: View {
    let state: GoogleCalendarConnectionState
    let isConnecting: Bool
    let onSignIn: () -> Void

    var body: some View {
        HStack(spacing: 14) {
            Image(systemName: "calendar")
                .font(.system(size: 15, weight: .semibold))
                .foregroundStyle(FlowTheme.textSecondary)
                .frame(width: 30, height: 30)
                .background(FlowTheme.subtle, in: RoundedRectangle(cornerRadius: 8, style: .continuous))

            VStack(alignment: .leading, spacing: 4) {
                Text("Connect your calendar")
                    .font(.system(size: 14, weight: .semibold))
                    .foregroundStyle(FlowTheme.textPrimary)

                Text(statusText)
                    .font(.system(size: 12.5))
                    .foregroundStyle(FlowTheme.textSecondary)
                    .lineLimit(2)
            }

            Spacer()

            GoogleSignInButton(
                isConnecting: isConnecting,
                isEnabled: state.isConfigured,
                accessibilityIdentifier: "google-sign-in-button",
                action: primaryAction
            )
        }
        .padding(14)
        .background(FlowTheme.elevated, in: RoundedRectangle(cornerRadius: 8, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 8, style: .continuous)
                .stroke(FlowTheme.border.opacity(0.75), lineWidth: 1)
        )
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("calendar-sign-in-card")
    }

    private var statusText: String {
        if isConnecting {
            return "Complete Google sign-in in the browser window."
        }
        if !state.isConfigured {
            return state.errorMessage ?? "Google Sign-In is not configured in this build."
        }
        return state.errorMessage ?? "Use your Google account to show meetings today and tomorrow."
    }

    private func primaryAction() {
        onSignIn()
    }
}

private struct StenoUpcomingCard: View {
    let event: GoogleCalendarEvent
    let source: MeetingCaptureSource
    let detected: Bool
    let canRecord: Bool
    let onJoinCalendarEvent: (GoogleCalendarEvent) -> Void
    let onRecord: () -> Void

    var body: some View {
        HStack(spacing: 18) {
            VStack(alignment: .leading, spacing: 3) {
                Text(event.startDate.formatted(.dateTime.hour().minute()))
                    .font(.system(size: 14, weight: .semibold))
                    .foregroundStyle(FlowTheme.textPrimary)
                    .monospacedDigit()
                Text(durationText)
                    .font(.system(size: 11, weight: .medium))
                    .foregroundStyle(FlowTheme.textSecondary)
            }
            .frame(width: 72, alignment: .leading)
            .overlay(alignment: .trailing) {
                Rectangle()
                    .fill(FlowTheme.border.opacity(0.5))
                    .frame(width: 1)
            }

            VStack(alignment: .leading, spacing: 5) {
                Text(event.title)
                    .font(.system(size: 14, weight: .semibold))
                    .foregroundStyle(FlowTheme.textPrimary)
                    .lineLimit(1)

                Text(detailText)
                    .font(.system(size: 12.5, weight: .medium))
                    .foregroundStyle(FlowTheme.textSecondary)
                    .lineLimit(1)
            }

            Spacer(minLength: 0)

            Button(action: onRecord) {
                VStack(spacing: 2) {
                    Label("Record", systemImage: "record.circle")
                        .font(.system(size: 12.5, weight: .semibold))
                    Text(source.displayName)
                        .font(.system(size: 11, weight: .medium))
                        .foregroundStyle(FlowTheme.textSecondary)
                }
                .frame(minHeight: 36)
                .fixedSize(horizontal: true, vertical: false)
                .contentShape(Rectangle())
            }
            .buttonStyle(.cadencePlain)
            .disabled(!canRecord)
            .help("Record with \(source.displayName) without opening a meeting link.")
            .accessibilityLabel("Record \(event.title) with \(source.displayName)")
            .accessibilityHint("Starts a recording in a meeting note without joining the call.")
            .accessibilityIdentifier(detected ? "calendar-detected-start-capture"
                                      : "calendar-event-record-\(accessibilityIdentifierSuffix(event.id))")

            if let provider = event.meetingProvider {
                Button {
                    onJoinCalendarEvent(event)
                } label: {
                    HStack(spacing: 6) {
                        MeetingProviderIcon(provider: provider)
                        Text("Join")
                            .font(.system(size: 12.5, weight: .semibold))
                    }
                    .foregroundStyle(FlowTheme.background)
                    .padding(.horizontal, 10)
                    .frame(height: 28)
                    .background(FlowTheme.textPrimary, in: RoundedRectangle(cornerRadius: 6, style: .continuous))
                }
                .buttonStyle(.cadencePlain)
                .accessibilityLabel("Join \(provider.displayName) meeting \(event.title)")
                .accessibilityIdentifier("calendar-event-join-\(accessibilityIdentifierSuffix(event.id))")
            } else {
                Text("No link")
                    .font(.system(size: 11.5, weight: .medium))
                    .fixedSize()
                    .foregroundStyle(FlowTheme.textTertiary)
                    .help("No meeting link included")
                    .accessibilityLabel("No meeting link included")
                    .accessibilityIdentifier("calendar-event-no-meeting-link-\(accessibilityIdentifierSuffix(event.id))")
            }
        }
        .padding(.horizontal, 16)
        .frame(height: 72)
        .background(FlowTheme.elevated, in: RoundedRectangle(cornerRadius: 8, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 8, style: .continuous)
                .stroke(FlowTheme.border.opacity(0.75), lineWidth: 1)
        )
        .accessibilityElement(children: .contain)
        .accessibilityLabel(accessibilityLabel)
        .accessibilityIdentifier("calendar-event-card-\(accessibilityIdentifierSuffix(event.id))")
    }

    private var accessibilityLabel: String {
        "\(event.title), \(event.startDate.formatted(.dateTime.hour().minute())), \(detailText)"
    }

    private var durationText: String {
        let minutes = max(Int(event.endDate.timeIntervalSince(event.startDate) / 60), 0)
        if minutes < 60 {
            return "\(minutes)m"
        }
        let hours = minutes / 60
        let remainingMinutes = minutes % 60
        return remainingMinutes == 0 ? "\(hours)h" : "\(hours)h \(remainingMinutes)m"
    }

    private var detailText: String {
        if detected { return "Meeting detected" }
        if !event.attendeeEmails.isEmpty {
            return "\(event.attendeeEmails.count) attendees"
        }
        if let calendarTitle = event.calendarTitle?.trimmingCharacters(in: .whitespacesAndNewlines),
           !calendarTitle.isEmpty {
            return calendarTitle
        }
        return event.meetingURL == nil ? "Calendar event" : "Video meeting"
    }
}

private struct MeetingProviderIcon: View {
    let provider: GoogleMeetingProvider

    var body: some View {
        ZStack {
            Circle()
                .fill(providerColor)

            if provider == .microsoftTeams {
                Text("T")
                    .font(.system(size: 9, weight: .bold))
                    .foregroundStyle(Color.white)
            } else if let assetName = provider.assetName {
                Image(assetName)
                    .resizable()
                    .scaledToFit()
                    .frame(width: 9, height: 9)
            } else {
                Image(systemName: "video.fill")
                    .resizable()
                    .scaledToFit()
                    .foregroundStyle(Color.white)
                    .frame(width: 8, height: 8)
            }
        }
        .frame(width: 16, height: 16)
        .accessibilityHidden(true)
    }

    private var providerColor: Color {
        switch provider {
        case .googleMeet:
            return Color(red: 0.00, green: 0.54, blue: 0.48)
        case .zoom:
            return Color(red: 0.04, green: 0.36, blue: 1.00)
        case .microsoftTeams:
            return Color(red: 0.39, green: 0.40, blue: 0.66)
        case .other:
            return FlowTheme.textSecondary
        }
    }
}

private extension TranscriptHistoryItem {
    func spokenSummary(match: TranscriptHistorySearch.Match? = nil) -> String {
        let source = match?.inOriginal == true ? "Match in original dictation" : nil
        return [deliveryNotice?.title, source, match?.excerpt ?? text]
            .compactMap { $0 }.joined(separator: ". ")
    }
}

private struct StenoTranscriptHistoryRow: View {
    let item: TranscriptHistoryItem
    var showsTopSeparator = true
    let copyStatus: TranscriptCopyFeedback.Status
    let onOpen: () -> Void
    let onCopy: () -> Void
    var match: TranscriptHistorySearch.Match? = nil

    var body: some View {
        HStack(spacing: 12) {
            Button(action: onOpen) { rowContent }
                .accessibilityLabel(item.isComposeResult ? "Open Compose entry from \(timeLabel)" : "Open dictation from \(timeLabel)")
                .accessibilityValue(item.spokenSummary(match: match))
                .accessibilityIdentifier("speech-history-open-\(item.id.uuidString)")

            Button(action: onCopy) { copyLabel }
                .accessibilityLabel(copyStatus.title(item.copyActionTitle))
                .accessibilityIdentifier("speech-history-copy-\(item.id.uuidString)")
        }
        .buttonStyle(.cadencePlain)
        .padding(.horizontal, 16)
        .padding(.vertical, 14)
        .overlay(alignment: .top) {
            if showsTopSeparator {
                Rectangle()
                    .fill(FlowTheme.border.opacity(0.48))
                    .frame(height: 1)
            }
        }
    }

    private var timeLabel: String {
        match == nil ? item.createdAt.formatted(.dateTime.hour().minute())
            : item.createdAt.formatted(.dateTime.month(.abbreviated).day().hour().minute())
    }

    private var rowContent: some View {
        HStack(alignment: .firstTextBaseline, spacing: 18) {
            if match == nil {
                Text(timeLabel)
                    .font(.system(size: 12.5))
                    .foregroundStyle(FlowTheme.textSecondary)
                    .monospacedDigit()
                    .frame(width: 64, alignment: .leading)
            }

            VStack(alignment: .leading, spacing: 5) {
                if match != nil {
                    Text(timeLabel).font(.caption).foregroundStyle(FlowTheme.textSecondary)
                }
                if item.isComposeResult { CadenceComposeLabel() }
                if let notice = item.deliveryNotice { DictationDeliveryLabel(notice: notice) }
                if match?.inOriginal == true {
                    Text("Match in original dictation · Copy uses the draft")
                        .font(.caption)
                        .foregroundStyle(FlowTheme.textSecondary)
                }
                Text(verbatim: match?.excerpt ?? item.text)
                    .font(.system(size: 13.5, weight: .medium))
                    .foregroundStyle(FlowTheme.textPrimary)
                    .lineLimit(2)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
            Image(systemName: "chevron.right")
                .foregroundStyle(FlowTheme.textSecondary)
        }
        .multilineTextAlignment(.leading)
        .contentShape(Rectangle())
    }

    private var copyLabel: some View {
        Label(copyStatus.title("Copy"), systemImage: copyStatus.symbol)
            .font(.system(size: 12, weight: .medium))
            .foregroundStyle(FlowTheme.textSecondary)
            .fixedSize()
            .padding(7)
            .background(FlowTheme.subtle, in: RoundedRectangle(cornerRadius: 6, style: .continuous))
    }
}

private struct StenoLatestTranscriptCard: View {
    let item: TranscriptHistoryItem
    let copyStatus: TranscriptCopyFeedback.Status
    let onOpen: () -> Void
    let onCopy: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                HStack(spacing: 10) {
                    Text(item.createdAt.formatted(.dateTime.month(.abbreviated).day().hour().minute()))
                        .font(.system(size: 12, weight: .medium))
                        .foregroundStyle(FlowTheme.textSecondary)
                    if item.isComposeResult {
                        CadenceComposeLabel()
                    }
                }
                Spacer()
                CadenceActionButton(
                    title: copyStatus.title("Copy"),
                    role: .quiet,
                    accessibilityIdentifier: "speech-latest-copy-button",
                    action: onCopy
                )
                .accessibilityLabel(copyStatus.title(item.copyActionTitle))
            }

            if let notice = item.deliveryNotice { DictationDeliveryLabel(notice: notice) }

            Button(action: onOpen) {
                HStack(alignment: .firstTextBaseline, spacing: 10) {
                    transcriptText
                    Image(systemName: "chevron.right")
                        .font(.system(size: 11, weight: .semibold))
                        .foregroundStyle(FlowTheme.textSecondary)
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.cadencePlain)
            .accessibilityLabel(item.isComposeResult ? "Open Compose entry" : "Open latest saved dictation")
            .accessibilityValue(item.spokenSummary())
            .accessibilityIdentifier("speech-latest-open-button")
        }
        .padding(14)
        .background(FlowTheme.elevated, in: RoundedRectangle(cornerRadius: 8, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 8, style: .continuous)
                .stroke(FlowTheme.border, lineWidth: 1)
        )
    }

    private var transcriptText: some View {
        Text(item.text)
            .font(.system(size: 14))
            .foregroundStyle(FlowTheme.textPrimary)
            .lineLimit(4)
            .fixedSize(horizontal: false, vertical: true)
            .frame(maxWidth: .infinity, alignment: .leading)
            .multilineTextAlignment(.leading)
    }
}

private struct TranscriptHistoryDetailView: View {
    @ObservedObject var appModel: AppModel
    let item: TranscriptHistoryItem
    let search: TranscriptHistorySearch
    let copyStatus: TranscriptCopyFeedback.Status
    let onBack: () -> Void
    let onCopy: () -> Void
    let onCopyUnsent: () -> Bool
    let onDelete: (TranscriptHistoryItem) -> Bool
    @State private var pendingDeletion: TranscriptHistoryItem?
    @State private var deletionFailed = false

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 12) {
                Button(action: onBack) {
                    Label("Dictation history", systemImage: "chevron.left")
                        .font(.system(size: 12.5, weight: .medium))
                        .foregroundStyle(FlowTheme.textSecondary)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.cadencePlain)
                .accessibilityLabel("Back to dictation history")
                .accessibilityIdentifier("dictation-history-back")
                .keyboardShortcut(.cancelAction)
                Spacer()
                Button {
                    pendingDeletion = item
                } label: {
                    Image(systemName: "trash")
                        .frame(width: 28, height: 28)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.cadencePlain)
                .help("Delete from dictation history")
                .accessibilityLabel("Delete from dictation history")
                .accessibilityIdentifier("dictation-history-delete")
                .confirmationDialog("Delete this entry from history?", isPresented: Binding(
                    get: { pendingDeletion != nil },
                    set: { if !$0 { pendingDeletion = nil } }
                ), titleVisibility: .visible, presenting: pendingDeletion) { snapshot in
                    Button("Delete entry", role: .destructive) {
                        if onDelete(snapshot) { onBack() } else { deletionFailed = true }
                    }
                    Button("Cancel", role: .cancel) {}
                } message: { snapshot in
                    Text(snapshot.isComposeResult
                         ? "This removes both the saved draft and original dictation. Your clipboard, editor and previous exports stay unchanged."
                         : "This removes the saved transcript. Your clipboard, editor and previous exports stay unchanged.")
                }
                CadenceActionButton(
                    title: copyStatus.title(item.copyActionTitle),
                    role: .secondary,
                    accessibilityIdentifier: item.isComposeResult ? "compose-history-copy-button" : "dictation-history-copy-button",
                    action: onCopy
                )
            }
            .frame(maxWidth: StenoLayout.contentMaxWidth)
            .padding(.horizontal, StenoLayout.contentHorizontalPadding)
            .padding(.top, StenoLayout.contentTopPadding)
            .padding(.bottom, 20)
            .frame(maxWidth: .infinity)

            ScrollView {
                VStack(alignment: .leading, spacing: 20) {
                    HStack(spacing: 12) {
                        if item.isComposeResult {
                            CadenceComposeIcon(size: 22)
                        } else {
                            Image(systemName: "waveform").font(.title2)
                        }
                        VStack(alignment: .leading, spacing: 3) {
                            Text(item.isComposeResult ? "Compose entry" : "Dictation")
                                .font(.system(size: 26, weight: .regular, design: .serif))
                            Text(item.createdAt.formatted(.dateTime.month(.wide).day().year().hour().minute()))
                                .font(.system(size: 12))
                                .foregroundStyle(FlowTheme.textSecondary)
                        }
                    }
                    if deletionFailed {
                        Text(appModel.historyStorageNotice ?? "Could not delete this version. Check the current entry and try again.")
                            .font(.callout)
                    }
                    if let notice = item.deliveryNotice { DictationDeliveryLabel(notice: notice) }
                    if item.deliveryNotice == .interrupted, !item.isComposeResult {
                        InterruptedCopyEditor(original: item.text, appModel: appModel, source: .saved(item))
                            .id(item.id)
                    }
                    if let notice = item.deliveryNotice, notice.offersRemainder,
                       !item.isComposeResult || notice != .returnSkipped {
                        DictationRemainderReview(text: item.text) {
                            appModel.copyDictationRemainder(after: $0, occurrence: $1, from: .saved(item))
                        }
                        .id(item.id)
                    }
                    if let unsent = item.unsentText {
                        UnsentDictationReview(unsent: unsent, copy: onCopyUnsent)
                            .id("unsent-\(item.id)")
                    }
                    ForEach(search.sections(for: item)) { section in
                        historySection(section)
                    }
                    if !item.isComposeResult {
                        DictionarySpellingForm(appModel: appModel, historySpelling: search.spellingCandidate(in: item) ?? "", historyItem: item)
                            .background(FlowTheme.elevated, in: RoundedRectangle(cornerRadius: 8))
                    }
                }
                .foregroundStyle(FlowTheme.textPrimary)
                .frame(maxWidth: StenoLayout.contentMaxWidth, alignment: .leading)
                .padding(.bottom, StenoLayout.contentBottomPadding)
                .padding(.horizontal, StenoLayout.contentHorizontalPadding)
                .frame(maxWidth: .infinity, alignment: .top)
            }
        }
        .background(FlowTheme.background)
        // Give the container its own element so its identifier does not
        // replace Back, Copy or Delete on the individual controls.
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier(item.isComposeResult ? "compose-history-detail" : "dictation-history-detail")
    }

    private func historySection(_ section: TranscriptHistorySearch.Section) -> some View {
        VStack(alignment: .leading, spacing: 9) {
            Text(section.id.rawValue)
                .font(.system(size: 12, weight: .semibold))
                .foregroundStyle(FlowTheme.textSecondary)
            markedText(section)
                .font(.system(size: 14))
                .foregroundStyle(FlowTheme.textPrimary)
                .lineSpacing(3)
                .textSelection(.enabled)
                .frame(maxWidth: .infinity, alignment: .leading)
        }
        .padding(18)
        .background(FlowTheme.elevated, in: RoundedRectangle(cornerRadius: 8, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 8, style: .continuous)
                .stroke(FlowTheme.border, lineWidth: 1)
        )
    }

    private func markedText(_ section: TranscriptHistorySearch.Section) -> Text {
        let text = section.text
        guard let hit = section.hit else { return Text(verbatim: text) }
        var value = AttributedString(text[..<hit.lowerBound])
        var match = AttributedString(text[hit])
        match.underlineStyle = .single
        match.inlinePresentationIntent = .stronglyEmphasized
        value.append(match)
        value.append(AttributedString(text[hit.upperBound...]))
        return Text(value)
    }
}

private struct StenoPreviousNoteRow: View {
    let note: MeetingNote
    var showsTopSeparator = true
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            HStack(alignment: .firstTextBaseline, spacing: 18) {
                Text(note.updatedAt.formatted(.dateTime.hour().minute()))
                    .font(.system(size: 12.5))
                    .foregroundStyle(FlowTheme.textSecondary)
                    .monospacedDigit()
                    .frame(width: 64, alignment: .leading)

                VStack(alignment: .leading, spacing: 6) {
                    Text(note.displayTitle)
                        .font(.system(size: 14, weight: .semibold))
                        .foregroundStyle(FlowTheme.textPrimary)
                        .lineLimit(1)

                    Text(note.previewText)
                        .font(.system(size: 13))
                        .foregroundStyle(FlowTheme.textSecondary)
                        .lineLimit(1)
                }

                Spacer()

                if let durationText {
                    Text(durationText)
                        .font(.system(size: 12))
                        .foregroundStyle(FlowTheme.textSecondary)
                        .monospacedDigit()
                }
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 14)
            .background(Color.clear, in: RoundedRectangle(cornerRadius: 6, style: .continuous))
            .overlay(alignment: .top) {
                if showsTopSeparator {
                    Rectangle()
                        .fill(FlowTheme.border.opacity(0.48))
                        .frame(height: 1)
                }
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.cadencePlain)
        .accessibilityLabel("Open note \(note.displayTitle)")
        .accessibilityValue(note.previewText)
        .accessibilityIdentifier("previous-note-row-\(note.id.uuidString)")
    }

    private var durationText: String? {
        guard let duration = note.effectiveAudioRecordings.last?.duration,
              duration > 0 else { return nil }
        if duration < 60 {
            return "\(Int(duration.rounded()))s"
        }
        return "\(Int(duration / 60))m"
    }
}

private struct StenoEmptyLine: View {
    let text: String

    var body: some View {
        Text(text)
            .font(.system(size: 13))
            .foregroundStyle(FlowTheme.textSecondary)
            .padding(.vertical, 14)
    }
}

private struct GlobalAskMatch: Identifiable, Equatable, Sendable {
    let id = UUID()
    let noteID: UUID
    let revision: Date
    let title: String
    let source: String
    let snippet: String
}

private struct GlobalAskAnswer: Equatable, Sendable {
    let revision: UInt64
    let question: String
    let answer: String
    let matches: [GlobalAskMatch]

    nonisolated static func search(question: String, notes: [MeetingNote], revision: UInt64) async -> GlobalAskAnswer? {
        let query = MeetingEvidence.Query(question)
        var best = [(match: GlobalAskMatch, score: Int)]()
        var count = 0
        for note in notes {
            guard !Task.isCancelled else { return nil }
            guard let evidence = MeetingEvidence.forSearch(in: note) else { return nil }
            let title = MeetingEvidence.Entry(segmentID: nil, kind: .passage,
                                              quote: note.displayTitle, body: note.displayTitle)
            for offset in 0...evidence.entries.count {
                let entry = offset == 0 ? title : evidence.entries[offset - 1]
                guard !Task.isCancelled else { return nil }
                if let id = entry.segmentID, evidence.uniqueBlockIndices[id] == nil { continue }
                guard let hit = query.match(entry) else { continue }
                let score = hit.score
                let index = best.firstIndex { $0.score < score } ?? best.count
                count += 1
                guard index < 8 else { continue }
                guard let source = offset == 0 ? "Title" : evidence.citation(for: entry, in: note) else { continue }
                let match = GlobalAskMatch(noteID: note.id, revision: note.updatedAt, title: note.displayTitle,
                                           source: source, snippet: hit.snippet)
                best.insert((match, score), at: index)
                if best.count > 8 { best.removeLast() }
            }
        }
        let answer = count == 0 ? "No matching passages. Try a name, a number or a phrase from your notes."
            : "Showing \(best.count) of \(count) matching passages for “\(question)”."
        return GlobalAskAnswer(revision: revision, question: question, answer: answer, matches: best.map { $0.match })
    }
}

private struct MeetingNoteSelectionDetail: View {
    @ObservedObject var appModel: AppModel
    let noteID: UUID
    let onBack: () -> Void

    var body: some View {
        MeetingNotesView(appModel: appModel, presentation: .embedded, onBack: onBack)
            .background(FlowTheme.background)
            .task(id: noteID) {
                appModel.selectMeetingNote(id: noteID)
            }
    }
}

private struct MainSidebarHeader: View {
    let status: String
    let statusTint: Color

    var body: some View {
        HStack(spacing: 10) {
            Image(systemName: "waveform.circle.fill")
                .font(.system(size: 24, weight: .semibold))
                .foregroundStyle(FlowTheme.accent)

            VStack(alignment: .leading, spacing: 2) {
                Text("Cadence")
                    .font(.system(size: 15, weight: .semibold))
                    .foregroundStyle(FlowTheme.brandText)
                Text(status)
                    .font(.system(size: 11, weight: .medium))
                    .foregroundStyle(statusTint)
            }

            Spacer()
        }
        .padding(.horizontal, 14)
        .padding(.top, 14)
        .padding(.bottom, 10)
    }
}

private struct MainSidebarNewNoteButton: View {
    let action: () -> Void

    var body: some View {
        CadenceActionButton(title: "New note", role: .primary, action: action)
        .controlSize(.regular)
        .padding(.horizontal, 12)
        .padding(.top, 8)
        .padding(.bottom, 12)
    }
}

private struct MainSidebarRow: View {
    let title: String
    let detail: String
    let systemImage: String

    var body: some View {
        HStack(spacing: 10) {
            Image(systemName: systemImage)
                .foregroundStyle(.secondary)
                .frame(width: 16)

            VStack(alignment: .leading, spacing: 2) {
                Text(title)
                    .lineLimit(1)

                Text(detail)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }
        }
        .padding(.vertical, 3)
    }
}

private struct DashboardDetailView: View {
    @ObservedObject var appModel: AppModel
    let onOpenMeetings: () -> Void
    let onOpenSettings: () -> Void

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 20) {
                header

                LazyVGrid(columns: [
                    GridItem(.flexible(minimum: 300), spacing: 16),
                    GridItem(.flexible(minimum: 300), spacing: 16)
                ], spacing: 16) {
                    DictationPanel(appModel: appModel, onOpenSettings: onOpenSettings)
                    MeetingPanel(appModel: appModel, onOpenMeetings: onOpenMeetings)
                }

                RecentWorkPanel(
                    transcripts: Array(appModel.transcriptHistory.prefix(4)),
                    copyFeedback: appModel.transcriptCopyFeedback,
                    notes: Array(appModel.meetingNotes.prefix(4)),
                    onOpenMeetings: onOpenMeetings,
                    onCopy: { _ = appModel.copyTranscript($0) }
                )
            }
            .padding(28)
            .frame(maxWidth: 1120, alignment: .topLeading)
        }
        .background(FlowTheme.background)
    }

    private var header: some View {
        HStack(alignment: .center, spacing: 16) {
            VStack(alignment: .leading, spacing: 6) {
                Text("Today")
                    .font(.system(size: 34, weight: .semibold))
                    .foregroundStyle(FlowTheme.textPrimary)

                Text(appModel.backendDescription)
                    .font(.system(size: 13))
                    .foregroundStyle(FlowTheme.textSecondary)
                    .lineLimit(1)
            }

            Spacer()

            Button {
                _ = appModel.createMeetingNote()
                onOpenMeetings()
            } label: {
                Label("New Note", systemImage: "square.and.pencil")
            }
            .buttonStyle(CadenceActionButtonStyle(role: .primary))
            .controlSize(.large)
        }
    }
}

private struct DictationPanel: View {
    @ObservedObject var appModel: AppModel
    let onOpenSettings: () -> Void

    var body: some View {
        MainPanel {
            VStack(alignment: .leading, spacing: 18) {
                PanelTitle(title: "Dictation", systemImage: CadenceIconography.dictation)

                HStack(alignment: .firstTextBaseline, spacing: 8) {
                    Text(statusTitle)
                        .font(.system(size: 26, weight: .semibold))
                        .foregroundStyle(FlowTheme.textPrimary)

                    Circle()
                        .fill(statusTint)
                        .frame(width: 8, height: 8)
                }

                VStack(alignment: .leading, spacing: 8) {
                    MetricRow(title: "Mode", value: appModel.primaryTriggerMode.displayName)
                    MetricRow(title: "Shortcut", value: appModel.activeShortcutSummary.isEmpty ? "Off" : appModel.activeShortcutSummary)
                    MetricRow(title: "Quality", value: appModel.dictationQualityPreset.displayName)
                }

                if !appModel.permissions.allRequiredGranted {
                    PermissionSetupCard(appModel: appModel)
                }

                HStack(spacing: 10) {
                    if appModel.permissions.allRequiredGranted {
                        CadenceActionButton(title: "Check", role: .secondary) {
                            appModel.runSetupCheck()
                        }
                    }

                    CadenceActionButton(title: "Tune", role: .secondary, action: onOpenSettings)
                }
            }
        }
    }

    private var statusTitle: String {
        if appModel.userFacingErrorMessage != nil {
            return "Needs attention"
        }
        if !appModel.permissions.allRequiredGranted {
            return "Setup needed"
        }
        switch appModel.state {
        case .idle:
            return "Ready"
        case .listening:
            return "Recording"
        case .finalizing, .inserting:
            return "Working"
        case .error:
            return "Needs attention"
        }
    }

    private var statusTint: Color {
        switch appModel.state {
        case .idle:
            return appModel.permissions.allRequiredGranted ? FlowTheme.success : FlowTheme.accent
        case .listening:
            return FlowTheme.accent
        case .finalizing, .inserting:
            return FlowTheme.teal
        case .error:
            return FlowTheme.error
        }
    }
}

private struct MeetingPanel: View {
    @ObservedObject var appModel: AppModel
    let onOpenMeetings: () -> Void

    var body: some View {
        MainPanel {
            VStack(alignment: .leading, spacing: 18) {
                PanelTitle(title: "Meetings", systemImage: "text.badge.checkmark")

                HStack(alignment: .firstTextBaseline, spacing: 8) {
                    Text(meetingTitle)
                        .font(.system(size: 26, weight: .semibold))
                        .foregroundStyle(FlowTheme.textPrimary)
                        .lineLimit(1)
                }

                VStack(alignment: .leading, spacing: 8) {
                    MetricRow(title: "Calendar", value: appModel.googleCalendarConnectionState.isConnected ? "Connected" : "Not connected")
                    MetricRow(title: "Capture", value: captureTitle)
                    MetricRow(title: "Notes", value: "\(appModel.meetingNotes.count)")
                }

                if let session = appModel.meetingCaptureSession {
                    MeetingCaptureInlineStatus(session: session, clock: appModel.meetingCaptureClock)
                }

                HStack(spacing: 10) {
                    CadenceActionButton(title: "New", role: .primary) {
                        _ = appModel.createMeetingNote()
                        onOpenMeetings()
                    }

                    CadenceActionButton(title: "Open", role: .secondary, action: onOpenMeetings)
                }
            }
        }
    }

    private var meetingTitle: String {
        if let session = appModel.meetingCaptureSession {
            return session.noteTitle
        }
        if let detected = appModel.detectedCalendarMeeting {
            return detected.title
        }
        return appModel.meetingNotes.first?.displayTitle ?? "No notes"
    }

    private var captureTitle: String {
        if let session = appModel.meetingCaptureSession {
            switch session.phase {
            case .starting:
                return "Starting"
            case .recording:
                return "Recording"
            case .finalizing:
                return "Transcribing"
            }
        }

        switch appModel.systemAudioCaptureState {
        case .idle:
            return "Ready"
        case .starting:
            return "Starting"
        case .capturing:
            return "Recording"
        case .stopping:
            return "Finalizing"
        case .failed:
            return "Unavailable"
        }
    }
}

private struct MeetingCaptureInlineStatus: View {
    let session: MeetingCaptureSessionSummary
    @ObservedObject var clock: MeetingCaptureClock

    var body: some View {
        HStack(spacing: 9) {
            Image(systemName: symbolName)
                .font(.system(size: 12, weight: .semibold))
                .foregroundStyle(tint)
                .frame(width: 24, height: 24)

            VStack(alignment: .leading, spacing: 2) {
                Text(title)
                    .font(.system(size: 12.5, weight: .semibold))
                    .foregroundStyle(FlowTheme.textPrimary)
                    .lineLimit(1)

                Text("\(session.source.displayName) • \(clock.displayTime) captured")
                    .font(.system(size: 11))
                    .foregroundStyle(FlowTheme.textSecondary)
                    .lineLimit(1)
            }

            Spacer()
        }
        .padding(.vertical, 2)
    }

    private var title: String {
        switch session.phase {
        case .starting:
            return "Preparing capture"
        case .recording:
            return "Recording into meeting note"
        case .finalizing:
            return "Transcribing in background"
        }
    }

    private var symbolName: String {
        switch session.phase {
        case .starting:
            return "dot.radiowaves.left.and.right"
        case .recording:
            return "waveform"
        case .finalizing:
            return "text.bubble"
        }
    }

    private var tint: Color {
        session.phase == .recording ? FlowTheme.accent : FlowTheme.teal
    }

}

private struct RecentWorkPanel: View {
    let transcripts: [TranscriptHistoryItem]
    let copyFeedback: TranscriptCopyFeedback
    let notes: [MeetingNote]
    let onOpenMeetings: () -> Void
    let onCopy: (TranscriptHistoryItem) -> Void

    var body: some View {
        MainPanel {
            VStack(alignment: .leading, spacing: 16) {
                PanelTitle(title: "Recent", systemImage: "clock")

                if transcripts.isEmpty && notes.isEmpty {
                    Text("Nothing yet")
                        .font(.system(size: 14))
                        .foregroundStyle(FlowTheme.textSecondary)
                        .frame(maxWidth: .infinity, minHeight: 120, alignment: .center)
                } else {
                    VStack(spacing: 0) {
                        ForEach(transcripts) { transcript in
                            let status = copyFeedback.status(for: transcript.id)
                            RecentRow(
                                title: transcript.text,
                                detail: [status.title(transcript.copyActionTitle), transcript.deliveryNotice?.title,
                                         transcript.createdAt.formatted(.dateTime.month(.abbreviated).day().hour().minute())]
                                    .compactMap { $0 }.joined(separator: " · "),
                                systemImage: status.symbol
                            ) {
                                onCopy(transcript)
                            }
                            if transcript.id != transcripts.last?.id || !notes.isEmpty {
                                Divider()
                            }
                        }

                        ForEach(notes) { note in
                            RecentRow(
                                title: note.displayTitle,
                                detail: note.updatedAt.formatted(.dateTime.month(.abbreviated).day().hour().minute()),
                                systemImage: "doc.text"
                            ) {
                                onOpenMeetings()
                            }
                            if note.id != notes.last?.id {
                                Divider()
                            }
                        }
                    }
                }
            }
        }
    }
}

private struct MainPanel<Content: View>: View {
    let content: Content

    init(@ViewBuilder content: () -> Content) {
        self.content = content()
    }

    var body: some View {
        content
            .padding(18)
            .frame(maxWidth: .infinity, alignment: .topLeading)
            .background(FlowTheme.elevated, in: RoundedRectangle(cornerRadius: 8, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: 8, style: .continuous)
                    .stroke(FlowTheme.border, lineWidth: 1)
            )
    }
}

private struct PanelTitle: View {
    let title: String
    let systemImage: String

    var body: some View {
        Label(title, systemImage: systemImage)
            .font(.system(size: 13, weight: .semibold))
            .foregroundStyle(FlowTheme.textSecondary)
    }
}

private struct MetricRow: View {
    let title: String
    let value: String

    var body: some View {
        HStack {
            Text(title)
                .foregroundStyle(FlowTheme.textSecondary)
            Spacer()
            Text(value)
                .foregroundStyle(FlowTheme.textPrimary)
                .lineLimit(1)
        }
        .font(.system(size: 13))
    }
}

private struct RecentRow: View {
    let title: String
    let detail: String
    let systemImage: String
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            HStack(spacing: 12) {
                Image(systemName: systemImage)
                    .foregroundStyle(FlowTheme.textTertiary)
                    .frame(width: 18)

                VStack(alignment: .leading, spacing: 3) {
                    Text(title)
                        .font(.system(size: 13, weight: .medium))
                        .foregroundStyle(FlowTheme.textPrimary)
                        .lineLimit(1)

                    Text(detail)
                        .font(.system(size: 11))
                        .foregroundStyle(FlowTheme.textSecondary)
                }

                Spacer()
            }
            .padding(.vertical, 10)
        }
        .buttonStyle(.cadencePlain)
    }
}

#if DEBUG
extension MainWindowView {
    enum ReviewDestination { case home, notes, history, historyDetail, ask }

    static func review(_ destination: ReviewDestination, model: AppModel) -> Self {
        precondition(ScribeLaunchFixtures.offscreenReview)
        var view = Self(appModel: model)
        switch destination {
        case .home: break
        case .notes:
            view._selection = State(initialValue: .meetings)
            view._activeSidebarItem = State(initialValue: .allNotes)
        case .history, .historyDetail:
            let selected = destination == .historyDetail ? model.transcriptHistory.first?.id : nil
            view._selection = State(initialValue: selected.map(MainWindowDestination.speechToTextItem) ?? .speechToText)
            view._activeSidebarItem = State(initialValue: .speechToText)
        case .ask:
            view._selection = State(initialValue: .ask)
            view._activeSidebarItem = State(initialValue: .ask)
        }
        return view
    }
}
#endif
