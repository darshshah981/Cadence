import SwiftUI

struct FlowSectionHeader: View {
    let title: String

    var body: some View {
        Text(title.uppercased())
            .font(.system(size: 10, weight: .semibold))
            .kerning(0.7)
            .foregroundStyle(FlowTheme.textSecondary)
            .padding(.bottom, 8)
    }
}

struct FlowToggleStyle: ToggleStyle {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    func makeBody(configuration: Configuration) -> some View {
        Button {
            withAnimation(FlowMotion.enabled(FlowMotion.control, reduceMotion: reduceMotion)) {
                configuration.isOn.toggle()
            }
        } label: {
            ZStack(alignment: .leading) {
                RoundedRectangle(cornerRadius: 8, style: .continuous)
                    .fill(configuration.isOn ? FlowTheme.accent : FlowTheme.border)

                HStack {
                    Circle()
                        .fill(Color.white)
                        .frame(width: 12, height: 12)
                        .offset(x: configuration.isOn ? 12 : 0)
                    Spacer(minLength: 0)
                }
                .padding(3)
            }
            .frame(width: 30, height: 18)
        }
        .buttonStyle(.plain)
        .animation(FlowMotion.enabled(FlowMotion.control, reduceMotion: reduceMotion), value: configuration.isOn)
    }
}

/// Keep the active take reachable even when the editor scrolls offscreen.
struct EndingCaptureControls: View {
    @ObservedObject var appModel: AppModel

    var body: some View {
        if let id = appModel.endingCaptureID {
            HStack(spacing: 10) {
                if appModel.isRecordingEnding {
                    Label("Recording ending", systemImage: "mic.fill")
                        .foregroundStyle(FlowTheme.error)
                    Button("Stop") { appModel.stopEndingCapture(id: id) }
                        .accessibilityLabel("Stop and review recorded ending")
                        .accessibilityIdentifier("interrupted-stop-ending")
                } else {
                    Text("Starting microphone…")
                }
                Button("Cancel") { appModel.cancelEndingCapture(id: id) }
                    .accessibilityLabel("Cancel ending recording")
                    .accessibilityIdentifier("interrupted-cancel-ending")
            }
            .font(.callout)
            .padding(10)
            .frame(maxWidth: .infinity)
            .background(FlowTheme.elevated)
            .id(id)
        }
    }
}

struct MenuContentView: View {
    @ObservedObject var appModel: AppModel
    @State private var expandedTranscriptIDs = Set<UUID>()
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        VStack(spacing: 0) {
            MenuHeaderView(title: headerTitle, status: headerStatus) {
                NSApp.terminate(nil)
            }
            .padding(.horizontal, 16)
            .padding(.top, 14)
            .padding(.bottom, 12)

            EndingCaptureControls(appModel: appModel)

            if let sessionID = appModel.cancellableDictationID {
                Button("Cancel dictation", role: .destructive) {
                    appModel.cancelDictation(sessionID: sessionID)
                }
                .padding(.bottom, 10)
            }

            if let statusModel {
                StatusPillView(model: statusModel)
                    .padding(.horizontal, 16)
                    .padding(.bottom, 10)
                    .transition(.opacity.combined(with: .move(edge: .top)))
            }

            contentArea
                .frame(maxWidth: .infinity, maxHeight: .infinity)

            if appModel.menuScreen == .home && appModel.showsShortcutDock {
                HomeShortcutDockView(appModel: appModel) {
                    appModel.showSettingsScreen()
                } onHide: {
                    appModel.setShowsShortcutDock(false)
                }
                .padding(.horizontal, 16)
                .padding(.top, 8)
                .padding(.bottom, 2)
                .transition(.opacity.combined(with: .move(edge: .bottom)))
            }

            MenuTabBar(selection: $appModel.menuScreen)
                .padding(.horizontal, 12)
                .padding(.vertical, 12)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(FlowTheme.background)
        .cadenceFocusAppearance()
        .animation(FlowMotion.enabled(FlowMotion.quick, reduceMotion: reduceMotion), value: statusModel?.text)
        .animation(FlowMotion.enabled(FlowMotion.section, reduceMotion: reduceMotion), value: appModel.showsShortcutDock)
        .animation(FlowMotion.enabled(FlowMotion.page, reduceMotion: reduceMotion), value: appModel.menuScreen)
        .task {
            await appModel.refreshPermissions()
        }
    }

    private var headerTitle: String {
        switch appModel.menuScreen {
        case .home:
            return "Cadence"
        case .settings:
            return "Settings"
        }
    }

    private var contentArea: some View {
        ScrollView(showsIndicators: false) {
            VStack(alignment: .leading, spacing: 16) {
                currentScreenView
                    .id(appModel.menuScreen)
                    .transition(reduceMotion ? .opacity : screenTransition)
            }
            .padding(.horizontal, 16)
            .padding(.bottom, 6)
            .padding(.top, 0)
        }
    }

    @ViewBuilder
    private var currentScreenView: some View {
        switch appModel.menuScreen {
        case .home:
            HomeDashboardView(
                appModel: appModel,
                transcriptHistory: appModel.transcriptHistory,
                copyFeedback: appModel.transcriptCopyFeedback,
                shortcutHint: primaryShortcutHint,
                expandedTranscriptIDs: $expandedTranscriptIDs,
                onCopy: { _ = appModel.copyTranscript($0) },
                onOpenPermissionsWizard: appModel.showPermissionSetup,
                onOpenSettings: appModel.showSettingsScreen
            )
        case .settings:
            SettingsView(appModel: appModel)
        }
    }

    private var screenTransition: AnyTransition {
        switch appModel.menuScreen {
        case .home:
            return .asymmetric(
                insertion: .move(edge: .leading).combined(with: .opacity),
                removal: .move(edge: .trailing).combined(with: .opacity)
            )
        case .settings:
            return .asymmetric(
                insertion: .move(edge: .trailing).combined(with: .opacity),
                removal: .move(edge: .leading).combined(with: .opacity)
            )
        }
    }

    private var primaryShortcutHint: String {
        let activeShortcuts = [
            appModel.holdToTalkBinding.isEnabled ? appModel.holdToTalkBinding.shortcut.symbolDisplayName : nil,
            appModel.tapToStartStopBinding.isEnabled ? appModel.tapToStartStopBinding.shortcut.symbolDisplayName : nil
        ]
        .compactMap { $0 }

        if !activeShortcuts.isEmpty {
            return activeShortcuts.joined(separator: " or ")
        }
        return "⌃ ⌥"
    }

    private var headerStatus: MenuHeaderStatus {
        if let activity = appModel.recordingActivity {
            return MenuHeaderStatus(text: activity, color: FlowTheme.accent)
        }
        if appModel.endingCaptureID != nil {
            return MenuHeaderStatus(text: "Starting microphone", color: FlowTheme.teal)
        }
        if appModel.startingDictationID != nil {
            return MenuHeaderStatus(text: "Starting dictation", color: FlowTheme.teal)
        }

        if appModel.userFacingErrorMessage != nil {
            return MenuHeaderStatus(text: "Needs attention", color: FlowTheme.error)
        }

        if let session = appModel.meetingCaptureSession {
            switch session.phase {
            case .starting:
                return MenuHeaderStatus(text: "Starting meeting", color: FlowTheme.teal)
            case .recording:
                return MenuHeaderStatus(text: "Meeting recording", color: FlowTheme.accent)
            case .finalizing:
                return MenuHeaderStatus(text: "Transcribing", color: FlowTheme.teal)
            }
        }

        if appModel.pausedMeeting != nil, appModel.state == .idle {
            return MenuHeaderStatus(text: "Meeting paused", color: FlowTheme.teal)
        }

        if !appModel.permissions.allRequiredGranted {
            return MenuHeaderStatus(text: "Setup needed", color: FlowTheme.accent)
        }

        switch appModel.state {
        case .idle:
            return MenuHeaderStatus(text: "Ready", color: FlowTheme.success)
        case .listening:
            return MenuHeaderStatus(text: "Recording", color: FlowTheme.accent)
        case .finalizing, .inserting:
            return MenuHeaderStatus(text: "Working", color: FlowTheme.teal)
        case .error:
            return MenuHeaderStatus(text: "Needs attention", color: FlowTheme.error)
        }
    }

    private var statusModel: StatusPillModel? {
        if let message = appModel.userFacingErrorMessage {
            return StatusPillModel(
                kind: .error,
                text: message
            )
        }

        if let session = appModel.meetingCaptureSession {
            switch session.phase {
            case .starting:
                return StatusPillModel(kind: .transcribing, text: "Starting meeting capture")
            case .recording:
                return StatusPillModel(kind: .recording, text: "Recording to \(session.noteTitle)")
            case .finalizing:
                return StatusPillModel(kind: .transcribing, text: "Transcribing \(session.noteTitle)")
            }
        }

        switch appModel.state {
        case .idle:
            return nil
        case .listening:
            return StatusPillModel(kind: .recording, text: "Recording…")
        case .finalizing, .inserting:
            return StatusPillModel(kind: .transcribing, text: "Transcribing")
        case .error(let message):
            return StatusPillModel(kind: .error, text: AppModel.humanizedErrorMessage(message))
        }
    }
}

private struct MenuHeaderStatus {
    let text: String
    let color: Color
}

private struct MenuHeaderView: View {
    let title: String
    let status: MenuHeaderStatus
    let onQuit: () -> Void

    var body: some View {
        HStack(spacing: 12) {
            CadenceMarkView(size: 28)

            VStack(alignment: .leading, spacing: 4) {
                Text(title)
                    .font(.system(size: 17, weight: .semibold))
                    .foregroundStyle(FlowTheme.textPrimary)

                HStack(spacing: 6) {
                    Circle()
                        .fill(status.color.opacity(0.92))
                        .frame(width: 6, height: 6)

                    Text(status.text)
                        .font(.system(size: 11, weight: .medium))
                        .foregroundStyle(status.color)
                }
            }

            Spacer()

            Button(action: onQuit) {
                Image(systemName: "power")
                    .font(.system(size: 15, weight: .medium))
                    .foregroundStyle(FlowTheme.textTertiary)
                    .frame(width: 28, height: 28)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
        }
    }
}

private struct CadenceMarkView: View {
    let size: CGFloat
    private let appIcon = NSApp.applicationIconImage

    var body: some View {
        Group {
            if let appIcon {
                Image(nsImage: appIcon)
                    .resizable()
                    .interpolation(.high)
                    .scaledToFill()
            } else {
                ZStack {
                    RoundedRectangle(cornerRadius: size * 0.24, style: .continuous)
                        .fill(FlowTheme.accent)

                    Text("C")
                        .font(.system(size: size * 0.56, weight: .bold, design: .rounded))
                        .foregroundStyle(Color.white)
                }
            }
        }
        .frame(width: size, height: size)
        .clipShape(RoundedRectangle(cornerRadius: size * 0.24, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: size * 0.24, style: .continuous)
                .stroke(FlowTheme.border.opacity(0.65), lineWidth: 1)
        )
    }
}

private struct StatusPillModel {
    enum Kind {
        case recording
        case transcribing
        case error
    }

    let kind: Kind
    let text: String
}

private struct StatusPillView: View {
    let model: StatusPillModel

    var body: some View {
        HStack(spacing: 6) {
            switch model.kind {
            case .recording:
                Circle()
                    .fill(FlowTheme.error)
                    .frame(width: 6, height: 6)
                    .scaleEffect(0.9)
                    .opacity(0.8)
            case .transcribing:
                ProgressView()
                    .controlSize(.small)
                    .tint(FlowTheme.textSecondary)
                    .scaleEffect(0.7)
            case .error:
                Image(systemName: HUDContentSizing.feedback(for: model.text).symbol)
                    .font(.system(size: 11, weight: .medium))
                    .foregroundStyle(FlowTheme.textSecondary)
                    .accessibilityHidden(true)
            }

            Text(model.text)
                .font(.system(size: 12, weight: .medium))
                .foregroundStyle(model.kind == .error ? FlowTheme.error : FlowTheme.textPrimary)
                .lineLimit(1)
                .truncationMode(.tail)
        }
        .padding(.vertical, 8)
        .padding(.horizontal, 10)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(backgroundColor, in: Capsule(style: .continuous))
        .overlay(Capsule(style: .continuous).stroke(borderColor, lineWidth: 1))
    }

    private var backgroundColor: Color {
        switch model.kind {
        case .recording:
            return FlowTheme.accentSubtle
        case .transcribing:
            return FlowTheme.subtle
        case .error:
            return FlowTheme.errorSubtle
        }
    }

    private var borderColor: Color {
        switch model.kind {
        case .recording:
            return FlowTheme.accentBorder
        case .transcribing:
            return FlowTheme.border
        case .error:
            return FlowTheme.error
        }
    }
}

private struct TranscriptListView: View {
    let transcriptHistory: [TranscriptHistoryItem]
    let copyFeedback: TranscriptCopyFeedback
    let shortcutHint: String
    let needsPermissions: Bool
    @Binding var expandedTranscriptIDs: Set<UUID>
    let onCopy: (TranscriptHistoryItem) -> Void
    let onOpenSettings: () -> Void
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        if transcriptHistory.isEmpty {
            EmptyTranscriptStateView(
                shortcutHint: shortcutHint,
                needsPermissions: needsPermissions,
                onOpenSettings: onOpenSettings
            )
            .frame(maxWidth: .infinity, minHeight: 280, alignment: .top)
        } else {
            LazyVStack(spacing: 0) {
                ForEach(transcriptHistory) { item in
                    TranscriptCardView(
                        item: item,
                        isExpanded: expandedTranscriptIDs.contains(item.id),
                        copyStatus: copyFeedback.status(for: item.id),
                        onToggleExpanded: {
                            withAnimation(FlowMotion.enabled(FlowMotion.section, reduceMotion: reduceMotion)) {
                                if expandedTranscriptIDs.contains(item.id) {
                                    expandedTranscriptIDs.remove(item.id)
                                } else {
                                    expandedTranscriptIDs.insert(item.id)
                                }
                            }
                        },
                        onCopy: {
                            onCopy(item)
                        }
                    )
                    if item.id != transcriptHistory.last?.id {
                        Divider()
                            .overlay(FlowTheme.border)
                    }
                }
            }
            .background(FlowTheme.elevated, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: 12, style: .continuous)
                    .stroke(FlowTheme.border, lineWidth: 1)
            )
        }
    }
}

private struct HomeDashboardView: View {
    @ObservedObject var appModel: AppModel
    let transcriptHistory: [TranscriptHistoryItem]
    let copyFeedback: TranscriptCopyFeedback
    let shortcutHint: String
    @Binding var expandedTranscriptIDs: Set<UUID>
    let onCopy: (TranscriptHistoryItem) -> Void
    let onOpenPermissionsWizard: () -> Void
    let onOpenSettings: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            if !appModel.permissions.allRequiredGranted {
                attentionCard
            }
            if appModel.featureFlags.granolaEnabled {
                meetingSection
            }
            transcriptSection
        }
    }

    private var attentionCard: some View {
        HomeCard {
            HStack(alignment: .top, spacing: 10) {
                Image(systemName: "hand.raised.fill")
                    .font(.system(size: 14, weight: .semibold))
                    .foregroundStyle(FlowTheme.accent)
                    .frame(width: 22, height: 22)

                VStack(alignment: .leading, spacing: 4) {
                    Text("Finish setup")
                        .font(.system(size: 13, weight: .semibold))
                        .foregroundStyle(FlowTheme.textPrimary)

                    Text(appModel.setupSummaryDetail)
                        .font(.system(size: 12))
                        .foregroundStyle(FlowTheme.textSecondary)
                        .fixedSize(horizontal: false, vertical: true)
                }

                Spacer()

                CadenceActionButton(title: "Open", role: .quiet) {
                    onOpenPermissionsWizard()
                }
                .font(.system(size: 12, weight: .semibold))
            }
        }
    }

    private var meetingSection: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(alignment: .firstTextBaseline) {
                Text("Meeting notes")
                    .font(.system(size: 18, weight: .semibold))
                    .foregroundStyle(FlowTheme.textPrimary)

                Spacer()

                Button {
                    appModel.showMeetingNotesWindow()
                } label: {
                    Image(systemName: "rectangle.stack")
                        .font(.system(size: 12, weight: .semibold))
                        .foregroundStyle(FlowTheme.textSecondary)
                        .frame(width: 26, height: 26)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .help("Open meeting history")
                .accessibilityLabel("Open meeting history")
            }

            if let id = appModel.stoppableMeetingRecordingID, appModel.systemAudioCaptureState == .capturing {
                Button("Pause meeting recording") { appModel.pauseMeetingCapture(recordingID: id) }
                    .accessibilityHint("Stops capture and saves this segment before you can resume.")
            } else if let pause = appModel.pausedMeeting, !appModel.systemAudioCaptureState.isCaptureBusy {
                VStack(alignment: .leading, spacing: 8) {
                    Label("Meeting paused · " + pause.source.displayName, systemImage: "pause.circle")
                        .fixedSize(horizontal: false, vertical: true)
                    Button("Resume recording") { appModel.resumeMeetingCapture(pause) }
                        .disabled(appModel.isFinishingMeetingSegment || appModel.unsavedMeetingNoteIDs.contains(pause.noteID))
                        .accessibilityHint("Starts a new segment on the same note and audio source.")
                    Button("Finish paused meeting") { appModel.finishPausedMeeting(pause) }
                        .accessibilityHint("Keeps saved segments and ends the pause.")
                }
                .accessibilityElement(children: .contain)
            }

            HomeCard {
                VStack(alignment: .leading, spacing: 12) {
                    Button {
                        appModel.createMeetingNote()
                    } label: {
                        HStack(spacing: 10) {
                            Image(systemName: "square.and.pencil")
                                .font(.system(size: 14, weight: .semibold))
                                .foregroundStyle(Color.white)
                                .frame(width: 28, height: 28)
                                .background(FlowTheme.accent, in: RoundedRectangle(cornerRadius: 8, style: .continuous))

                            VStack(alignment: .leading, spacing: 2) {
                                Text("New Meeting Note")
                                    .font(.system(size: 13, weight: .semibold))
                                    .foregroundStyle(FlowTheme.textPrimary)

                                Text("Open a clean notes window and start typing.")
                                    .font(.system(size: 12))
                                    .foregroundStyle(FlowTheme.textSecondary)
                            }

                            Spacer()

                            Image(systemName: "arrow.up.forward")
                                .font(.system(size: 11, weight: .semibold))
                                .foregroundStyle(FlowTheme.textTertiary)
                        }
                    }
                    .buttonStyle(.plain)

                    if !appModel.meetingNotes.isEmpty {
                        Divider()
                            .overlay(FlowTheme.border)

                        VStack(spacing: 0) {
                            ForEach(Array(appModel.meetingNotes.prefix(3))) { note in
                                Button {
                                    appModel.openMeetingNote(id: note.id)
                                } label: {
                                    MeetingPreviewRow(note: note)
                                }
                                .buttonStyle(.plain)

                                if note.id != appModel.meetingNotes.prefix(3).last?.id {
                                    Divider()
                                        .overlay(FlowTheme.border.opacity(0.7))
                                }
                            }
                        }
                    }
                }
            }
        }
    }

    private var transcriptSection: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(alignment: .firstTextBaseline) {
                Text("Recent transcripts")
                    .font(.system(size: 18, weight: .semibold))
                    .foregroundStyle(FlowTheme.textPrimary)

                Spacer()

                if !transcriptHistory.isEmpty {
                    Text("\(transcriptHistory.count)")
                        .font(.system(size: 12, weight: .semibold))
                        .foregroundStyle(FlowTheme.textTertiary)
                }
            }

            if !appModel.savesTranscriptHistory || appModel.temporaryTranscriptID != nil {
                TemporaryTranscriptControls(appModel: appModel)
            }
            if !transcriptHistory.isEmpty || (appModel.savesTranscriptHistory && appModel.temporaryTranscriptID == nil)
                || !appModel.permissions.allRequiredGranted {
                DictationOriginalReview(appModel: appModel)

                TranscriptListView(
                    transcriptHistory: transcriptHistory,
                    copyFeedback: copyFeedback,
                    shortcutHint: shortcutHint,
                    needsPermissions: !appModel.permissions.allRequiredGranted,
                    expandedTranscriptIDs: $expandedTranscriptIDs,
                    onCopy: onCopy,
                    onOpenSettings: appModel.permissions.allRequiredGranted ? onOpenSettings : onOpenPermissionsWizard
                )
            }
        }
    }

}

private struct MeetingPreviewRow: View {
    let note: MeetingNote

    var body: some View {
        HStack(alignment: .top, spacing: 10) {
            Image(systemName: "doc.text")
                .font(.system(size: 12, weight: .medium))
                .foregroundStyle(FlowTheme.textSecondary)
                .frame(width: 24, height: 24)
                .background(FlowTheme.subtle, in: RoundedRectangle(cornerRadius: 7, style: .continuous))

            VStack(alignment: .leading, spacing: 3) {
                Text(note.displayTitle)
                    .font(.system(size: 12.5, weight: .semibold))
                    .foregroundStyle(FlowTheme.textPrimary)
                    .lineLimit(1)

                Text(note.previewText)
                    .font(.system(size: 11.5))
                    .foregroundStyle(FlowTheme.textSecondary)
                    .lineLimit(1)
            }

            Spacer(minLength: 8)

            Text(note.updatedAt.formatted(.dateTime.hour().minute()))
                .font(.system(size: 10.5, weight: .medium))
                .foregroundStyle(FlowTheme.textTertiary)
        }
        .padding(.vertical, 8)
        .contentShape(Rectangle())
    }
}

private struct HomeShortcutDockView: View {
    @ObservedObject var appModel: AppModel
    let onOpenSettings: () -> Void
    let onHide: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 8) {
                Text(commandStatusTitle)
                    .font(.system(size: 10, weight: .semibold))
                    .foregroundStyle(commandStatusColor)
                    .textCase(.uppercase)

                Spacer(minLength: 8)

                Button(action: onOpenSettings) {
                    Image(systemName: "slider.horizontal.3")
                        .font(.system(size: 10, weight: .semibold))
                        .foregroundStyle(FlowTheme.textTertiary)
                        .frame(width: 20, height: 20)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)

                Button(action: onHide) {
                    Image(systemName: "xmark")
                        .font(.system(size: 9, weight: .semibold))
                        .foregroundStyle(FlowTheme.textTertiary)
                        .frame(width: 20, height: 20)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
            }

            if commandHintTokens.isEmpty {
                Text(commandHint)
                    .font(.system(size: 12))
                    .foregroundStyle(FlowTheme.textSecondary)
                    .fixedSize(horizontal: false, vertical: true)
            } else {
                HStack(spacing: 6) {
                    ForEach(commandHintTokens) { token in
                        ShortcutChip(token: token)
                    }
                }
            }
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 8)
        .background(backgroundColor, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .stroke(borderColor, lineWidth: 1)
        )
    }

    private var commandStatusTitle: String {
        if appModel.hotkeyConflictMessage != nil {
            return "Shortcut conflict"
        }

        guard appModel.holdToTalkBinding.isEnabled || appModel.tapToStartStopBinding.isEnabled else {
            return "Shortcuts"
        }

        return appModel.permissions.allRequiredGranted ? "Shortcuts" : "Setup needed"
    }

    private var commandHint: String {
        if appModel.hotkeyConflictMessage != nil {
            return "Choose different shortcuts in Settings"
        }

        let hold = appModel.holdToTalkBinding.isEnabled ? "Hold \(appModel.holdToTalkBinding.shortcut.symbolDisplayName)" : nil
        let tap = appModel.tapToStartStopBinding.isEnabled ? "Press \(appModel.tapToStartStopBinding.shortcut.symbolDisplayName)" : nil
        let hints = [hold, tap].compactMap { $0 }

        if hints.isEmpty {
            return "Enable a shortcut in Settings"
        }

        return hints.joined(separator: "  ")
    }

    private var commandHintTokens: [ShortcutHintToken] {
        guard appModel.hotkeyConflictMessage == nil else { return [] }

        return [
            appModel.holdToTalkBinding.isEnabled
                ? ShortcutHintToken(label: "Hold", value: appModel.holdToTalkBinding.shortcut.symbolDisplayName)
                : nil,
            appModel.tapToStartStopBinding.isEnabled
                ? ShortcutHintToken(label: "Press", value: appModel.tapToStartStopBinding.shortcut.symbolDisplayName)
                : nil
        ]
        .compactMap { $0 }
    }

    private var commandStatusColor: Color {
        if appModel.hotkeyConflictMessage != nil {
            return FlowTheme.error
        }
        if !appModel.permissions.allRequiredGranted {
            return FlowTheme.accent
        }
        return FlowTheme.textTertiary
    }

    private var backgroundColor: Color {
        if appModel.hotkeyConflictMessage != nil {
            return FlowTheme.errorSubtle
        }
        if !appModel.permissions.allRequiredGranted {
            return FlowTheme.elevated
        }
        return FlowTheme.subtle
    }

    private var borderColor: Color {
        if appModel.hotkeyConflictMessage != nil {
            return FlowTheme.error.opacity(0.6)
        }
        if !appModel.permissions.allRequiredGranted {
            return FlowTheme.border
        }
        return FlowTheme.border.opacity(0.75)
    }
}

private struct ShortcutHintToken: Identifiable {
    let label: String
    let value: String

    var id: String { "\(label)-\(value)" }
}

private struct ShortcutChip: View {
    let token: ShortcutHintToken

    var body: some View {
        HStack(spacing: 6) {
            Text(token.label)
                .font(.system(size: 9, weight: .semibold))
                .foregroundStyle(FlowTheme.textTertiary)
                .textCase(.uppercase)

            Text(token.value)
                .font(.system(size: 11, weight: .medium))
                .foregroundStyle(FlowTheme.textSecondary)
                .lineLimit(1)
                .minimumScaleFactor(0.84)
        }
        .padding(.horizontal, 7)
        .padding(.vertical, 5)
        .background(FlowTheme.elevated.opacity(0.6), in: Capsule(style: .continuous))
        .overlay(
            Capsule(style: .continuous)
                .stroke(FlowTheme.border.opacity(0.55), lineWidth: 1)
        )
    }
}

private struct HomeCard<Content: View>: View {
    let content: Content

    init(@ViewBuilder content: () -> Content) {
        self.content = content()
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            content
        }
        .padding(12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(FlowTheme.elevated, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 14, style: .continuous)
                .stroke(FlowTheme.border, lineWidth: 1)
        )
    }
}

private struct EmptyTranscriptStateView: View {
    let shortcutHint: String
    let needsPermissions: Bool
    let onOpenSettings: () -> Void

    var body: some View {
        VStack(spacing: 14) {
            Image(systemName: "waveform.and.mic")
                .font(.system(size: 28, weight: .regular))
                .foregroundStyle(FlowTheme.textTertiary)

            Text(needsPermissions ? "Set up Cadence" : "No transcripts yet")
                .font(.system(size: 20, weight: .semibold))
                .kerning(-0.2)
                .foregroundStyle(FlowTheme.textPrimary)

            Text(
                needsPermissions
                    ? "Finish setup, choose a shortcut, and your first dictation will show up here."
                    : "Your recent dictations show up here. Use \(shortcutHint) and start speaking."
            )
            .font(.system(size: 13))
            .foregroundStyle(FlowTheme.textSecondary)
            .multilineTextAlignment(.center)
            .fixedSize(horizontal: false, vertical: true)

            CadenceActionButton(title: needsPermissions ? "Complete Setup" : "How to use", role: .secondary) {
                onOpenSettings()
            }
        }
        .padding(20)
        .frame(maxWidth: .infinity)
        .background(FlowTheme.elevated, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .stroke(FlowTheme.border, lineWidth: 1)
        )
    }
}

private struct TranscriptCardView: View {
    let item: TranscriptHistoryItem
    let isExpanded: Bool
    let copyStatus: TranscriptCopyFeedback.Status
    let onToggleExpanded: () -> Void
    let onCopy: () -> Void
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        HStack(alignment: .top, spacing: 10) {
            Image(systemName: "doc.text")
                .font(.system(size: 14, weight: .medium))
                .foregroundStyle(FlowTheme.textSecondary)
                .frame(width: 30, height: 30)
                .background(FlowTheme.subtle, in: RoundedRectangle(cornerRadius: 8, style: .continuous))

            VStack(alignment: .leading, spacing: 6) {
                if item.isComposeResult {
                    CadenceComposeLabel()
                }
                if let notice = item.deliveryNotice { DictationDeliveryLabel(notice: notice) }

                Button(action: onToggleExpanded) {
                    VStack(alignment: .leading, spacing: 10) {
                        Text(item.text)
                            .font(.system(size: 13.5))
                            .foregroundStyle(FlowTheme.textPrimary)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .lineLimit(isExpanded ? nil : 2)
                            .multilineTextAlignment(.leading)

                        if isExpanded, let originalText = item.composeOriginalText {
                            Divider()
                                .overlay(FlowTheme.border)
                            VStack(alignment: .leading, spacing: 5) {
                                Text("Original dictation")
                                    .font(.system(size: 10.5, weight: .semibold))
                                    .foregroundStyle(FlowTheme.textSecondary)
                                Text(originalText)
                                    .font(.system(size: 12.5))
                                    .foregroundStyle(FlowTheme.textSecondary)
                                    .frame(maxWidth: .infinity, alignment: .leading)
                                    .multilineTextAlignment(.leading)
                            }
                        }
                    }
                }
                .buttonStyle(.plain)

                Text(isExpanded ? "\(item.text.count) characters • \(wordCount) words" : item.createdAt.formatted(.dateTime.hour().minute()))
                    .font(.system(size: 11, weight: .medium))
                    .foregroundStyle(FlowTheme.textTertiary)
                    .contentTransition(.opacity)
            }

            Button(action: onCopy) {
                Image(systemName: copyStatus.symbol)
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundStyle(copyStatus == .failed ? FlowTheme.error : (copyStatus == .copied ? FlowTheme.accent : FlowTheme.textSecondary))
                    .frame(width: 26, height: 26)
                    .scaleEffect(copyStatus == .copied ? 1.08 : 1)
                    .contentShape(Rectangle())
            }
            .accessibilityLabel(copyStatus.title(item.copyActionTitle))
            .help(copyStatus.title(item.copyActionTitle))
            .buttonStyle(.plain)
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .contentShape(Rectangle())
        .animation(FlowMotion.enabled(FlowMotion.section, reduceMotion: reduceMotion), value: isExpanded)
        .animation(FlowMotion.enabled(FlowMotion.control, reduceMotion: reduceMotion), value: copyStatus)
    }

    private var wordCount: Int {
        item.text.split(whereSeparator: \.isWhitespace).count
    }
}

private struct MenuTabBar: View {
    @Binding var selection: MenuScreen
    @Namespace private var selectionNamespace
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        HStack(spacing: 6) {
            MenuTabButton(
                title: "Transcripts",
                symbolName: "text.bubble",
                isSelected: selection == .home,
                namespace: selectionNamespace
            ) {
                select(.home)
            }

            MenuTabButton(
                title: "Settings",
                symbolName: "slider.horizontal.3",
                isSelected: selection == .settings,
                namespace: selectionNamespace
            ) {
                select(.settings)
            }
        }
        .padding(4)
        .background(FlowTheme.subtle, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 10, style: .continuous)
                .stroke(FlowTheme.border, lineWidth: 1)
        )
        .animation(FlowMotion.enabled(FlowMotion.control, reduceMotion: reduceMotion), value: selection)
    }

    private func select(_ screen: MenuScreen) {
        guard selection != screen else { return }
        withAnimation(FlowMotion.enabled(FlowMotion.control, reduceMotion: reduceMotion)) {
            selection = screen
        }
    }
}

private struct MenuTabButton: View {
    let title: String
    let symbolName: String
    let isSelected: Bool
    let namespace: Namespace.ID
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            HStack(spacing: 6) {
                Image(systemName: symbolName)
                    .font(.system(size: 11, weight: .medium))
                Text(title)
                    .font(.system(size: 12, weight: .medium))
            }
            .foregroundStyle(isSelected ? FlowTheme.textPrimary : FlowTheme.textSecondary)
            .frame(maxWidth: .infinity)
            .frame(height: 30)
            .background {
                if isSelected {
                    RoundedRectangle(cornerRadius: 8, style: .continuous)
                        .fill(FlowTheme.elevated)
                        .matchedGeometryEffect(id: "selected-tab", in: namespace)
                }
            }
            .overlay {
                RoundedRectangle(cornerRadius: 8, style: .continuous)
                    .stroke(isSelected ? FlowTheme.border : Color.clear, lineWidth: 1)
            }
            .contentShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
        }
        .buttonStyle(.plain)
    }
}

/// Replacing the latest item must also collapse any previously open disclosure.
struct DictationOriginalReview: View {
    @ObservedObject var appModel: AppModel

    var body: some View {
        if let id = appModel.originalDictationID {
            OriginalWordsDisclosure(appModel: appModel, itemID: id)
                .id(id)
        }
    }
}

private struct OriginalWordsDisclosure: View {
    @ObservedObject var appModel: AppModel
    let itemID: UUID
    @State private var expanded = false
    @State private var feedback: String?
    @State private var choosing = false
    @State private var selected: Set<Int> = []

    var body: some View {
        DisclosureGroup(isExpanded: $expanded) {
            if expanded, let words = appModel.originalWords(for: itemID) {
                VStack(alignment: .leading, spacing: 8) {
                    if choosing, let comparison = appModel.dictationComparison(for: itemID) {
                        recovery(comparison)
                    } else {
                        Text("Before formatting and shortcuts. Available for two minutes after dictation.")
                            .font(.caption)
                            .foregroundStyle(FlowTheme.textSecondary)
                        ScrollView {
                            Text(verbatim: words)
                                .frame(maxWidth: .infinity, alignment: .leading)
                                .fixedSize(horizontal: false, vertical: true)
                        }
                        .frame(maxHeight: 136)
                        Button("Choose changes to undo") {
                            appModel.prepareDictationComparison(for: itemID)
                            selected.removeAll()
                            feedback = nil
                            choosing = true
                        }
                        .accessibilityIdentifier("dictation-compare-original")
                    }
                    HStack {
                        Button("Copy original") {
                            feedback = appModel.copyOriginalWords(for: itemID) ? "Original copied" : "Couldn’t copy original"
                        }
                        .accessibilityIdentifier("dictation-copy-original")
                        Button("Forget") { appModel.forgetOriginalWords(for: itemID) }
                            .accessibilityLabel("Forget original words")
                    }
                    if let feedback { Text(feedback).font(.caption) }
                }
                .padding(.top, 6)
            }
        } label: {
            Text("Original words from last dictation")
                .font(.system(size: 12, weight: .medium))
        }
        .padding(10)
        .background(FlowTheme.elevated, in: RoundedRectangle(cornerRadius: 8))
    }

    @ViewBuilder
    private func recovery(_ comparison: ScribeDraftComparison) -> some View {
        Button("Back to original words") {
            choosing = false
            feedback = nil
            selected.removeAll()
        }
        if comparison.changes.isEmpty {
            Text("Too many changes to separate. You can still copy the original.")
                .font(.caption)
        } else {
            Text("Choose what to undo. Copy takes the full preview and leaves history and the editor unchanged.")
                .font(.caption)
                .foregroundStyle(FlowTheme.textSecondary)
                .fixedSize(horizontal: false, vertical: true)
            ScrollView {
                VStack(alignment: .leading, spacing: 8) {
                    DraftChangeChoices(comparison: comparison, selected: $selected, identifierPrefix: "dictation")
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            .frame(maxHeight: 124)
            .onChange(of: selected) { _, _ in feedback = nil }
            if let preview = comparison.restoring(selected),
               !preview.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                Text("Full preview").font(.caption.bold())
                ScrollView {
                    Text(verbatim: preview)
                        .fixedSize(horizontal: false, vertical: true)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
                .frame(maxHeight: 104)
                Button("Copy preview") {
                    feedback = appModel.copyRestoredDictation(for: itemID, selection: selected)
                        ? "Preview copied" : "Couldn’t copy preview"
                }
                .accessibilityIdentifier("dictation-copy-restored")
            } else if !selected.isEmpty {
                Text("Nothing left to copy. Deselect a change.").font(.caption)
            }
        }
    }
}
