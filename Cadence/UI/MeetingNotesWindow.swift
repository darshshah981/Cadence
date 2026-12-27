import AppKit
import SwiftUI

private func meetingAccessibilityIdentifierSuffix(_ rawValue: String) -> String {
    let allowedCharacters = CharacterSet.alphanumerics.union(CharacterSet(charactersIn: "-_"))
    let characters = rawValue.unicodeScalars.map { scalar -> Character in
        allowedCharacters.contains(scalar) ? Character(scalar) : "-"
    }
    let suffix = String(characters).trimmingCharacters(in: CharacterSet(charactersIn: "-"))
    return suffix.isEmpty ? "unknown" : suffix
}

@MainActor
final class MeetingNotesWindowController: NSWindowController {
    private var hostingController: NSHostingController<MeetingNotesView>?

    convenience init() {
        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 1120, height: 760),
            styleMask: [.titled, .closable, .miniaturizable, .resizable],
            backing: .buffered,
            defer: false
        )
        window.title = "Cadence"
        window.isReleasedWhenClosed = false
        window.minSize = NSSize(width: 920, height: 620)
        self.init(window: window)
    }

    func show(appModel: AppModel) {
        if hostingController == nil {
            let view = MeetingNotesView(appModel: appModel)
            let hostingController = NSHostingController(rootView: view)
            self.hostingController = hostingController
            window?.contentViewController = hostingController
        }

        NSApp.activate()
        showWindow(nil)
        window?.makeKeyAndOrderFront(nil)
    }
}

struct MeetingNotesView: View {
    @ObservedObject var appModel: AppModel
    var presentation: MeetingNotesPresentation = .standalone
    var onBack: (() -> Void)?
    @State private var searchText = ""

    private var displayedNotes: [MeetingNote] {
        appModel.filteredMeetingNotes(query: searchText)
    }

    private var selectedNote: MeetingNote? {
        appModel.selectedMeetingNote
    }

    var body: some View {
        Group {
            switch presentation {
            case .standalone:
                NavigationSplitView {
                    meetingList
                        .navigationSplitViewColumnWidth(min: 220, ideal: 260, max: 320)
                } detail: {
                    detailView
                }
            case .embedded:
                detailView
            }
        }
        .frame(minWidth: 720, minHeight: 500)
        .background(FlowTheme.background)
        .toolbar {
            if presentation == .standalone {
                ToolbarItem(placement: .primaryAction) {
                    Button {
                        appModel.createMeetingNote(openWindow: false)
                    } label: {
                        Label("New Meeting Note", systemImage: "square.and.pencil")
                    }
                    .accessibilityLabel("New meeting note")
                    .accessibilityIdentifier("meeting-notes-toolbar-new-note")
                }
            }
        }
    }

    #if DEBUG
    // The native split view composites its sidebar separately. Host that
    // same content directly for the private, never-ordered layout check.
    var reviewSidebar: some View {
        precondition(ScribeLaunchFixtures.offscreenReview)
        return meetingList
    }
    #endif

    private var meetingList: some View {
        VStack(spacing: 0) {
            GoogleCalendarConnectionCard(
                state: appModel.googleCalendarConnectionState,
                upcomingMeetings: appModel.upcomingCalendarMeetings,
                detectedMeeting: appModel.detectedCalendarMeeting,
                isConnecting: appModel.isConnectingGoogleCalendar,
                onCancelSignIn: appModel.cancelGoogleCalendarSignIn,
                onConnect: appModel.connectGoogleCalendar,
                onRefresh: appModel.refreshUpcomingCalendarMeetingsFromUI,
                onDisconnect: appModel.disconnectGoogleCalendar,
                onStartDetectedMeeting: appModel.startDetectedCalendarMeetingCapture
            )
            .padding(12)
            .accessibilityIdentifier("meeting-notes-calendar-card")

            List(displayedNotes, selection: meetingSelectionBinding) { note in
                MeetingNoteRow(note: note, captureSession: appModel.meetingCaptureSession,
                               isSelected: note.id == appModel.selectedMeetingNoteID)
                    .tag(note.id)
            }
            .listStyle(.sidebar)
            .searchable(text: $searchText, placement: .sidebar)
            .accessibilityIdentifier("meeting-notes-list")

            CadenceActionButton(title: "New Meeting Note", role: .primary, accessibilityIdentifier: "meeting-notes-new-note-button") {
                appModel.createMeetingNote(openWindow: false)
            }
            .controlSize(.large)
            .accessibilityLabel("New meeting note")
            .padding(12)
        }
    }

    @ViewBuilder
    private var detailView: some View {
        VStack(spacing: 0) {
            MeetingRecoveryControls(appModel: appModel)

            if appModel.isFinishingMeetingSegment {
                ProgressView("Finishing recording and transcript…").controlSize(.small).padding(10)
            } else if let pause = appModel.pausedMeeting, !appModel.systemAudioCaptureState.isCaptureBusy {
                VStack(alignment: .leading, spacing: 6) {
                    Label("Recording paused · " + pause.source.displayName, systemImage: "pause.circle")
                    Text("Resume starts a new segment in the original note. Finish keeps the saved audio.")
                        .font(.callout).fixedSize(horizontal: false, vertical: true)
                    if case .failed(let message) = appModel.systemAudioCaptureState {
                        Text(message).foregroundStyle(FlowTheme.error)
                    }
                    HStack {
                        if appModel.selectedMeetingNoteID == pause.noteID {
                            Button("Resume") { appModel.resumeMeetingCapture(pause) }
                                .disabled(appModel.unsavedMeetingNoteIDs.contains(pause.noteID))
                                .accessibilityIdentifier("meeting-resume")
                        } else {
                            Button("Go to paused note") { appModel.selectMeetingNote(id: pause.noteID) }
                        }
                        Button("Finish") { appModel.finishPausedMeeting(pause) }
                            .accessibilityIdentifier("meeting-finish-paused")
                    }
                }.frame(maxWidth: .infinity, alignment: .leading).padding(12)
            }
            if let selectedNote {
                let recordingID = appModel.stoppableMeetingRecordingID
                let source = appModel.meetingCaptureSource
                MeetingNoteEditor(
                    note: selectedNote, notesRevision: appModel.meetingNotesRevision,
                    currentNote: { appModel.selectedMeetingNote },
                    excerptPlayer: appModel.meetingExcerptPlayer,
                    permissions: appModel.permissions,
                    captureState: appModel.systemAudioCaptureState,
                    captureBlocked: appModel.isFinishingMeetingSegment || appModel.pausedMeeting != nil,
                    onPause: {
                        if let recordingID { appModel.pauseMeetingCapture(recordingID: recordingID) }
                    },
                    captureSource: appModel.meetingCaptureSource,
                    captureSession: appModel.meetingCaptureSession,
                    captureLevel: appModel.systemAudioCaptureLevel,
                    capturedFrameCount: appModel.systemAudioCapturedFrameCount,
                    captureClock: appModel.meetingCaptureClock,
                    onSelectCaptureSource: appModel.setMeetingCaptureSource,
                    title: Binding(
                        get: { selectedNote.title },
                        set: { appModel.updateMeetingNote(id: selectedNote.id, title: $0, userNotes: nil) }
                    ),
                    userNotes: Binding(
                        get: { selectedNote.userNotes },
                        set: { appModel.updateMeetingNote(id: selectedNote.id, title: nil, userNotes: $0) }
                    ),
                    reviewDeletion: appModel.reviewMeetingDeletion,
                    onDelete: appModel.deleteMeetingNote,
                    onToggleSystemAudioCapture: {
                        if let recordingID {
                            appModel.stopMeetingCapture(recordingID: recordingID)
                        } else if appModel.selectedMeetingNoteID == selectedNote.id,
                                  appModel.meetingCaptureSource == source {
                            appModel.startMeetingCaptureForSelectedMeeting()
                        }
                    },
                    onStopCapture: {
                        if let recordingID { appModel.stopMeetingCapture(recordingID: recordingID) }
                    },
                    onSelectActiveCaptureNote: {
                        appModel.selectActiveMeetingCaptureNote()
                    },
                    onRequestScreenRecording: {
                        appModel.requestMeetingCaptureSourcePermissions()
                    },
                    onGenerateSummary: {
                        guard appModel.selectedMeetingNote == selectedNote else { return }
                        appModel.generateSummaryForSelectedMeetingNote()
                    },
                    onRetryFinalTranscription: { recordingID in
                        guard appModel.selectedMeetingNote == selectedNote else { return }
                        appModel.retryFinalTranscriptionPass(noteID: selectedNote.id, recordingID: recordingID)
                    },
                    onResolveTranscript: appModel.resolveTranscriptReview,
                    onRenameSpeaker: { speakerID, displayName in
                        guard appModel.selectedMeetingNote == selectedNote else { return }
                        appModel.renameSpeaker(noteID: selectedNote.id, speakerID: speakerID, displayName: displayName)
                    },
                    onMergeSpeakers: { sourceID, targetID in
                        guard appModel.selectedMeetingNote == selectedNote else { return }
                        appModel.mergeSpeakers(noteID: selectedNote.id, sourceID: sourceID, targetID: targetID)
                    },
                    onSplitSpeaker: { sourceID, displayName, segmentIDs in
                        guard appModel.selectedMeetingNote == selectedNote else { return }
                        appModel.splitSpeaker(noteID: selectedNote.id, sourceID: sourceID, displayName: displayName, segmentIDs: segmentIDs)
                    },
                    onAssignSpeaker: { displayName, segmentIDs in
                        guard appModel.selectedMeetingNote == selectedNote else { return }
                        appModel.assignSpeaker(noteID: selectedNote.id, displayName: displayName, segmentIDs: segmentIDs)
                    },
                    onCopyMarkdown: {
                        appModel.copySelectedMeetingNoteMarkdown(reviewed: selectedNote)
                    },
                    onExportMarkdown: {
                        appModel.exportSelectedMeetingNoteMarkdown(reviewed: selectedNote)
                    },
                    onBack: onBack
                )
            } else {
                EmptyMeetingSelectionView {
                    appModel.createMeetingNote(openWindow: false)
                }
            }
        }
    }

    private var meetingSelectionBinding: Binding<UUID?> {
        Binding(
            get: { appModel.selectedMeetingNoteID },
            set: { appModel.selectMeetingNote(id: $0) }
        )
    }
}

enum MeetingNotesPresentation: Equatable {
    case standalone
    case embedded
}

private enum MeetingLayout {
    static let editorMaxWidth: CGFloat = 720
    static let editorTopPadding: CGFloat = 24
    static let editorHorizontalPadding: CGFloat = 52
    static let editorBottomPadding: CGFloat = 56
    static let askDockBottomPadding: CGFloat = 118
}

private struct EmptyMeetingSelectionView: View {
    let onCreate: () -> Void

    var body: some View {
        VStack(spacing: 16) {
            Image(systemName: "doc.text.magnifyingglass")
                .font(.system(size: 28, weight: .regular))
                .foregroundStyle(FlowTheme.textTertiary)
                .accessibilityHidden(true)

            VStack(spacing: 6) {
                Text("No meeting selected")
                    .font(.system(size: 20, weight: .semibold))
                    .foregroundStyle(FlowTheme.textPrimary)

                Text("Create a note or choose one from Recent.")
                    .font(.system(size: 13))
                    .foregroundStyle(FlowTheme.textSecondary)
            }

            CadenceActionButton(title: "New Meeting Note", role: .primary, accessibilityIdentifier: "empty-meeting-new-note-button") {
                onCreate()
            }
            .controlSize(.large)
            .accessibilityLabel("New meeting note")
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(FlowTheme.background)
    }
}

/// Recovery has to work even on a fresh library with no selectable note.
struct MeetingRecoveryControls: View {
    @ObservedObject var appModel: AppModel

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            if !appModel.unsavedMeetingNoteIDs.isEmpty {
                VStack(alignment: .leading, spacing: 6) {
                    Label("Unsaved meeting changes (\(appModel.unsavedMeetingNoteIDs.count))", systemImage: "exclamationmark.triangle")
                        .font(.headline)
                    Text("Keep Cadence open. Check disk space and folder access. If saving still fails, copy your edits before quitting.")
                        .fixedSize(horizontal: false, vertical: true)
                    Button("Retry saving changes") { appModel.retryUnsavedMeetingNotes() }
                        .accessibilityIdentifier("meeting-retry-save")
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(12)
            }
            if let warning = appModel.meetingStorageNotice {
                Label(warning, systemImage: "exclamationmark.triangle")
                    .font(.callout)
                    .fixedSize(horizontal: false, vertical: true)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(12)
                    .accessibilityIdentifier("meeting-storage-notice")
            }
            ForEach(appModel.pendingMeetingSaves) { save in
                Button("Restore unfinished note “\(save.title)”") {
                    appModel.restorePendingMeetingSave(save)
                }
                .fixedSize(horizontal: false, vertical: true)
                .accessibilityHint("Restores the staged note without replacing a saved note. Reopen Cadence to load it.")
                .padding(.horizontal, 12)
            }
            if !appModel.keptOrphanedRecordings.isEmpty {
                Button("Review kept recordings (\(appModel.keptOrphanedRecordings.count))") {
                    appModel.reviewKeptRecordings()
                }
                .help("Restore reminders for all kept recordings. Audio files stay in place.")
                .accessibilityIdentifier("meeting-recovery-review-kept")
                .padding(.vertical, 6)
            }
            if !appModel.recoverableOrphanedRecordings.isEmpty {
                MeetingRecoverySection(
                    recordings: appModel.recoverableOrphanedRecordings,
                    reviewedFile: appModel.reviewedRecording,
                    hasConflict: appModel.recordingHasConflict,
                    notice: appModel.recordingRecoveryNotice,
                    onKeep: appModel.keepOrphanedRecording,
                    onDiscard: appModel.discardOrphanedRecording
                )
            }
        }
    }
}

private struct MeetingRecoverySection: View {
    let recordings: [OrphanedMeetingRecording]
    let reviewedFile: (OrphanedMeetingRecording) -> MeetingAudioStore.RecoveryFile?
    let hasConflict: (OrphanedMeetingRecording) -> Bool
    let notice: String?
    let onKeep: (OrphanedMeetingRecording) -> Void
    let onDiscard: (OrphanedMeetingRecording) -> Void
    @State private var pending: MeetingAudioStore.RecoveryFile?

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Label("Recording recovery", systemImage: "waveform.badge.exclamationmark").font(.headline)
                .accessibilityAddTraits(.isHeader)
            Text("Cadence couldn’t safely link these files to a note. Keep leaves the audio on this Mac.")
                .font(.callout).fixedSize(horizontal: false, vertical: true)
            if let notice { Text(notice).font(.callout).foregroundStyle(FlowTheme.error) }
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 10) {
                    ForEach(recordings, id: \.fileName) { recording in
                        let file = reviewedFile(recording)
                        VStack(alignment: .leading, spacing: 4) {
                            if let file {
                                Text(description(file)).font(.callout.weight(.medium))
                            } else {
                                Text("File details unavailable. Removal is disabled.").font(.callout)
                            }
                            if hasConflict(recording) {
                                Text("Another file or note uses this recording ID. Automatic linking and removal are disabled.")
                                    .font(.callout).fixedSize(horizontal: false, vertical: true)
                            }
                            Text(verbatim: recording.fileName)
                                .font(.caption.monospaced()).textSelection(.enabled)
                                .fixedSize(horizontal: false, vertical: true)
                            ViewThatFits(in: .horizontal) {
                                HStack { recoveryActions(for: recording, file: file) }
                                VStack(alignment: .leading) { recoveryActions(for: recording, file: file) }
                            }
                            .controlSize(.small)
                        }
                        .accessibilityElement(children: .contain)
                    }
                }
            }
            .frame(maxHeight: 170)
            .scrollBounceBehavior(.basedOnSize)
        }
        .confirmationDialog("Move this recording to Trash?", isPresented: Binding(
            get: { pending != nil }, set: { if !$0 { pending = nil } }
        ), titleVisibility: .visible, presenting: pending) { file in
            Button("Move to Trash", role: .destructive) {
                guard reviewedFile(file.recording) == file, !hasConflict(file.recording) else { return }
                onDiscard(file.recording)
            }
            Button("Cancel", role: .cancel) {}
        } message: { file in
            Text(description(file) + "\n" + file.recording.fileName + "\nYou can restore the audio from Trash until it is emptied.")
        }
        .padding(.horizontal, 18)
        .padding(.vertical, 14)
        .background(FlowTheme.elevated)
        .overlay(alignment: .bottom) { Divider() }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("meeting-recovery-section")
    }

    @ViewBuilder
    private func recoveryActions(for recording: OrphanedMeetingRecording, file: MeetingAudioStore.RecoveryFile?) -> some View {
        let blocked = file == nil || hasConflict(recording)
        Button(blocked ? "Keep for this session" : "Keep") { onKeep(recording) }
            .accessibilityValue(Text(verbatim: recording.fileName))
            .accessibilityHint("Leaves the recording on this Mac.")
            .accessibilityIdentifier("meeting-recovery-keep-\(recording.id.uuidString)")
        Button("Move to Trash…", role: .destructive) { pending = file }
            .disabled(blocked)
            .accessibilityValue(Text(verbatim: recording.fileName))
            .accessibilityHint("Review the recording details before moving it to Trash.")
            .accessibilityIdentifier("meeting-recovery-discard-\(recording.id.uuidString)")
    }

    private func description(_ file: MeetingAudioStore.RecoveryFile) -> String {
        let date = file.modified.formatted(date: .abbreviated, time: .standard)
        let size = ByteCountFormatter.string(fromByteCount: file.bytes, countStyle: .file)
        return "Modified \(date) · \(size)"
    }
}

private struct GoogleCalendarConnectionCard: View {
    let state: GoogleCalendarConnectionState
    let upcomingMeetings: [GoogleCalendarEvent]
    let detectedMeeting: GoogleCalendarEvent?
    let isConnecting: Bool
    let onCancelSignIn: () -> Void
    let onConnect: () -> Void
    let onRefresh: () -> Void
    let onDisconnect: () -> Void
    let onStartDetectedMeeting: (GoogleCalendarEvent) -> Void

    private var nextMeeting: GoogleCalendarEvent? {
        detectedMeeting ?? upcomingMeetings.first { $0.isMeetingCandidate }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(alignment: .top, spacing: 8) {
                Image(systemName: state.isConnected ? "calendar.badge.checkmark" : "calendar.badge.exclamationmark")
                    .foregroundStyle(state.isConnected ? FlowTheme.success : FlowTheme.textTertiary)
                    .accessibilityHidden(true)

                VStack(alignment: .leading, spacing: 2) {
                    Text(stateTitle)
                        .font(.system(size: 12.5, weight: .semibold))
                        .fixedSize(horizontal: false, vertical: true)
                        .foregroundStyle(FlowTheme.textPrimary)

                    // A connection error can put the recovery step last. Keep it
                    // readable without pushing the note list or actions offscreen.
                    ViewThatFits(in: .vertical) {
                        Text(verbatim: stateDetail)
                            .fixedSize(horizontal: false, vertical: true)
                        ScrollView {
                            Text(verbatim: stateDetail)
                                .frame(maxWidth: .infinity, alignment: .leading)
                                .textSelection(.enabled)
                        }
                        .accessibilityLabel("Calendar status details")
                    }
                    .frame(maxHeight: 96, alignment: .topLeading)
                    .fixedSize(horizontal: false, vertical: true)
                    .font(.system(size: 11.5))
                    .foregroundStyle(FlowTheme.textSecondary)
                }

                Spacer(minLength: 0)
            }

            if let nextMeeting {
                VStack(alignment: .leading, spacing: 3) {
                    Text(nextMeeting.title)
                        .font(.system(size: 12, weight: .semibold))
                        .foregroundStyle(FlowTheme.textPrimary)
                        .lineLimit(2)
                        .fixedSize(horizontal: false, vertical: true)
                        .help(nextMeeting.title)

                    Text(nextMeeting.startDate.formatted(.dateTime.month(.abbreviated).day().hour().minute()))
                        .font(.system(size: 11))
                        .foregroundStyle(FlowTheme.textSecondary)
                }
            }

            HStack(spacing: 8) {
                if isConnecting {
                    Button("Cancel sign-in", action: onCancelSignIn)
                } else if let detectedMeeting {
                    CadenceActionButton(title: "Start capture", role: .primary, action: { onStartDetectedMeeting(detectedMeeting) })
                        .controlSize(.small)
                        .accessibilityLabel("Start capture for detected meeting")
                        .accessibilityIdentifier("calendar-detected-start-capture")
                } else if state.isConnected {
                    Button(action: onRefresh) {
                        Image(systemName: "arrow.clockwise")
                            .frame(width: 24, height: 24)
                    }
                    .buttonStyle(CadenceActionButtonStyle(role: .icon))
                    .help("Refresh calendar")
                    .accessibilityLabel("Refresh calendar")
                    .accessibilityIdentifier("calendar-refresh-button")

                    Button(action: onDisconnect) {
                        Image(systemName: "xmark")
                            .frame(width: 24, height: 24)
                    }
                    .buttonStyle(CadenceActionButtonStyle(role: .icon))
                    .help("Disconnect calendar")
                    .accessibilityLabel("Disconnect calendar")
                    .accessibilityIdentifier("calendar-disconnect-button")
                } else if state.isConfigured {
                    GoogleSignInButton(
                        isConnecting: false,
                        isEnabled: true,
                        accessibilityIdentifier: "calendar-sign-in-button",
                        action: onConnect
                    )
                }
            }
        }
        .padding(10)
        .background(FlowTheme.elevated, in: RoundedRectangle(cornerRadius: 8, style: .continuous))
        .accessibilityElement(children: .contain)
        .accessibilityLabel(stateTitle)
        .accessibilityValue(stateDetail)
        .accessibilityIdentifier("google-calendar-connection-card")
    }

    private var stateTitle: String {
        if state.isConnected {
            return "Google Calendar connected"
        }
        if state.isConfigured {
            return "Google Calendar ready"
        }
        return "Google Sign-In unavailable"
    }

    private var stateDetail: String {
        if let errorMessage = state.errorMessage, !errorMessage.isEmpty {
            return errorMessage
        }
        if state.isConnected {
            return upcomingMeetings.isEmpty ? "No upcoming meetings found" : "\(upcomingMeetings.count) upcoming events"
        }
        if state.isConfigured {
            return "Sign in to detect upcoming meetings."
        }
        return "Google Sign-In is not configured in this build."
    }
}

private struct MeetingNoteRow: View {
    @Environment(\.controlActiveState) private var controlState
    let note: MeetingNote
    let captureSession: MeetingCaptureSessionSummary?
    let isSelected: Bool

    // The highlight changes with the user's accent. Use its native primary
    // foreground for the title, small caption and symbol together.
    private var nativeSelection: Bool { isSelected && controlState != .inactive }

    private var symbolColor: Color {
        if nativeSelection { return .primary }
        return isCaptureTarget ? rowTint : FlowTheme.textTertiary
    }

    private var isCaptureTarget: Bool {
        captureSession?.isTargeting(noteID: note.id) == true
    }

    var body: some View {
        HStack(spacing: 9) {
            Image(systemName: rowSymbolName)
                .font(.system(size: 13, weight: .semibold))
                .foregroundStyle(symbolColor)
                .frame(width: 16)

            VStack(alignment: .leading, spacing: 3) {
                Text(note.displayTitle)
                    .font(.system(size: 13, weight: .semibold))
                    .lineLimit(2)
                    .help(note.displayTitle)

                Text(rowDetail)
                    .font(.system(size: 11))
                    .lineLimit(1)
            }
            .foregroundStyle(nativeSelection ? Color.primary : FlowTheme.textPrimary)
        }
        .padding(.vertical, 4)
        .contentShape(Rectangle())
        .accessibilityElement(children: .combine)
        .accessibilityLabel("Meeting note \(note.displayTitle)")
        .accessibilityValue(rowDetail)
        .accessibilityIdentifier("meeting-note-row-\(note.id.uuidString)")
    }

    private var rowDetail: String {
        if let captureSession, isCaptureTarget {
            return "\(captureSession.phase.displayName) • \(captureSession.source.displayName)"
        }

        switch note.effectiveTranscriptState {
        case .liveDraft:
            return "Live draft"
        case .finalizing:
            return "Finalizing"
        case .finalizationFailed:
            return "Final pass failed"
        case .empty, .final:
            return note.updatedAt.formatted(.dateTime.month(.abbreviated).day().hour().minute())
        }
    }

    private var rowSymbolName: String {
        if let captureSession, isCaptureTarget {
            switch captureSession.phase {
            case .starting:
                return "dot.radiowaves.left.and.right"
            case .recording:
                return "waveform"
            case .finalizing:
                return "text.bubble"
            }
        }

        switch note.effectiveTranscriptState {
        case .liveDraft:
            return "waveform"
        case .finalizing:
            return "hourglass"
        case .finalizationFailed:
            return "exclamationmark.triangle"
        case .empty, .final:
            return "doc.text"
        }
    }

    private var rowTint: Color {
        if let captureSession, isCaptureTarget {
            switch captureSession.phase {
            case .starting, .finalizing:
                return FlowTheme.teal
            case .recording:
                return FlowTheme.accent
            }
        }

        switch note.effectiveTranscriptState {
        case .liveDraft:
            return FlowTheme.accent
        case .finalizing:
            return FlowTheme.teal
        case .finalizationFailed:
            return FlowTheme.error
        case .empty, .final:
            return FlowTheme.textTertiary
        }
    }
}

private enum MeetingWorkspaceMode: String, CaseIterable, Identifiable {
    case notes = "Notes"
    case summary = "Summary"
    case transcript = "Transcript"
    case ask = "Ask"
    case reports = "Reports"

    var id: String { rawValue }

    var systemImage: String {
        switch self {
        case .notes:
            return "square.and.pencil"
        case .summary:
            return "doc.text.magnifyingglass"
        case .transcript:
            return "text.bubble"
        case .ask:
            return "sparkle.magnifyingglass"
        case .reports:
            return "doc.richtext"
        }
    }
}

private enum MeetingReportTemplate: String, CaseIterable, Identifiable {
    case standard = "Standard"
    case decisionLog = "Decision Log"
    case actionPlan = "Action Plan"
    case followUpEmail = "Follow-up Email"

    var id: String { rawValue }
}

private struct MeetingTranscriptReview: View {
    let note: MeetingNote
    let challenge: MeetingFinalPassChallenge
    let currentNote: () -> MeetingNote?
    let retry: (UUID) -> Void
    let resolve: (MeetingTranscriptDecision) -> Bool

    @State private var decision: MeetingTranscriptDecision?
    @State private var comparing = false
    @State private var changed = false

    var body: some View {
        let id = challenge.recordingID
        let recordings = note.effectiveAudioRecordings.filter { $0.id == id }
        let incomplete = recordings.first?.hasAudioWriteGap == true
        let hasBoth = challenge.allowsRevertToDraft && note.transcriptSegments.contains {
            $0.recordingID == id && $0.effectiveOrigin == .final
        }
        VStack(alignment: .leading, spacing: 8) {
            Label(challenge.kind == .failure ? "Final transcription failed" : "Review transcript changes",
                  systemImage: challenge.kind == .failure ? "exclamationmark.triangle" : "text.magnifyingglass")
                .font(.headline)
            if recordings.count != 1 {
                Text("Recording identity is ambiguous. Both versions are unchanged.")
            } else {
                if incomplete {
                    Text("The recording has a gap. Its audio cannot replace the live draft.")
                } else if !hasBoth, let peek = challenge.draftPeek {
                    Text(verbatim: peek).lineLimit(3)
                }
                if hasBoth {
                    DisclosureGroup("Compare live draft and final transcript", isExpanded: $comparing) {
                        if comparing {
                            VStack(alignment: .leading, spacing: 12) {
                                version("Live draft", turns: note.retainedLiveDraftByRecording?[id.uuidString] ?? [])
                                version("Final transcript", turns: note.transcriptSegments.filter {
                                    $0.recordingID == id && $0.effectiveOrigin == .final
                                })
                            }
                            .padding(.vertical, 6)
                        }
                    }
                }
                ViewThatFits(in: .horizontal) {
                    HStack { actions(id, retryable: !incomplete, hasBoth: hasBoth) }.fixedSize()
                    VStack(alignment: .leading) { actions(id, retryable: !incomplete, hasBoth: hasBoth) }
                }
                .controlSize(.small)
            }
            if changed { Text("This note changed. Review the latest versions before choosing again.") }
        }
        .font(.callout)
        .fixedSize(horizontal: false, vertical: true)
        .padding(12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(FlowTheme.elevated, in: RoundedRectangle(cornerRadius: 8))
        .confirmationDialog("Choose the transcript to keep", isPresented: Binding(
            get: { decision != nil }, set: { if !$0 { decision = nil } }
        ), titleVisibility: .visible, presenting: decision) { choice in
            Button(choice.keepLive ? "Keep live draft" : "Keep final transcript", role: .destructive) {
                guard choice.recordingID == id, choice.snapshot == note, resolve(choice) else {
                    changed = true
                    return
                }
                changed = false
            }
            Button("Cancel", role: .cancel) {}
        } message: { choice in
            Text(choice.keepLive
                ? "This discards the final transcript for this recording. The live draft and its speaker labels will be restored."
                : "This discards the saved live draft, including any speaker labels unique to it. The recording stays on this Mac.")
        }
    }

    @ViewBuilder
    private func actions(_ id: UUID, retryable: Bool, hasBoth: Bool) -> some View {
        if retryable {
            Button("Retry") {
                guard currentNote() == note else { changed = true; return }
                changed = false
                retry(id)
            }
            .accessibilityLabel("Retry transcription from saved audio")
            .accessibilityIdentifier("final-pass-retry-\(id.uuidString)")
        }
        if hasBoth {
            Button("Keep live draft") { decision = MeetingTranscriptDecision(snapshot: note, recordingID: id, keepLive: true) }
                .accessibilityIdentifier("final-pass-revert-\(id.uuidString)")
            Button("Keep final transcript") { decision = MeetingTranscriptDecision(snapshot: note, recordingID: id, keepLive: false) }
                .accessibilityIdentifier("final-pass-keep-\(id.uuidString)")
        }
    }

    private func version(_ title: String, turns: [TranscriptSegment]) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(title).font(.subheadline.bold())
            ForEach(turns.indices, id: \.self) { index in
                let turn = turns[index]
                Text(verbatim: note.resolvedSpeakerLabel(for: turn))
                    .font(.caption.bold()).foregroundStyle(FlowTheme.textSecondary)
                Text(verbatim: turn.text).textSelection(.enabled)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }
}

private struct MeetingNoteEditor: View {
    let note: MeetingNote
    let notesRevision: UInt64
    let currentNote: () -> MeetingNote?
    let excerptPlayer: MeetingExcerptPlayer
    let permissions: PermissionsSnapshot
    let captureState: SystemAudioCaptureState
    let captureBlocked: Bool
    let onPause: () -> Void
    let captureSource: MeetingCaptureSource
    let captureSession: MeetingCaptureSessionSummary?
    let captureLevel: Double
    let capturedFrameCount: Int
    @ObservedObject var captureClock: MeetingCaptureClock
    let onSelectCaptureSource: (MeetingCaptureSource) -> Void
    @Binding var title: String
    @Binding var userNotes: String
    let reviewDeletion: (MeetingNote) -> MeetingAudioStore.DeletionReview
    let onDelete: (MeetingAudioStore.DeletionReview) -> Void
    let onToggleSystemAudioCapture: () -> Void
    let onStopCapture: () -> Void
    let onSelectActiveCaptureNote: () -> Void
    let onRequestScreenRecording: () -> Void
    let onGenerateSummary: () -> Void
    let onRetryFinalTranscription: (UUID) -> Void
    let onResolveTranscript: (MeetingTranscriptDecision) -> Bool
    let onRenameSpeaker: (UUID, String) -> Void
    let onMergeSpeakers: (UUID, UUID) -> Void
    let onSplitSpeaker: (UUID, String, [UUID]) -> Void
    let onAssignSpeaker: (String, [UUID]) -> Void
    let onCopyMarkdown: () -> MeetingMarkdownDelivery
    let onExportMarkdown: () -> MeetingMarkdownDelivery
    let onBack: (() -> Void)?
    @State private var selectedMode: MeetingWorkspaceMode = .notes
    @State private var selectedReportTemplate: MeetingReportTemplate = .standard
    @State private var transcriptSearchText = ""
    @State private var followUp: MeetingFollowUpSource?
    @State private var combinedDraft = MeetingFollowUpDraft()
    @State private var unavailableFollowUpID: UUID?
    @State private var reportFeedback: String?
    @State private var deliveryFeedback: String?
    @State private var askQuestion = ""
    @State private var askAnswer: MeetingAskAnswer?
    private struct Lookup: Identifiable {
        let id = UUID()
        let noteID: UUID
        let revision: UInt64
        let question: String
    }
    @State private var lookup: Lookup?
    @State private var lookupNeedsRefresh = false
    @State private var isTranscriptSourceExpanded = false
    @State private var speakerEditRequest: SpeakerEditRequest?
    @State private var pendingDeletion: MeetingAudioStore.DeletionReview?

    var body: some View {
        ZStack(alignment: .bottom) {
            ScrollView {
                VStack(alignment: .leading, spacing: 22) {
                    header

                    if isBackgroundCaptureVisible {
                        backgroundCaptureBanner
                    } else if !captureBlocked || captureState.isCaptureBusy {
                        captureBar
                    }

                    workspaceTabs

                    switch selectedMode {
                    case .notes:
                        notesFirstWorkspace
                    case .summary:
                        summarySection
                    case .transcript:
                        transcriptSection
                    case .ask:
                        askSection
                    case .reports:
                        reportsSection
                    }
                }
                .frame(maxWidth: MeetingLayout.editorMaxWidth, alignment: .topLeading)
                .padding(.top, MeetingLayout.editorTopPadding)
                .padding(.bottom, isAskDockVisible ? MeetingLayout.askDockBottomPadding : MeetingLayout.editorBottomPadding)
                .padding(.horizontal, MeetingLayout.editorHorizontalPadding)
                .frame(maxWidth: .infinity, alignment: .top)
            }
            .background(FlowTheme.background)

            if isAskDockVisible {
                askDock
                    .padding(.horizontal, MeetingLayout.editorHorizontalPadding)
                    .padding(.bottom, 16)
                    .transition(.move(edge: .bottom).combined(with: .opacity))
            }
        }
        .background(FlowTheme.background)
        .safeAreaInset(edge: .bottom, spacing: 0) {
            if selectedMode == .transcript, combinedDraft.items.first?.source.noteID == note.id {
                MeetingFollowUpReview(draft: $combinedDraft, note: note, currentNote: currentNote,
                                      player: excerptPlayer)
                    .id(note.id)
            }
        }
        .onChange(of: selectedReportTemplate) { reportFeedback = nil }
        .onChange(of: note.updatedAt) {
            deliveryFeedback = nil
            reportFeedback = nil
        }
        .onChange(of: notesRevision) {
            // An edit, deletion or final pass may keep the same timestamp.
            // A completed answer belongs to the reviewed source bytes. Keep
            // it across unrelated library publications only if still exact.
            if let result = askAnswer, result.isCurrent(in: note) {
                askAnswer?.revision = notesRevision
                return
            }
            if lookup != nil || askAnswer != nil {
                lookup = nil
                askAnswer = nil
                lookupNeedsRefresh = true
            }
        }
        .onChange(of: Data(askQuestion.utf8)) {
            let text = askQuestion.trimmingCharacters(in: .whitespacesAndNewlines)
            if let request = lookup, !request.question.utf8.elementsEqual(text.utf8) { lookup = nil }
            if let previous = askAnswer, !previous.question.utf8.elementsEqual(text.utf8) { askAnswer = nil }
            lookupNeedsRefresh = false
        }
        .task(id: lookup?.id) {
            guard let request = lookup, !Task.isCancelled else { return }
            guard request.revision == notesRevision, let snapshot = currentNote(), snapshot.id == request.noteID else {
                lookup = nil
                lookupNeedsRefresh = true
                return
            }
            let result = await MeetingAskAnswer.answer(
                question: request.question, note: snapshot, revision: request.revision
            )
            guard !Task.isCancelled, lookup?.id == request.id,
                  askQuestion.trimmingCharacters(in: .whitespacesAndNewlines).utf8.elementsEqual(request.question.utf8)
            else { return }
            lookup = nil
            guard let result, result.isCurrent(in: currentNote()) else {
                lookupNeedsRefresh = true
                return
            }
            askAnswer = result
        }
        .onChange(of: note.id) {
            deliveryFeedback = nil
            reportFeedback = nil
            speakerEditRequest = nil
            pendingDeletion = nil
            combinedDraft = MeetingFollowUpDraft()
            followUp = nil
            unavailableFollowUpID = nil
            transcriptSearchText = ""
            askQuestion = ""
            askAnswer = nil
            lookup = nil
            lookupNeedsRefresh = false
            isTranscriptSourceExpanded = false
            selectedMode = .notes
        }
        .sheet(item: $speakerEditRequest) { request in
            SpeakerNameSheet(
                request: request,
                onCancel: {
                    speakerEditRequest = nil
                },
                onCommit: { displayName in
                    applySpeakerEdit(request, displayName: displayName)
                    speakerEditRequest = nil
                }
            )
        }
        .confirmationDialog(
            "Delete this note?",
            isPresented: Binding(get: { pendingDeletion != nil }, set: { if !$0 { pendingDeletion = nil } }),
            titleVisibility: .visible,
            presenting: pendingDeletion
        ) { review in
            Button("Delete Note", role: .destructive) { onDelete(review) }
            Button("Cancel", role: .cancel) {}
        } message: { review in
            if review.note.effectiveAudioRecordings.isEmpty {
                Text("This permanently deletes “\(review.note.title)”. You can’t undo this action.")
            } else {
                Text("This permanently deletes “\(review.note.title)” and its unshared recordings without using Trash. Cadence keeps any recording it can’t verify.")
            }
        }
    }

    private var isAskDockVisible: Bool {
        selectedMode == .ask
    }

    private func showDelivery(_ outcome: MeetingMarkdownDelivery) {
        guard currentNote()?.id == note.id else { return }
        switch outcome {
        case .copied: deliveryFeedback = "Meeting copied as Markdown."
        case .exported: deliveryFeedback = "Meeting exported as Markdown."
        case .cancelled: deliveryFeedback = nil
        case .noteChanged: deliveryFeedback = "The meeting changed. Review the latest note and try again."
        case .clipboardChanged: deliveryFeedback = "The clipboard changed. Copy again when ready."
        case .copyFailed: deliveryFeedback = "Copy failed. Your note is still available."
        case .exportFailed: deliveryFeedback = "Export failed. Check available space and choose a writable folder."
        }
    }

    private var header: some View {
        VStack(alignment: .leading, spacing: 18) {
            if let onBack {
                Button(action: onBack) {
                    HStack(spacing: 6) {
                        Image(systemName: "chevron.left")
                            .font(.system(size: 11, weight: .semibold))
                        Text("All notes")
                            .font(.system(size: 12.5, weight: .semibold))
                    }
                    .foregroundStyle(FlowTheme.textSecondary)
                    .padding(.horizontal, 9)
                    .frame(height: 28)
                    .background(FlowTheme.subtle, in: RoundedRectangle(cornerRadius: 6, style: .continuous))
                }
                .buttonStyle(.cadencePlain)
                .accessibilityLabel("Back to all notes")
                .accessibilityIdentifier("meeting-note-back-button")
            }

            HStack(alignment: .top, spacing: 12) {
                TextField("Meeting title", text: $title)
                    .textFieldStyle(.plain)
                    .font(.system(size: 26, weight: .regular, design: .serif))
                    .foregroundStyle(FlowTheme.textPrimary)
                    .lineLimit(2)
                    .accessibilityLabel("Meeting title")
                    .accessibilityIdentifier("meeting-note-title-field")

                Spacer()

                HStack(spacing: 6) {
                    MeetingInlineButton(
                        title: "Copy",
                        systemImage: "doc.on.doc",
                        accessibilityIdentifier: "meeting-note-copy-markdown-button",
                        action: { showDelivery(onCopyMarkdown()) }
                    )
                    .accessibilityLabel("Copy meeting as Markdown")

                    Menu {
                        Button {
                            showDelivery(onExportMarkdown())
                        } label: {
                            Label("Export Markdown", systemImage: "square.and.arrow.down")
                        }
                        .accessibilityIdentifier("meeting-note-export-markdown-button")

                        Divider()

                        Button(role: .destructive) {
                            pendingDeletion = reviewDeletion(note)
                        } label: {
                            Label("Delete Note…", systemImage: "trash")
                        }
                        .disabled(isCaptureTarget && captureState.isCaptureBusy)
                        .accessibilityIdentifier("meeting-note-delete-button")
                    } label: {
                        Label("More", systemImage: "ellipsis")
                            .font(.system(size: 12.5, weight: .semibold))
                            .foregroundStyle(FlowTheme.textPrimary)
                            .padding(.horizontal, 10)
                            .frame(height: 28)
                            .background(FlowTheme.subtle, in: RoundedRectangle(cornerRadius: 6, style: .continuous))
                            .overlay(
                                RoundedRectangle(cornerRadius: 6, style: .continuous)
                                    .stroke(FlowTheme.border.opacity(0.8), lineWidth: 1)
                            )
                    }
                    .menuStyle(.borderlessButton)
                    .fixedSize()
                    .accessibilityLabel("More note actions")
                    .modifier(CadenceMenuActivation(identifier: "meeting-note-actions-menu"))
                }
            }

            if let deliveryFeedback {
                Text(deliveryFeedback)
                    .font(.callout)
                    .fixedSize(horizontal: false, vertical: true)
                    .accessibilityIdentifier("meeting-markdown-feedback")
            }

            ViewThatFits(in: .horizontal) {
                metadataChips

                stackedMetadataChips
            }
        }
    }

    private var metadataChips: some View {
        HStack(spacing: 8) {
            metadataDateChip
            metadataWordChip
            metadataTranscriptChip
            metadataStateChip
            metadataCaptureChip
        }
    }

    private var stackedMetadataChips: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 8) {
                metadataDateChip
                metadataWordChip
            }
            HStack(spacing: 8) {
                metadataTranscriptChip
                metadataStateChip
                metadataCaptureChip
            }
        }
    }

    private var metadataDateChip: some View {
        MeetingMetaChip(
            text: note.updatedAt.formatted(.dateTime.month(.abbreviated).day().hour().minute()),
            systemImage: "clock"
        )
    }

    private var metadataWordChip: some View {
        MeetingMetaChip(
            text: "\(meetingWordCount) words",
            systemImage: "text.word.spacing"
        )
    }

    private var metadataTranscriptChip: some View {
        MeetingMetaChip(
            text: "\(transcriptRuns.count) transcript \(transcriptRuns.count == 1 ? "block" : "blocks")",
            systemImage: "quote.bubble"
        )
    }

    private var metadataStateChip: some View {
        MeetingMetaChip(
            text: note.effectiveTranscriptState.displayName,
            systemImage: transcriptStateSymbolName,
            tint: transcriptStateTint
        )
    }

    @ViewBuilder
    private var metadataCaptureChip: some View {
        if isCaptureTarget, let captureSession {
            MeetingMetaChip(
                text: captureSession.phase.displayName,
                systemImage: captureSession.phase == .recording ? "waveform" : "text.bubble",
                tint: captureTint
            )
        }
    }

    private var workspaceTabs: some View {
        HStack(spacing: 8) {
            HStack(spacing: 2) {
                ForEach(MeetingWorkspaceMode.allCases) { mode in
                    MeetingModePill(mode: mode, isSelected: selectedMode == mode) {
                        selectedMode = mode
                    }
                }
            }

            Spacer()

            MeetingInlineButton(
                title: visibleSummary == nil ? "Generate summary" : "Regenerate summary",
                systemImage: "sparkles",
                isPrimary: visibleSummary == nil,
                isDisabled: !hasSummarySourceContent,
                accessibilityIdentifier: "meeting-summary-generate-button"
            ) {
                onGenerateSummary()
                selectedMode = .summary
            }
        }
        .frame(minHeight: 34)
    }

    private var captureSourceMenu: some View {
        Menu {
            ForEach(MeetingCaptureSource.allCases) { source in
                Button {
                    onSelectCaptureSource(source)
                } label: {
                    if source == captureSource {
                        Label(source.displayName, systemImage: "checkmark")
                    } else {
                        Text(source.displayName)
                    }
                }
                .accessibilityIdentifier("capture-source-option-\(source.rawValue)")
            }
        } label: {
            HStack(spacing: 7) {
                Text(captureSource.displayName)
                    .font(.system(size: 12.5, weight: .medium))
                    .lineLimit(1)
                Image(systemName: "chevron.up.chevron.down")
                    .font(.system(size: 9, weight: .semibold))
                    .foregroundStyle(FlowTheme.textTertiary)
            }
            .foregroundStyle(captureState.isCaptureBusy ? FlowTheme.textTertiary : FlowTheme.textPrimary)
            .padding(.horizontal, 10)
            .frame(height: 28)
            .background(FlowTheme.subtle, in: RoundedRectangle(cornerRadius: 6, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: 6, style: .continuous)
                    .stroke(FlowTheme.border.opacity(0.8), lineWidth: 1)
            )
        }
        .menuStyle(.borderlessButton)
        .fixedSize()
        .disabled(captureState.isCaptureBusy)
        .accessibilityLabel("Capture source")
        .accessibilityValue(captureSource.displayName)
        .modifier(CadenceMenuActivation(identifier: "capture-source-menu"))
    }

    private var notesSection: some View {
        VStack(alignment: .leading, spacing: 12) {
            MeetingSectionTitle(title: "Notes", detail: "Write while Cadence captures the call in the background.")

            ZStack(alignment: .topLeading) {
                TextEditor(text: $userNotes)
                    .font(.system(size: 14))
                    .foregroundStyle(FlowTheme.textPrimary)
                    .scrollContentBackground(.hidden)
                    .padding(.horizontal, 10)
                    .padding(.vertical, 8)
                    .accessibilityLabel("Meeting notes")
                    .help("Control Tab moves to the next control. Control Shift Tab goes back.")
                    .accessibilityHint("Use Control Tab to move to the next control or Control Shift Tab to go back.")
                    .accessibilityIdentifier("meeting-notes-editor")

                if userNotes.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                    Text("Notes")
                        .font(.system(size: 14))
                        .foregroundStyle(FlowTheme.placeholder)
                        .padding(.horizontal, 15)
                        .padding(.vertical, 16)
                        .allowsHitTesting(false)
                }
            }
            .frame(minHeight: 190)
            .background(FlowTheme.elevated, in: RoundedRectangle(cornerRadius: 8, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: 8, style: .continuous)
                    .stroke(FlowTheme.border, lineWidth: 1)
            )
        }
    }

    private var notesFirstWorkspace: some View {
        VStack(alignment: .leading, spacing: 24) {
            notesSection
            summarySection
            transcriptSourceDisclosure
        }
    }

    private var transcriptSourceDisclosure: some View {
        DisclosureGroup(isExpanded: $isTranscriptSourceExpanded) {
            transcriptSection
                .padding(.top, 10)
        } label: {
            HStack(spacing: 8) {
                Image(systemName: "quote.bubble")
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundStyle(FlowTheme.textTertiary)
                Text("Transcript source")
                    .font(.system(size: 12.5, weight: .semibold))
                    .foregroundStyle(FlowTheme.textPrimary)
                Text("\(transcriptRuns.count) \(transcriptRuns.count == 1 ? "block" : "blocks")")
                    .font(.system(size: 11.5, weight: .medium))
                    .foregroundStyle(FlowTheme.textTertiary)
                    .padding(.horizontal, 7)
                    .padding(.vertical, 3)
                    .background(FlowTheme.subtle, in: Capsule())
                Spacer()
            }
            .contentShape(Rectangle())
        }
        .font(.system(size: 12.5))
        .padding(12)
        .background(FlowTheme.elevated, in: RoundedRectangle(cornerRadius: 8, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 8, style: .continuous)
                .stroke(FlowTheme.border, lineWidth: 1)
        )
        .accessibilityIdentifier("transcript-source-disclosure")
    }

    private var backgroundCaptureBanner: some View {
        HStack(spacing: 10) {
            Image(systemName: backgroundCaptureSymbolName)
                .font(.system(size: 13, weight: .semibold))
                .foregroundStyle(backgroundCaptureTint)
                .frame(width: 28, height: 28)
                .background(backgroundCaptureTint.opacity(0.12), in: RoundedRectangle(cornerRadius: 8, style: .continuous))

            VStack(alignment: .leading, spacing: 2) {
                Text(backgroundCaptureTitle)
                    .font(.system(size: 12.5, weight: .semibold))
                    .foregroundStyle(FlowTheme.textPrimary)
                    .lineLimit(1)

                Text(backgroundCaptureDetail)
                    .font(.system(size: 11.5))
                    .foregroundStyle(FlowTheme.textSecondary)
                    .lineLimit(1)
            }

            Spacer()

            MeetingInlineButton(title: "Go to note", systemImage: "arrow.turn.up.right") {
                onSelectActiveCaptureNote()
            }

            MeetingInlineButton(
                title: captureSession?.phase == .starting ? "Cancel start" : "Stop",
                systemImage: "stop.fill",
                isPrimary: true,
                isDisabled: captureSession?.phase != .recording && captureSession?.phase != .starting,
                accessibilityIdentifier: "background-capture-stop-button"
            ) {
                onStopCapture()
            }
        }
        .padding(12)
        .background(FlowTheme.accentSubtle, in: RoundedRectangle(cornerRadius: 8, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 8, style: .continuous)
                .stroke(FlowTheme.accentBorder.opacity(0.75), lineWidth: 1)
        )
        .accessibilityElement(children: .contain)
        .accessibilityLabel(backgroundCaptureTitle)
        .accessibilityValue(backgroundCaptureDetail)
        .accessibilityIdentifier("background-capture-banner")
    }

    private var captureBar: some View {
        HStack(alignment: .center, spacing: 9) {
            if selectedSourcePermissionsGranted || captureState.isCaptureBusy {
                MeetingInlineButton(
                    title: capturePrimaryButtonTitle,
                    systemImage: capturePrimarySystemImage,
                    isPrimary: true,
                    isDisabled: captureState == .stopping,
                    accessibilityIdentifier: "meeting-recording-toggle"
                ) {
                    onToggleSystemAudioCapture()
                }
            } else {
                MeetingInlineButton(title: "Allow Access", systemImage: "lock.open", accessibilityIdentifier: "meeting-recording-allow-access") {
                    onRequestScreenRecording()
                }
            }

            if captureState == .capturing {
                MeetingInlineButton(title: "Pause", systemImage: "pause.fill",
                                    accessibilityIdentifier: "meeting-pause") { onPause() }
            } else {
                captureSourceMenu
            }

            if let captureStatusText {
                Text(captureStatusText)
                    .font(.system(size: 12.5, weight: .medium))
                    .foregroundStyle(captureTint)
                    .lineLimit(1)
            }

            Spacer(minLength: 0)
        }
        .frame(minHeight: 32)
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Recording controls")
        .accessibilityValue(captureStatusText ?? captureSource.displayName)
        .accessibilityIdentifier("meeting-recording-controls")
    }

    private var summarySection: some View {
        VStack(alignment: .leading, spacing: 20) {
            MeetingSectionTitle(
                title: "Summary",
                detail: note.effectiveTranscriptState == .finalizing ? "Final transcript is still running." : nil
            )

            if let summary = visibleSummary {
                let sources = MeetingRecapSources(summary: summary, note: note)
                if sources == nil {
                    Label("This saved summary differs from the current notes or transcript. Regenerate it before relying on its sources.",
                          systemImage: "exclamationmark.triangle")
                        .font(.callout).fixedSize(horizontal: false, vertical: true)
                }
                Text(verbatim: summary.overview)
                    .font(.system(size: 16))
                    .foregroundStyle(FlowTheme.textPrimary)
                    .lineSpacing(3)
                    .fixedSize(horizontal: false, vertical: true)

                if let first = sources?.overview {
                    MeetingRecapCitationView(citation: first)
                }

                SummaryMetricStrip(summary: summary, transcriptCount: transcriptRuns.count)

                summaryList(title: "Decisions", items: summary.decisions, sources: sources?.byKind[.decision] ?? [])
                summaryList(title: "Action Items", items: summary.actionItems.map { item in
                    if let owner = item.owner, !owner.isEmpty {
                        return "\(owner): \(item.text)"
                    }
                    return item.text
                }, sources: sources?.byKind[.action] ?? [])
                summaryList(title: "Open Questions", items: summary.openQuestions, sources: sources?.byKind[.question] ?? [])
            } else {
                EmptyWorkspaceState(
                    systemImage: "doc.text.magnifyingglass",
                    title: "No summary yet",
                    detail: note.transcriptSegments.isEmpty
                        ? "Start recording or write notes, then generate a recap."
                        : "Generate a structured recap from your notes and transcript."
                )
            }
        }
        .id(note.id)
    }

    @ViewBuilder
    private func summaryList(title: String, items: [String], sources: [MeetingRecapSources.Citation]) -> some View {
        if !items.isEmpty {
            VStack(alignment: .leading, spacing: 5) {
                Text(title)
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundStyle(FlowTheme.textTertiary)
                    .textCase(.uppercase)

                ForEach(items.indices, id: \.self) { index in
                    VStack(alignment: .leading, spacing: 4) {
                        Text(verbatim: "• " + items[index])
                            .font(.callout)
                            .foregroundStyle(FlowTheme.textPrimary)
                            .fixedSize(horizontal: false, vertical: true)
                        if sources.indices.contains(index) {
                            MeetingRecapCitationView(citation: sources[index])
                        }
                    }
                    .accessibilityElement(children: .contain)
                    .padding(.vertical, 4)
                }
            }
        }
    }

    private var transcriptSection: some View {
        VStack(alignment: .leading, spacing: 14) {
            MeetingSectionTitle(title: "Transcript", detail: transcriptStatusDetail)

            ForEach(note.finalPassChallenges) { challenge in
                finalPassChallengeRow(challenge)
            }

            HStack(spacing: 10) {
                Label("Search transcript", systemImage: "magnifyingglass")
                    .font(.system(size: 12))
                    .foregroundStyle(FlowTheme.textTertiary)

                TextField("Find words, names, or decisions", text: $transcriptSearchText)
                    .textFieldStyle(.plain)
                    .font(.system(size: 13))
                    .accessibilityLabel("Search transcript")
                    .accessibilityIdentifier("transcript-search-field")

                if !transcriptSearchText.isEmpty {
                    Button {
                        transcriptSearchText = ""
                    } label: {
                        Image(systemName: "xmark.circle.fill")
                    }
                    .buttonStyle(.cadencePlain)
                    .foregroundStyle(FlowTheme.textTertiary)
                    .help("Clear search")
                    .accessibilityLabel("Clear transcript search")
                    .accessibilityIdentifier("transcript-search-clear-button")
                }
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 8)
            .background(FlowTheme.elevated, in: RoundedRectangle(cornerRadius: 8, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: 8, style: .continuous)
                    .stroke(FlowTheme.border, lineWidth: 1)
            )

            if collapsedTranscriptCount > 0 {
                Text("\(collapsedTranscriptCount) repeated live fragments collapsed")
                    .font(.system(size: 11.5, weight: .medium))
                    .foregroundStyle(FlowTheme.textTertiary)
            }

            if filteredTranscriptRuns.isEmpty {
                EmptyWorkspaceState(
                    systemImage: "text.bubble",
                    title: transcriptSearchText.isEmpty ? "No transcript yet" : "No matching transcript",
                    detail: transcriptSearchText.isEmpty
                        ? "Start capture to create a live draft, then Cadence will replace it with the final pass."
                        : "Try a different word or clear the search field."
                )
            } else {
                LazyVStack(spacing: 8) {
                    ForEach(filteredTranscriptRuns) { run in
                        VStack(alignment: run.isUserSpeaker ? .trailing : .leading, spacing: 5) {
                            TranscriptRunRow(
                                run: run,
                                speakers: note.effectiveSpeakers,
                                highlight: transcriptSearchText,
                                onRename: { requestRenameSpeaker(for: run) },
                                onMerge: { targetID in
                                    guard let sourceID = run.speakerID else { return }
                                    onMergeSpeakers(sourceID, targetID)
                                },
                                onSplit: { requestSplitSpeaker(for: run) },
                                onAssign: { requestAssignSpeaker(for: run) }
                            )
                            if let followUp, followUp.noteID == note.id, followUp.segmentID == run.id {
                                MeetingFollowUpPanel(source: followUp, note: note, currentNote: currentNote,
                                                     search: transcriptSearchText, player: excerptPlayer, combinedDraft: $combinedDraft) {
                                    self.followUp = nil
                                }
                                .id(run.id)
                            } else {
                                Button {
                                    followUp = MeetingFollowUpSource(note: note, segmentID: run.id)
                                    unavailableFollowUpID = followUp == nil ? run.id : nil
                                } label: {
                                    Label("Draft follow-up", systemImage: "text.quote")
                                        .font(.system(size: 12, weight: .medium))
                                }
                                .buttonStyle(.borderless)
                                .accessibilityLabel("Draft follow-up from transcript at \(run.timeDescription)")
                                .accessibilityIdentifier("meeting-follow-up-\(run.id.uuidString)")
                                if unavailableFollowUpID == run.id {
                                    Text("This transcript block has no verifiable source. Choose another block.")
                                        .font(.caption)
                                        .foregroundStyle(FlowTheme.textSecondary)
                                }
                            }
                        }
                    }
                }
            }
        }
    }

    private func finalPassChallengeRow(_ challenge: MeetingFinalPassChallenge) -> some View {
        MeetingTranscriptReview(note: note, challenge: challenge, currentNote: currentNote,
                                retry: onRetryFinalTranscription, resolve: onResolveTranscript)
    }

    private func requestRenameSpeaker(for run: TranscriptRun) {
        guard let speakerID = run.speakerID else { return }
        speakerEditRequest = SpeakerEditRequest(
            title: "Rename speaker",
            detail: "Rename every turn currently labeled \(run.conversationSpeakerName).",
            placeholder: "Speaker name",
            initialName: run.conversationSpeakerName,
            confirmTitle: "Rename",
            action: .rename(speakerID: speakerID)
        )
    }

    private func requestSplitSpeaker(for run: TranscriptRun) {
        guard let speakerID = run.speakerID else { return }
        speakerEditRequest = SpeakerEditRequest(
            title: "Split this turn",
            detail: "Move this visible transcript turn into a new meeting-local speaker.",
            placeholder: "New speaker name",
            initialName: "",
            confirmTitle: "Split",
            action: .split(sourceID: speakerID, segmentIDs: run.segmentIDs)
        )
    }

    private func requestAssignSpeaker(for run: TranscriptRun) {
        speakerEditRequest = SpeakerEditRequest(
            title: "Name speaker",
            detail: "Assign this inferred transcript turn to a meeting-local speaker.",
            placeholder: "Speaker name",
            initialName: "",
            confirmTitle: "Name",
            action: .assign(segmentIDs: run.segmentIDs)
        )
    }

    private func applySpeakerEdit(_ request: SpeakerEditRequest, displayName: String) {
        switch request.action {
        case .rename(let speakerID):
            onRenameSpeaker(speakerID, displayName)
        case .split(let sourceID, let segmentIDs):
            onSplitSpeaker(sourceID, displayName, segmentIDs)
        case .assign(let segmentIDs):
            onAssignSpeaker(displayName, segmentIDs)
        }
    }

    private var askSection: some View {
        VStack(alignment: .leading, spacing: 18) {
            MeetingSectionTitle(
                title: "Ask this meeting",
                detail: "Search current notes and transcript passages on this Mac. Results show their sources."
            )

            if lookup != nil {
                ProgressView("Searching this meeting…")
                Button("Cancel search") { lookup = nil }
                    .keyboardShortcut(.cancelAction)
            } else if lookupNeedsRefresh || (askAnswer != nil && askAnswer?.revision != notesRevision) {
                Button("Meeting changed. Search again") { submitAskQuestion() }
                    .disabled(askQuestion.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            } else if let askAnswer, askAnswer.noteID == note.id {
                MeetingAskAnswerView(answer: askAnswer)
            } else {
                EmptyWorkspaceState(
                    systemImage: "sparkle.magnifyingglass",
                    title: "Ask this meeting",
                    detail: "Try decisions, action items, open questions, or a keyword from the call.",
                    minHeight: 88
                )
            }

            VStack(alignment: .leading, spacing: 8) {
                Text("Suggestions")
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundStyle(FlowTheme.textTertiary)
                    .textCase(.uppercase)

                ViewThatFits(in: .horizontal) {
                    HStack(spacing: 8) {
                        askSuggestion("What decisions were made?")
                        askSuggestion("What are the action items?")
                        askSuggestion("What questions are still open?")
                    }

                    VStack(alignment: .leading, spacing: 8) {
                        askSuggestion("What decisions were made?")
                        askSuggestion("What are the action items?")
                        askSuggestion("What questions are still open?")
                    }
                }
            }
        }
    }

    private var reportsSection: some View {
        VStack(alignment: .leading, spacing: 16) {
            HStack(alignment: .center, spacing: 12) {
                MeetingSectionTitle(
                    title: "Reports",
                    detail: "Generate reusable views from the same meeting record."
                )

                Spacer()

                reportTemplateMenu
            }

            let template = selectedReportTemplate
            let reportText = reportText(for: template)
            VStack(alignment: .leading, spacing: 14) {
                HStack {
                    Text(selectedReportTemplate.rawValue)
                        .font(.system(size: 15, weight: .semibold))
                        .foregroundStyle(FlowTheme.textPrimary)

                    Spacer()

                    MeetingInlineButton(title: "Copy", systemImage: "doc.on.doc") {
                        guard template == selectedReportTemplate, currentNote()?.matchesReviewedReport(note) == true else {
                            reportFeedback = "The report changed. Review it before copying."
                            return
                        }
                        let board = SystemTextPasteboardWriter()
                        let outcome = board.replaceContents(with: reportText, ifUnchangedSince: board.changeCount) {
                            template == selectedReportTemplate && currentNote()?.matchesReviewedReport(note) == true
                        }
                        reportFeedback = outcome == .copied ? "Report copied." : "Copy stopped. Check the report and clipboard."
                    }
                }

                if let reportFeedback {
                    Text(reportFeedback).font(.callout).fixedSize(horizontal: false, vertical: true)
                }
                Text(reportText)
                    .font(.system(size: 14))
                    .foregroundStyle(FlowTheme.textPrimary)
                    .lineSpacing(3)
                    .textSelection(.enabled)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .padding(16)
            .background(FlowTheme.elevated, in: RoundedRectangle(cornerRadius: 8, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: 8, style: .continuous)
                    .stroke(FlowTheme.border, lineWidth: 1)
            )
        }
    }

    private var reportTemplateMenu: some View {
        Menu {
            ForEach(MeetingReportTemplate.allCases) { template in
                Button {
                    selectedReportTemplate = template
                } label: {
                    if template == selectedReportTemplate {
                        Label(template.rawValue, systemImage: "checkmark")
                    } else {
                        Text(template.rawValue)
                    }
                }
            }
        } label: {
            HStack(spacing: 7) {
                Text(selectedReportTemplate.rawValue)
                    .font(.system(size: 12.5, weight: .medium))
                Image(systemName: "chevron.up.chevron.down")
                    .font(.system(size: 9, weight: .semibold))
                    .foregroundStyle(FlowTheme.textTertiary)
            }
            .foregroundStyle(FlowTheme.textPrimary)
            .padding(.horizontal, 10)
            .frame(height: 28)
            .background(FlowTheme.subtle, in: RoundedRectangle(cornerRadius: 6, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: 6, style: .continuous)
                    .stroke(FlowTheme.border.opacity(0.8), lineWidth: 1)
            )
        }
        .menuStyle(.borderlessButton)
        .fixedSize()
    }

    private var askDock: some View {
        let canSubmit = !askQuestion.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty

        return HStack(spacing: 10) {
            Image(systemName: "sparkle.magnifyingglass")
                .font(.system(size: 13, weight: .semibold))
                .foregroundStyle(FlowTheme.textTertiary)

            TextField("Ask this meeting", text: $askQuestion)
                .textFieldStyle(.plain)
                .font(.system(size: 14))
                .onSubmit(submitAskQuestion)
                .accessibilityLabel("Ask this meeting")
                .accessibilityIdentifier("meeting-ask-field")

            Button {
                submitAskQuestion()
            } label: {
                Image(systemName: "arrow.up")
                    .font(.system(size: 13, weight: .bold))
                    .frame(width: 26, height: 26)
                    .foregroundStyle(canSubmit ? FlowTheme.background : FlowTheme.textTertiary)
                    .background(canSubmit ? FlowTheme.textPrimary : FlowTheme.subtle, in: RoundedRectangle(cornerRadius: 6, style: .continuous))
            }
            .buttonStyle(.cadencePlain)
            .disabled(!canSubmit)
            .help("Ask this meeting")
            .accessibilityLabel("Submit question")
            .accessibilityIdentifier("meeting-ask-submit-button")
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 10)
        .frame(maxWidth: 720)
        .background(FlowTheme.elevated, in: RoundedRectangle(cornerRadius: 8, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 8, style: .continuous)
                .stroke(FlowTheme.border, lineWidth: 1)
        )
        .shadow(color: FlowTheme.textPrimary.opacity(0.08), radius: 18, x: 0, y: 10)
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("meeting-ask-dock")
    }

    private var transcriptRuns: [TranscriptRun] {
        TranscriptRun.makeRuns(from: note)
    }

    private var meetingWordCount: Int {
        let noteWords = userNotes.split(whereSeparator: \.isWhitespace).count
        let transcriptWords = note.transcriptSegments.reduce(0) { count, segment in
            count + segment.text.split(whereSeparator: \.isWhitespace).count
        }
        return noteWords + transcriptWords
    }

    private var filteredTranscriptRuns: [TranscriptRun] {
        let query = transcriptSearchText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !query.isEmpty else { return transcriptRuns }
        return transcriptRuns.filter {
            $0.text.localizedCaseInsensitiveContains(query) ||
                ($0.speakerDisplayName?.localizedCaseInsensitiveContains(query) == true) ||
                ($0.captureSource?.displayName.localizedCaseInsensitiveContains(query) == true)
        }
    }

    private var collapsedTranscriptCount: Int {
        transcriptRuns.reduce(0) { total, run in
            total + max(run.segmentCount - 1, 0)
        }
    }

    private var visibleSummary: MeetingSummary? {
        guard let summary = note.summary,
              !Self.isTranscriptionProblemText(summary.overview) else {
            return nil
        }
        return summary
    }

    private var hasSummarySourceContent: Bool {
        if !userNotes.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            return true
        }
        return note.transcriptSegments.contains { segment in
            !segment.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        }
    }

    private var transcriptStatusDetail: String? {
        if let message = note.transcriptStatusMessage,
           !message.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            return message
        }

        switch note.effectiveTranscriptState {
        case .liveDraft:
            return "Live draft"
        case .finalizing:
            return "Finalizing from saved audio"
        case .finalizationFailed:
            return "Live draft retained"
        case .final:
            return nil
        case .empty:
            return nil
        }
    }

    private static func isTranscriptionProblemText(_ text: String) -> Bool {
        let normalized = text
            .lowercased()
            .trimmingCharacters(in: .whitespacesAndNewlines)
        return normalized.contains("whisper did not return any transcript text") ||
            normalized.contains("meeting transcription took too long") ||
            normalized.contains("no speech audio was captured") ||
            normalized.hasSuffix("has no meeting content yet.")
    }

    private var captureTitle: String {
        switch captureState {
        case .idle:
            return selectedSourcePermissionsGranted ? "\(captureSource.displayName) ready" : "\(captureSource.displayName) needs access"
        case .starting:
            return "Starting \(captureSource.displayName.lowercased())"
        case .capturing:
            return "Recording to this note"
        case .stopping:
            return "Closing recording"
        case .failed:
            return "\(captureSource.displayName) unavailable"
        }
    }

    private var captureDetail: String {
        switch captureState {
        case .idle:
            if selectedSourcePermissionsGranted {
                return captureSource.shortDescription
            }
            return missingPermissionDetail
        case .starting:
            return "Preparing the selected audio stream."
        case .capturing:
            return "\(captureSource.displayName) • level \(Int((captureLevel * 100).rounded()))% • \(capturedDurationDescription)"
        case .stopping:
            return capturedFrameCount > 0 ? "Saving audio from \(capturedDurationDescription)." : "Stopping capture."
        case .failed(let message):
            return message
        }
    }

    private var captureSymbolName: String {
        switch captureState {
        case .capturing:
            return "waveform"
        case .stopping:
            return "hourglass"
        case .failed:
            return "exclamationmark.triangle.fill"
        default:
            return selectedSourcePermissionsGranted ? sourceSymbolName : "lock.fill"
        }
    }

    private var captureTint: Color {
        switch captureState {
        case .capturing:
            return FlowTheme.accent
        case .stopping:
            return FlowTheme.teal
        case .failed:
            return FlowTheme.error
        case .starting:
            return FlowTheme.teal
        case .idle:
            return selectedSourcePermissionsGranted ? FlowTheme.success : FlowTheme.textTertiary
        }
    }

    private var selectedSourcePermissionsGranted: Bool {
        (!captureSource.requiresMicrophone || permissions.microphoneGranted) &&
            (!captureSource.requiresScreenRecording || permissions.screenRecordingGranted)
    }

    private var captureButtonTitle: String {
        switch captureState {
        case .starting:
            return "Cancel start"
        case .capturing:
            return "Stop"
        case .stopping:
            return "Finalizing"
        default:
            return note.transcriptSegments.isEmpty && note.userNotes.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? "Start" : "Append"
        }
    }

    private var capturePrimaryButtonTitle: String {
        switch captureState {
        case .starting:
            return "Cancel start"
        case .capturing:
            return "Stop"
        case .stopping:
            return "Transcribing"
        default:
            return "Start Recording"
        }
    }

    private var capturePrimarySystemImage: String {
        switch captureState {
        case .capturing:
            return "stop.fill"
        case .starting:
            return "xmark.circle"
        case .stopping:
            return "text.bubble"
        default:
            return "record.circle"
        }
    }

    private var captureStatusText: String? {
        switch captureState {
        case .idle:
            return selectedSourcePermissionsGranted ? nil : missingPermissionDetail
        case .starting:
            return "Preparing audio"
        case .capturing:
            return "\(capturedDurationDescription) captured"
        case .stopping:
            return "Creating final transcript"
        case .failed(let message):
            return message
        }
    }

    private var isCaptureTarget: Bool {
        captureSession?.isTargeting(noteID: note.id) == true
    }

    private var isBackgroundCaptureVisible: Bool {
        guard let captureSession else { return false }
        return !captureSession.isTargeting(noteID: note.id)
    }

    private var backgroundCaptureTitle: String {
        guard let captureSession else { return "Meeting capture active" }
        switch captureSession.phase {
        case .starting:
            return "Starting capture for \(captureSession.noteTitle)"
        case .recording:
            return "Recording to \(captureSession.noteTitle)"
        case .finalizing:
            return "Transcribing \(captureSession.noteTitle)"
        }
    }

    private var backgroundCaptureDetail: String {
        guard let captureSession else { return "" }
        switch captureSession.phase {
        case .starting:
            return "Preparing \(captureSession.source.displayName.lowercased())."
        case .recording:
            return "\(captureSession.source.displayName) • \(captureClock.displayTime) captured"
        case .finalizing:
            return "Saving audio and creating the final transcript."
        }
    }

    private var backgroundCaptureSymbolName: String {
        guard let captureSession else { return "waveform" }
        switch captureSession.phase {
        case .starting:
            return "dot.radiowaves.left.and.right"
        case .recording:
            return "waveform"
        case .finalizing:
            return "text.bubble"
        }
    }

    private var backgroundCaptureTint: Color {
        guard let captureSession else { return FlowTheme.accent }
        switch captureSession.phase {
        case .starting, .finalizing:
            return FlowTheme.teal
        case .recording:
            return FlowTheme.accent
        }
    }

    private var transcriptStateSymbolName: String {
        switch note.effectiveTranscriptState {
        case .empty:
            return "quote.bubble"
        case .liveDraft:
            return "waveform"
        case .finalizing:
            return "hourglass"
        case .final:
            return "checkmark.circle.fill"
        case .finalizationFailed:
            return "exclamationmark.triangle.fill"
        }
    }

    private var transcriptStateTint: Color {
        switch note.effectiveTranscriptState {
        case .empty:
            return FlowTheme.textTertiary
        case .liveDraft:
            return FlowTheme.accent
        case .finalizing:
            return FlowTheme.teal
        case .final:
            return FlowTheme.success
        case .finalizationFailed:
            return FlowTheme.error
        }
    }

    private var missingPermissionDetail: String {
        var missing = [String]()
        if captureSource.requiresMicrophone, !permissions.microphoneGranted {
            missing.append("Microphone")
        }
        if captureSource.requiresScreenRecording, !permissions.screenRecordingGranted {
            missing.append("Screen Recording")
        }
        return "Grant \(missing.joined(separator: " and ")) permission to use \(captureSource.displayName.lowercased())."
    }

    private var sourceSymbolName: String {
        switch captureSource {
        case .systemAudio:
            return "speaker.wave.2.fill"
        case .microphone:
            return "mic.fill"
        case .microphoneAndSystemAudio:
            return "waveform.and.mic"
        }
    }

    private var capturedDurationDescription: String {
        captureClock.displayTime
    }

    private func askSuggestion(_ question: String) -> some View {
        MeetingInlineButton(title: question) {
            askQuestion = question
            submitAskQuestion()
        }
    }

    private func submitAskQuestion() {
        let question = askQuestion.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !question.isEmpty else { return }
        askAnswer = nil
        lookupNeedsRefresh = false
        lookup = Lookup(noteID: note.id, revision: notesRevision, question: question)
        selectedMode = .ask
    }

    private func reportText(for template: MeetingReportTemplate) -> String {
        MeetingReportFormatter.report(template: template, note: note)
    }

    private static func timestamp(_ seconds: TimeInterval) -> String {
        MeetingEvidence.timestamp(seconds)
    }
}

private struct MeetingIconButton: View {
    let systemImage: String
    let help: String
    var tint: Color = FlowTheme.textTertiary
    var isDisabled = false
    var accessibilityIdentifier: String?
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Image(systemName: systemImage)
                .font(.system(size: 14, weight: .medium))
                .foregroundStyle(isDisabled ? FlowTheme.textTertiary.opacity(0.45) : tint)
                .frame(width: 30, height: 30)
                .background(Color.clear, in: RoundedRectangle(cornerRadius: 6, style: .continuous))
                .overlay(
                    RoundedRectangle(cornerRadius: 6, style: .continuous)
                        .stroke(Color.clear, lineWidth: 1)
                )
        }
        .buttonStyle(.cadencePlain)
        .disabled(isDisabled)
        .help(help)
        .accessibilityLabel(help)
        .accessibilityIdentifier(accessibilityIdentifier ?? "meeting-icon-button-\(meetingAccessibilityIdentifierSuffix(help))")
    }
}

private struct MeetingModePill: View {
    let mode: MeetingWorkspaceMode
    let isSelected: Bool
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            HStack(spacing: 6) {
                Image(systemName: mode.systemImage)
                    .font(.system(size: 11.5, weight: .semibold))
                Text(mode.rawValue)
                    .font(.system(size: 12.5, weight: isSelected ? .semibold : .medium))
            }
            .foregroundStyle(isSelected ? FlowTheme.textPrimary : FlowTheme.textSecondary)
            .padding(.horizontal, 10)
            .frame(height: 30)
            .background(isSelected ? FlowTheme.elevated : Color.clear, in: RoundedRectangle(cornerRadius: 6, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: 6, style: .continuous)
                    .stroke(isSelected ? FlowTheme.border.opacity(0.85) : Color.clear, lineWidth: 1)
            )
        }
        .buttonStyle(.cadencePlain)
        .accessibilityLabel(mode.rawValue)
        .accessibilityValue(isSelected ? "Selected" : "Not selected")
        .accessibilityIdentifier("meeting-tab-\(mode.rawValue.lowercased())")
    }
}

private struct MeetingInlineButton: View {
    let title: String
    var systemImage: String?
    var isPrimary = false
    var isDisabled = false
    var accessibilityIdentifier: String?
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            HStack(spacing: 6) {
                if let systemImage {
                    Image(systemName: systemImage)
                        .font(.system(size: 11, weight: .semibold))
                }
                Text(title)
                    .font(.system(size: 12.5, weight: .semibold))
                    .lineLimit(1)
            }
            .foregroundStyle(foreground)
            .padding(.horizontal, 10)
            .frame(height: 28)
            .background(background, in: RoundedRectangle(cornerRadius: 6, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: 6, style: .continuous)
                    .stroke(isPrimary || isDisabled ? Color.clear : FlowTheme.border.opacity(0.85), lineWidth: 1)
            )
        }
        .buttonStyle(.cadencePlain)
        .disabled(isDisabled)
        .accessibilityLabel(title)
        .accessibilityIdentifier(accessibilityIdentifier ?? "meeting-inline-button-\(meetingAccessibilityIdentifierSuffix(title))")
    }

    private var foreground: Color {
        if isDisabled {
            return FlowTheme.textTertiary
        }
        return isPrimary ? FlowTheme.background : FlowTheme.textPrimary
    }

    private var background: Color {
        if isDisabled {
            return FlowTheme.subtle
        }
        return isPrimary ? FlowTheme.textPrimary : FlowTheme.elevated
    }
}

private struct MeetingMetaChip: View {
    let text: String
    let systemImage: String
    var tint: Color = FlowTheme.textSecondary

    var body: some View {
        Label(text, systemImage: systemImage)
            .font(.system(size: 11.5, weight: .medium))
            .foregroundStyle(tint)
            .padding(.horizontal, 8)
            .padding(.vertical, 4)
            .background(FlowTheme.subtle, in: Capsule())
    }
}

private struct MeetingSectionTitle: View {
    let title: String
    var detail: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 3) {
            Text(title)
                .font(.system(size: 13, weight: .semibold))
                .foregroundStyle(FlowTheme.textPrimary)

            if let detail, !detail.isEmpty {
                Text(detail)
                    .font(.system(size: 12))
                    .foregroundStyle(FlowTheme.textSecondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }
}

private struct SummaryMetricStrip: View {
    let summary: MeetingSummary
    let transcriptCount: Int

    var body: some View {
        HStack(spacing: 8) {
            metric(title: "Decisions", value: summary.decisions.count)
            metric(title: "Actions", value: summary.actionItems.count)
            metric(title: "Questions", value: summary.openQuestions.count)
            metric(title: "Transcript", value: transcriptCount)
        }
    }

    private func metric(title: String, value: Int) -> some View {
        HStack(spacing: 5) {
            Text("\(value)")
                .font(.system(size: 11.5, weight: .semibold))
                .foregroundStyle(FlowTheme.textPrimary)
            Text(title)
                .font(.system(size: 11.5, weight: .medium))
                .foregroundStyle(FlowTheme.textSecondary)
        }
        .padding(.horizontal, 9)
        .padding(.vertical, 5)
        .background(FlowTheme.subtle, in: Capsule())
    }
}

private struct EmptyWorkspaceState: View {
    let systemImage: String
    let title: String
    let detail: String
    var minHeight: CGFloat = 190

    var body: some View {
        VStack(spacing: 10) {
            Image(systemName: systemImage)
                .font(.system(size: 26, weight: .regular))
                .foregroundStyle(FlowTheme.textTertiary)

            VStack(spacing: 4) {
                Text(title)
                    .font(.system(size: 15, weight: .semibold))
                    .foregroundStyle(FlowTheme.textPrimary)

                Text(detail)
                    .font(.system(size: 12.5))
                    .foregroundStyle(FlowTheme.textSecondary)
                    .multilineTextAlignment(.center)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .frame(maxWidth: .infinity, minHeight: minHeight)
        .padding(18)
        .background(FlowTheme.elevated, in: RoundedRectangle(cornerRadius: 8, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 8, style: .continuous)
                .stroke(FlowTheme.border, lineWidth: 1)
        )
    }
}

private struct MeetingRecapCitationView: View {
    let citation: MeetingRecapSources.Citation
    @State private var expanded = false

    var body: some View {
        Group {
            if let original = citation.original {
                DisclosureGroup(isExpanded: $expanded) {
                    if expanded {
                        Text(verbatim: String(original))
                            .font(.callout)
                            .textSelection(.enabled)
                            .fixedSize(horizontal: false, vertical: true)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .padding(.vertical, 6)
                    }
                } label: {
                    Text(verbatim: "Source · " + citation.label)
                        .fixedSize(horizontal: false, vertical: true)
                }
                .accessibilityHint("Shows the original lines for this summary item.")
            } else {
                Label("Source ambiguous", systemImage: "exclamationmark.triangle")
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .font(.caption)
        .foregroundStyle(FlowTheme.textSecondary)
        .privacySensitive()
    }
}

struct MeetingAskAnswer: Equatable, Sendable {
    private let reviewed: MeetingNote
    var noteID: UUID { reviewed.id }
    var revision: UInt64
    let question: String
    let answer: String
    fileprivate let matches: [TranscriptRun]

    func isCurrent(in note: MeetingNote?) -> Bool {
        note?.matchesReviewedReport(reviewed) == true
    }

    nonisolated static func answer(question: String, note: MeetingNote, revision: UInt64) async -> MeetingAskAnswer? {
        guard !Task.isCancelled else { return nil }
        let query = MeetingEvidence.Query(question)
        guard let evidence = MeetingEvidence.forSearch(in: note) else { return nil }
        let entries = evidence.matches(query)
        guard !Task.isCancelled else { return nil }
        let ids = Set(entries.compactMap(\.entry.segmentID))
        let runs = ids.isEmpty ? [] : TranscriptRun.makeRuns(from: note, including: ids)
        guard !Task.isCancelled else { return nil }
        var matches = [TranscriptRun]()
        var lines = [String]()
        for match in entries {
            let entry = match.entry
            if let id = entry.segmentID {
                // Duplicate identifiers cannot establish a unique passage.
                let sources = runs.filter { $0.id == id }
                guard sources.count == 1, let run = sources.first else { continue }
                guard let citation = evidence.citation(for: entry, in: note) else { continue }
                lines.append("[\(citation)] \(match.snippet)")
                if !matches.contains(where: { $0.id == id }) { matches.append(run) }
            } else {
                lines.append("[Notes · \(entry.lineLabel)] \(match.snippet)")
            }
        }
        let answer = lines.isEmpty
            ? "No matching passage found. Try a name, a number or a phrase from this meeting."
            : lines.joined(separator: "\n\n")
        return MeetingAskAnswer(reviewed: note, revision: revision, question: question,
                                answer: answer, matches: matches)
    }
}

private struct MeetingAskAnswerView: View {
    let answer: MeetingAskAnswer

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            VStack(alignment: .leading, spacing: 6) {
                Text(answer.question)
                    .font(.system(size: 12.5, weight: .semibold))
                    .foregroundStyle(FlowTheme.textSecondary)

                Text(answer.answer)
                    .font(.system(size: 14))
                    .foregroundStyle(FlowTheme.textPrimary)
                    .lineSpacing(3)
                    .textSelection(.enabled)
                    .fixedSize(horizontal: false, vertical: true)
            }

            if !answer.matches.isEmpty {
                VStack(alignment: .leading, spacing: 8) {
                    Text("Transcript matches")
                        .font(.system(size: 11, weight: .semibold))
                        .foregroundStyle(FlowTheme.textTertiary)
                        .textCase(.uppercase)

                    ForEach(answer.matches.prefix(4)) { run in
                        TranscriptRunRow(
                            run: run,
                            speakers: [],
                            highlight: "",
                            isEditable: false,
                            onRename: {},
                            onMerge: { _ in },
                            onSplit: {},
                            onAssign: {}
                        )
                    }
                }
            }
        }
        .padding(16)
        .background(FlowTheme.elevated, in: RoundedRectangle(cornerRadius: 8, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 8, style: .continuous)
                .stroke(FlowTheme.border, lineWidth: 1)
        )
    }
}

private enum MeetingReportFormatter {
    static func report(
        template: MeetingReportTemplate,
        note: MeetingNote
    ) -> String {
        switch template {
        case .standard:
            return MeetingMarkdownFormatter.markdown(for: note).trimmingCharacters(in: .whitespacesAndNewlines)
        case .decisionLog:
            return markedReport(note: note, kind: .decision, title: "Decision Log",
                                empty: "No decisions have been explicitly marked.")
        case .actionPlan:
            return markedReport(note: note, kind: .action,
                                title: "Action Plan", empty: "No actions have been explicitly marked.")
        case .followUpEmail:
            return followUpEmail(note: note)
        }
    }

    private static func markedReport(note: MeetingNote, kind: MeetingEvidence.Kind, title: String, empty: String) -> String {
        var lines = [MeetingMarkdownFormatter.heading(for: note, report: title), ""]
        var omitted = 0
        let evidence = MeetingEvidence(note: note)
        for entry in evidence.entries where entry.kind == kind {
            guard let citation = evidence.citation(for: entry, in: note) else {
                omitted += 1
                continue
            }
            let prefix = kind == .action ? "- [ ] " : "- "
            lines.append(prefix + LiteralMarkdown.inline(citation) + " — " + LiteralMarkdown.inline(entry.body))
        }
        if omitted > 0 { lines.append("Some passages had ambiguous sources and were omitted (\(omitted)).") }
        if lines.count == 2 { lines.append(empty) }
        return lines.joined(separator: "\n")
    }

    private static func followUpEmail(note: MeetingNote) -> String {
        if let saved = note.summary, !saved.reflects(note, evidence: MeetingEvidence(note: note)) {
            return LocalHeuristicSummaryProvider().generateSummary(for: note).followUpDraft
        }
        if let draft = note.summary?.followUpDraft.trimmingCharacters(in: .whitespacesAndNewlines), !draft.isEmpty {
            return draft
        }

        let overview = note.summary?.overview.trimmingCharacters(in: .whitespacesAndNewlines)
        return [
            LocalHeuristicSummaryProvider.subject(for: note.displayTitle),
            "",
            "Hi all,",
            "",
            overview?.isEmpty == false ? overview! : "Sharing a quick follow-up from our meeting.",
            "",
            "Thanks,"
        ].joined(separator: "\n")
    }
}

private struct SpeakerEditRequest: Identifiable {
    let id = UUID()
    let title: String
    let detail: String
    let placeholder: String
    let initialName: String
    let confirmTitle: String
    let action: SpeakerEditAction
}

private enum SpeakerEditAction {
    case rename(speakerID: UUID)
    case split(sourceID: UUID, segmentIDs: [UUID])
    case assign(segmentIDs: [UUID])
}

private struct SpeakerNameSheet: View {
    let request: SpeakerEditRequest
    let onCancel: () -> Void
    let onCommit: (String) -> Void
    @State private var displayName: String

    init(
        request: SpeakerEditRequest,
        onCancel: @escaping () -> Void,
        onCommit: @escaping (String) -> Void
    ) {
        self.request = request
        self.onCancel = onCancel
        self.onCommit = onCommit
        _displayName = State(initialValue: request.initialName)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            VStack(alignment: .leading, spacing: 5) {
                Text(request.title)
                    .font(.system(size: 17, weight: .semibold))
                    .foregroundStyle(FlowTheme.textPrimary)
                Text(request.detail)
                    .font(.system(size: 12.5))
                    .foregroundStyle(FlowTheme.textSecondary)
                    .fixedSize(horizontal: false, vertical: true)
            }

            TextField(request.placeholder, text: $displayName)
                .textFieldStyle(.roundedBorder)
                .font(.system(size: 13.5))
                .accessibilityIdentifier("speaker-name-field")

            HStack {
                Spacer()
                Button("Cancel", action: onCancel)
                    .keyboardShortcut(.cancelAction)
                Button(request.confirmTitle) {
                    onCommit(trimmedName)
                }
                .keyboardShortcut(.defaultAction)
                .disabled(trimmedName.isEmpty)
            }
        }
        .padding(20)
        .frame(width: 360)
        .background(FlowTheme.background)
    }

    private var trimmedName: String {
        displayName.trimmingCharacters(in: .whitespacesAndNewlines)
    }
}

private struct TranscriptRun: Identifiable, Equatable, Sendable {
    let id: UUID
    let text: String
    let speaker: TranscriptSpeaker?
    let speakerDisplayName: String?
    let proxyDisplayName: String?
    let speakerID: UUID?
    let captureSource: MeetingCaptureSource?
    let origin: TranscriptSegmentOrigin
    let recordingID: UUID?
    let startTime: TimeInterval
    let endTime: TimeInterval
    let segmentCount: Int
    let segmentIDs: [UUID]

    static func makeRuns(from note: MeetingNote, including idsToInclude: Set<UUID>? = nil) -> [TranscriptRun] {
        var runs = [TranscriptRun]()
        var current: TranscriptSegment?
        var ids = [UUID]()
        for segment in note.transcriptSegments {
            if idsToInclude != nil && Task.isCancelled { return [] }
            if let previous = current, previous.canExtend(with: segment) {
                current?.endTime = max(previous.endTime, segment.endTime)
                ids.append(segment.id)
            } else {
                if let current, idsToInclude?.contains(current.id) != false {
                    runs.append(TranscriptRun(segment: current, in: note, ids: ids))
                }
                current = segment
                ids = [segment.id]
            }
        }
        if let current, idsToInclude?.contains(current.id) != false {
            runs.append(TranscriptRun(segment: current, in: note, ids: ids))
        }
        return runs
    }

    init(segment: TranscriptSegment, in note: MeetingNote, ids: [UUID]) {
        id = segment.id
        text = segment.text
        speaker = segment.speaker
        speakerDisplayName = note.resolvedSpeakerLabel(for: segment)
        proxyDisplayName = segment.speakerDisplayName
        speakerID = segment.speakerID
        captureSource = segment.captureSource
        origin = segment.effectiveOrigin
        recordingID = segment.recordingID
        startTime = segment.startTime
        endTime = segment.endTime
        segmentCount = ids.count
        segmentIDs = ids
    }

    var timeDescription: String {
        guard startTime.isFinite, endTime.isFinite, startTime >= 0, endTime >= startTime else {
            return "Unknown time"
        }
        let start = Self.timestamp(startTime.rounded(.down))
        let end = Self.timestamp(endTime.rounded(.up))
        return start == end ? start : "\(start)–\(end)"
    }

    var isUserSpeaker: Bool {
        speaker == .user || captureSource == .microphone
    }

    var conversationSpeakerName: String {
        speakerDisplayName ?? "Speaker"
    }

    var sourceDescription: String? {
        if speakerID == nil {
            return proxyDisplayName == nil ? nil : "Inferred"
        }
        if let proxyDisplayName, proxyDisplayName != speakerDisplayName {
            return "Source: \(proxyDisplayName)"
        }
        return nil
    }

    private static func timestamp(_ seconds: TimeInterval) -> String {
        MeetingEvidence.timestamp(seconds)
    }
}

#if DEBUG
/// Render the production seek controls at the width of a narrow inspector.
/// A silent fixture and a stationary output clock make keyboard increments
/// measurable independently of the real mixer and device checks.
struct CitationNavigationJourney: View {
    private struct Sample {
        let player: MeetingExcerptPlayer
        let owner: UUID
        let source: MeetingFollowUpSource
        let note: MeetingNote
    }

    @State private var sample: Sample?
    @State private var message: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            if let sample {
                MeetingExcerptNavigation(player: sample.player, owner: sample.owner, source: sample.source,
                                         index: 0, currentNote: { sample.note }, feedback: $message)
                Position(player: sample.player)
                Button("Restart citation") {
                    try? sample.player.play(sample.source, index: 0, note: sample.note, owner: sample.owner)
                }
                .accessibilityIdentifier("citation-restart")
            } else {
                Text(message ?? "Preparing silent citation")
            }
        }
        .frame(width: 224)
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("citation-narrow-review")
        .task {
            guard sample == nil else { return }
            let root = FileManager.default.temporaryDirectory.appendingPathComponent("CadenceCitation-" + UUID().uuidString)
            defer {
                sample?.player.stop()
                sample = nil
                try? FileManager.default.removeItem(at: root)
            }
            do {
                let store = try MeetingAudioStore(directoryURL: root)
                let noteID = UUID(), owner = UUID()
                let recorder = try store.makeRecorder(noteID: noteID, recordingID: UUID(), source: .systemAudio)
                let silence = [Float](repeating: 0, count: 16_000 * 30)
                try await recorder.append(.init(samples: silence, frameCount: silence.count, sampleRate: 16_000), level: 0)
                let file = await recorder.finish(fallbackMetrics: nil)
                var segment = TranscriptSegment(text: "Sample. Boundary.", startTime: 0, endTime: 30,
                                                origin: .final, recordingID: file.id)
                segment.audioWindows = TranscriptAudioWindow.index(
                    chunks: [("Sample.", 0), ("Boundary.", 29)], cleaned: segment.text, leadingFrames: 0,
                    processedFrames: silence.count, sampleRate: 16_000
                )
                let note = MeetingNote(id: noteID, transcriptSegments: [segment], audioRecordings: [file])
                guard let source = MeetingFollowUpSource(note: note, segmentID: segment.id) else { throw CancellationError() }
                let player = MeetingExcerptPlayer(store: store, arbiter: VoiceSessionArbiter(), start: { _, _, _ in {} })
                try player.play(source, index: 0, note: note, owner: owner)
                sample = Sample(player: player, owner: owner, source: source, note: note)
                try await Task.sleep(for: .seconds(180))
            } catch {
                if !Task.isCancelled { message = "Silent citation unavailable" }
            }
        }
    }

    private struct Position: View {
        @ObservedObject var player: MeetingExcerptPlayer
        var body: some View {
            Text(verbatim: player.owner == nil ? "Playback retired" : "Committed second " + String(Int(player.position)))
                .accessibilityIdentifier("citation-committed-position")
        }
    }
}
#endif

private struct MeetingExcerptNavigation: View {
    @ObservedObject var player: MeetingExcerptPlayer
    let owner: UUID
    let source: MeetingFollowUpSource
    let index: Int
    let currentNote: () -> MeetingNote?
    @Binding var feedback: String?
    @State private var preview: (session: UUID, seconds: TimeInterval)?

    var body: some View {
        if player.owner == owner, player.duration > 0 {
            let session = player.playbackID
            let duration = player.duration
            TimelineView(.periodic(from: .now, by: 0.25)) { _ in
                let pending = preview.flatMap { $0.session == session ? $0.seconds : nil }
                let current = min(duration, pending ?? player.position)
                VStack(alignment: .leading, spacing: 4) {
                    HStack(spacing: 8) {
                        Button { seek(player.position - 5, session: session) } label: {
                            Image(systemName: "gobackward.5")
                                .frame(width: 26, height: 26)
                                .contentShape(Rectangle())
                        }
                        .focusable(true)
                        .onKeyPress(.space, phases: .down) { key in
                            guard key.modifiers.isEmpty else { return .ignored }
                            seek(player.position - 5, session: session)
                            return .handled
                        }
                        .accessibilityLabel("Back five seconds in cited audio")
                        .accessibilityIdentifier("citation-back-five")
                        Slider(value: Binding(get: { current }, set: { seconds in
                            guard player.owner == owner, player.playbackID == session else { return }
                            preview = (session, seconds)
                        }), in: 0...duration, onEditingChanged: { editing in
                            if !editing, let preview, preview.session == session {
                                seek(preview.seconds, session: session)
                            }
                        })
                        .focusable(true)
                        .onKeyPress(keys: [.leftArrow, .rightArrow, .upArrow, .downArrow]) { key in
                            guard key.modifiers.isDisjoint(with: [.control, .option, .shift, .command]) else {
                                return .ignored
                            }
                            let forward = key.key == .rightArrow || key.key == .upArrow
                            seek(player.position + (forward ? 1 : -1), session: session)
                            return .handled
                        }
                        .accessibilityLabel("Position in cited audio")
                        .accessibilityIdentifier("citation-position")
                        .accessibilityValue("\(timestamp(current)) of \(timestamp(duration))")
                        .accessibilityAdjustableAction { direction in
                            switch direction {
                            case .increment: seek(player.position + 1, session: session)
                            case .decrement: seek(player.position - 1, session: session)
                            @unknown default: break
                            }
                        }
                        Button { seek(player.position + 5, session: session) } label: {
                            Image(systemName: "goforward.5")
                                .frame(width: 26, height: 26)
                                .contentShape(Rectangle())
                        }
                        .focusable(true)
                        .onKeyPress(.space, phases: .down) { key in
                            guard key.modifiers.isEmpty else { return .ignored }
                            seek(player.position + 5, session: session)
                            return .handled
                        }
                        .accessibilityLabel("Forward five seconds in cited audio")
                        .accessibilityIdentifier("citation-forward-five")
                    }
                    Text("\(timestamp(current)) / \(timestamp(duration)) · Cited audio")
                        .font(.caption.monospacedDigit())
                        .foregroundStyle(FlowTheme.textSecondary)
                }
                .buttonStyle(.borderless)
            }
            .id(session)
            .onDisappear { if preview?.session == session { preview = nil } }
        } else if let interruption = player.interruption, interruption.owner == owner {
            Text(interruption.reason.rawValue)
                .font(.caption)
        }
    }

    private func timestamp(_ seconds: TimeInterval) -> String {
        let whole = Int(seconds)
        return String(format: "%d:%02d", whole / 60, whole % 60)
    }

    private func seek(_ seconds: TimeInterval, session: UUID) {
        guard player.owner == owner, session == player.playbackID else { return }
        preview = nil
        guard let latest = currentNote() else {
            player.stop(owner: owner)
            feedback = "This recording is no longer available."
            return
        }
        do {
            try player.seek(to: seconds, source: source, index: index, note: latest, owner: owner, playbackID: session)
            feedback = nil
        } catch {
            feedback = "Playback stopped. Check the recording and select the passage again."
        }
    }
}

private struct MeetingFollowUpPanel: View {
    let source: MeetingFollowUpSource
    let note: MeetingNote
    let currentNote: () -> MeetingNote?
    let search: String
    @ObservedObject var player: MeetingExcerptPlayer
    @State private var playbackOwner = UUID()
    @Binding var combinedDraft: MeetingFollowUpDraft
    let onClose: () -> Void
    @State private var showAll = false
    @State private var selected: Int?
    @State private var feedback: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Label("Confirm a decision", systemImage: "text.quote")
                    .font(.headline)
                Spacer()
                Button("Close", action: onClose)
                    .buttonStyle(.borderless)
                    .accessibilityLabel("Close follow-up")
            }
            if !source.isCurrent(in: note) {
                Text("The transcript or speaker changed. Close this draft and select the passage again.")
            } else if let index = selected ?? (source.passages.count == 1 ? 0 : nil),
                      let draft = source.draft(at: index, in: note) {
                Text(verbatim: draft)
                    .textSelection(.enabled)
                    .fixedSize(horizontal: false, vertical: true)
                    .accessibilityIdentifier("meeting-follow-up-preview")
                Text("Times cover the audio window or full block. Check the quote and speaker before sharing.")
                    .font(.caption)
                    .foregroundStyle(FlowTheme.textSecondary)
                if source.excerpt(at: index, in: note) != nil {
                    let playing = player.owner == playbackOwner
                    Button {
                        if playing {
                            player.stop(owner: playbackOwner)
                        } else if let latest = currentNote() {
                            do {
                                try player.play(source, index: index, note: latest, owner: playbackOwner)
                                feedback = nil
                            } catch {
                                feedback = "Audio unavailable. Check the source and stop any recording before listening."
                            }
                        }
                    } label: {
                        Label(playing ? "Stop playback" : "Play cited audio", systemImage: playing ? "stop.fill" : "play.fill")
                    }
                    .buttonStyle(.borderless)
                    .accessibilityIdentifier("meeting-follow-up-play")
                    .onDisappear { player.stop(owner: playbackOwner) }
                    MeetingExcerptNavigation(player: player, owner: playbackOwner, source: source,
                                             index: index, currentNote: currentNote, feedback: $feedback)
                }
                let added = combinedDraft.contains(source, index: index)
                let full = combinedDraft.items.count >= MeetingFollowUpDraft.limit
                Button(added ? "Added to follow-up" : full ? "Follow-up full" : "Add to follow-up") {
                    guard let latest = currentNote(), combinedDraft.add(source, index: index, in: latest) else {
                        feedback = "Couldn’t add this passage. Check the source and selected quotes."
                        return
                    }
                    feedback = nil
                }
                .buttonStyle(.borderless)
                .disabled(added || full)
                .accessibilityHint("Collect up to six quotes from this meeting for one draft")
                .accessibilityIdentifier("meeting-follow-up-add")
                HStack {
                    if source.passages.count > 1 {
                        Button("Change passage") { selected = nil; feedback = nil }
                            .buttonStyle(.borderless)
                    }
                    Spacer()
                    MeetingInlineButton(title: combinedDraft.items.isEmpty ? "Copy draft" : "Copy this only", systemImage: "doc.on.doc", isPrimary: true,
                                        accessibilityIdentifier: "meeting-follow-up-copy") {
                        guard let latest = currentNote(), let verified = source.draft(at: index, in: latest) else {
                            feedback = "Source changed. Nothing copied."
                            return
                        }
                        let board = SystemTextPasteboardWriter()
                        let outcome = board.replaceContents(with: verified, ifUnchangedSince: board.changeCount) {
                            guard (selected ?? (source.passages.count == 1 ? 0 : nil)) == index,
                                  let live = currentNote(), let current = source.draft(at: index, in: live) else { return false }
                            return current.utf8.elementsEqual(draft.utf8) && current.utf8.elementsEqual(verified.utf8)
                        }
                        feedback = outcome == .copied ? "Draft copied." : "Copy stopped. Check the passage and clipboard."
                    }
                }
                if let feedback { Text(feedback).font(.caption) }
            } else {
                let indices = source.passageIndices(matching: showAll ? "" : search)
                Text("Choose a passage to preview. You can copy it alone or add it to a follow-up.")
                    .font(.subheadline)
                if indices.count < source.passages.count {
                    Button("Show all \(source.passages.count) passages") { showAll = true }
                        .buttonStyle(.borderless)
                }
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 8) {
                        ForEach(indices, id: \.self) { index in
                            Button { selected = index } label: {
                                Text(verbatim: source.passages[index])
                                    .multilineTextAlignment(.leading)
                                    .frame(maxWidth: .infinity, alignment: .leading)
                                    .padding(8)
                                    .background(FlowTheme.background, in: RoundedRectangle(cornerRadius: 6))
                            }
                            .buttonStyle(.cadencePlain)
                            .accessibilityHint("Use this passage in the follow-up")
                        }
                    }
                }
                .frame(height: 180)
            }
        }
        .onChange(of: search) { showAll = false }
        .onDisappear { player.stop(owner: playbackOwner) }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didResignActiveNotification)) { _ in
            player.stop(owner: playbackOwner)
        }
        .padding(14)
        .frame(maxWidth: 580, alignment: .leading)
        .background(FlowTheme.elevated, in: RoundedRectangle(cornerRadius: 10))
        .overlay(RoundedRectangle(cornerRadius: 10).stroke(FlowTheme.border, lineWidth: 1))
    }
}

private struct TranscriptRunRow: View {
    let run: TranscriptRun
    let speakers: [MeetingSpeakerIdentity]
    let highlight: String
    var isEditable = true
    let onRename: () -> Void
    let onMerge: (UUID) -> Void
    let onSplit: () -> Void
    let onAssign: () -> Void

    var body: some View {
        HStack(alignment: .top, spacing: 12) {
            if run.isUserSpeaker {
                Spacer(minLength: 72)
            }

            bubble

            if !run.isUserSpeaker {
                Spacer(minLength: 72)
            }
        }
        .frame(maxWidth: .infinity, alignment: run.isUserSpeaker ? .trailing : .leading)
        .accessibilityElement(children: .combine)
        .accessibilityLabel("\(run.conversationSpeakerName) at \(run.timeDescription)")
        .accessibilityValue(run.text)
        .accessibilityHint(run.segmentCount > 1 ? "\(run.segmentCount) repeated fragments collapsed" : "")
        .accessibilityIdentifier("transcript-run-\(run.id.uuidString)")
    }

    private var bubble: some View {
        VStack(alignment: run.isUserSpeaker ? .trailing : .leading, spacing: 4) {
            Text(run.timeDescription)
                .font(.system(size: 10.5, weight: .medium, design: .monospaced))
                .foregroundStyle(FlowTheme.textTertiary)

            VStack(alignment: .leading, spacing: 7) {
                HStack(spacing: 7) {
                    Text(run.conversationSpeakerName)
                        .font(.system(size: 10, weight: .semibold))
                        .foregroundStyle(run.isUserSpeaker ? FlowTheme.success : FlowTheme.textSecondary)
                        .padding(.horizontal, 7)
                        .padding(.vertical, 3)
                        .background((run.isUserSpeaker ? FlowTheme.successSubtle : FlowTheme.subtle), in: Capsule())

                    if let source = run.sourceDescription, source != run.conversationSpeakerName {
                        Text(source)
                            .font(.system(size: 10, weight: .semibold))
                            .foregroundStyle(FlowTheme.textTertiary)
                            .padding(.horizontal, 7)
                            .padding(.vertical, 3)
                            .background(FlowTheme.background, in: Capsule())
                    }

                    if isEditable {
                        speakerMenu
                    }

                    if run.segmentCount > 1 {
                        Text("\(run.segmentCount)x")
                            .font(.system(size: 10, weight: .semibold))
                            .foregroundStyle(FlowTheme.textTertiary)
                            .padding(.horizontal, 7)
                            .padding(.vertical, 3)
                            .background(FlowTheme.background, in: Capsule())
                    }
                }

                Text(run.text)
                    .font(.system(size: 13.5))
                    .foregroundStyle(FlowTheme.textPrimary)
                    .lineSpacing(2.5)
                    .textSelection(.enabled)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .padding(.horizontal, 13)
            .padding(.vertical, 10)
            .background(run.isUserSpeaker ? FlowTheme.successSubtle : FlowTheme.elevated, in: RoundedRectangle(cornerRadius: 8, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: 8, style: .continuous)
                    .stroke(run.isUserSpeaker ? FlowTheme.success.opacity(0.2) : FlowTheme.border, lineWidth: 1)
            )
        }
        .frame(maxWidth: 580, alignment: run.isUserSpeaker ? .trailing : .leading)
        .opacity(highlight.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || run.text.localizedCaseInsensitiveContains(highlight) ? 1 : 0.55)
    }

    @ViewBuilder
    private var speakerMenu: some View {
        Menu {
            if run.speakerID == nil {
                Button {
                    onAssign()
                } label: {
                    Label("Name speaker", systemImage: "person.badge.plus")
                }
            } else {
                Button {
                    onRename()
                } label: {
                    Label("Rename speaker", systemImage: "pencil")
                }

                Button {
                    onSplit()
                } label: {
                    Label("Split this turn", systemImage: "arrow.branch")
                }

                if !mergeTargets.isEmpty {
                    Menu("Merge into") {
                        ForEach(mergeTargets) { speaker in
                            Button(speaker.displayName) {
                                onMerge(speaker.id)
                            }
                        }
                    }
                }
            }
        } label: {
            Image(systemName: "ellipsis.circle")
                .font(.system(size: 12, weight: .semibold))
                .foregroundStyle(FlowTheme.textTertiary)
                .frame(width: 20, height: 20)
                .contentShape(Rectangle())
        }
        .menuStyle(.borderlessButton)
        .fixedSize()
        .help("Edit speaker")
        .accessibilityLabel("Edit speaker")
        .accessibilityIdentifier("transcript-speaker-menu-\(run.id.uuidString)")
    }

    private var mergeTargets: [MeetingSpeakerIdentity] {
        guard let speakerID = run.speakerID else { return [] }
        return speakers.filter { $0.id != speakerID }
    }
}

private struct MeetingFollowUpReview: View {
    @Binding var draft: MeetingFollowUpDraft
    let note: MeetingNote
    let currentNote: () -> MeetingNote?
    @ObservedObject var player: MeetingExcerptPlayer
    @State private var expanded = false
    @State private var feedback: String?

    @State private var pendingLastRemoval: UUID?
    @State private var outdatedSpeakerReview: UUID?

    private var openingField: some View {
        TextField("Opening message", text: Binding(
            get: { draft.question }, set: { draft.customOpening = $0 }
        ), axis: .vertical)
        .lineLimit(2...6)
        .textFieldStyle(.roundedBorder)
        .accessibilityLabel("Follow-up opening")
        .accessibilityIdentifier("meeting-follow-up-opening")
    }

    @ViewBuilder
    private func quoteActions(_ item: MeetingFollowUpDraft.Item) -> some View {
        if item.source.excerpt(at: item.index, in: note) != nil {
            Button(player.owner == item.id ? "Stop playback" : "Play cited audio") {
                if player.owner == item.id {
                    player.stop(owner: item.id)
                } else if let latest = currentNote() {
                    do {
                        try player.play(item.source, index: item.index, note: latest, owner: item.id)
                        feedback = nil
                    } catch {
                        feedback = "Audio unavailable. Check the source or stop recording."
                    }
                }
            }
            .onDisappear { player.stop(owner: item.id) }
        }
        if draft.items.count > 1 {
            moveButton(item, earlier: true)
            moveButton(item, earlier: false)
        }
        Button("Remove quote", role: .destructive) {
            player.stop(owner: item.id)
            if draft.items.count == 1, draft.customOpening != nil {
                pendingLastRemoval = item.id
            } else {
                draft.remove(item.id)
                feedback = nil
            }
        }
    }

    private func moveButton(_ item: MeetingFollowUpDraft.Item, earlier: Bool) -> some View {
        Button {
            draft.move(item.id, earlier: earlier)
            feedback = nil
        } label: {
            Image(systemName: earlier ? "arrow.up" : "arrow.down")
                .frame(width: 24, height: 24)
        }
        .disabled((earlier ? draft.items.first : draft.items.last)?.id == item.id)
        .accessibilityLabel(earlier ? "Move quote up" : "Move quote down")
        .help(earlier ? "Move quote up" : "Move quote down")
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Button {
                expanded.toggle()
                feedback = nil
            } label: {
                Label("Follow-up · \(draft.items.count) of \(MeetingFollowUpDraft.limit) quotes",
                      systemImage: expanded ? "chevron.down" : "chevron.up")
                    .font(.headline)
            }
            .buttonStyle(.cadencePlain)
            .accessibilityHint(expanded ? "Collapse draft" : "Review and copy selected quotes")
            .accessibilityIdentifier("meeting-combined-review")
            if expanded {
                ScrollView {
                    VStack(alignment: .leading, spacing: 10) {
                        HStack {
                            Text("Opening message").font(.subheadline.bold())
                            Spacer()
                            if draft.customOpening != nil {
                                Button("Restore question") { draft.customOpening = nil }
                                    .buttonStyle(.borderless)
                            }
                        }
                        if #available(macOS 15, *) {
                            openingField.writingToolsBehavior(.disabled)
                        } else {
                            openingField
                        }
                        ForEach(draft.items) { item in
                            Divider()
                            if let index = draft.items.firstIndex(where: { $0.id == item.id }) {
                                Text("Quote \(index + 1) of \(draft.items.count)")
                                    .font(.caption.bold())
                                    .accessibilityAddTraits(.isHeader)
                            }
                            if let quote = item.quote(in: note) {
                                Text(verbatim: quote)
                                    .fixedSize(horizontal: false, vertical: true)
                                    .textSelection(.enabled)
                            } else if let updated = item.source.updatingSpeaker(in: note),
                                      let corrected = updated.quote(at: item.index, in: note) {
                                Text(verbatim: "Previously " + item.source.attribution)
                                    .font(.caption).foregroundStyle(FlowTheme.textSecondary)
                                Text(verbatim: corrected).fixedSize(horizontal: false, vertical: true)
                                Button("Use updated speaker") {
                                    player.stop(owner: item.id)
                                    guard let latest = currentNote(),
                                          draft.acceptSpeaker(for: item.id, reviewed: updated, in: latest) else {
                                        outdatedSpeakerReview = item.id
                                        return
                                    }
                                }
                                .buttonStyle(.borderless)
                                .accessibilityIdentifier("meeting-follow-up-update-speaker")
                                if outdatedSpeakerReview == item.id {
                                    Text("Source changed again. Check the latest citation.").font(.caption)
                                }
                            } else {
                                Text("Source changed. Remove this quote and select it again.")
                                    .font(.callout.bold())
                            }
                            ViewThatFits(in: .horizontal) {
                                HStack { quoteActions(item) }
                                VStack(alignment: .leading, spacing: 8) { quoteActions(item) }
                            }
                            .buttonStyle(.borderless)
                            if item.source.excerpt(at: item.index, in: note) != nil {
                                MeetingExcerptNavigation(player: player, owner: item.id, source: item.source,
                                                         index: item.index, currentNote: currentNote, feedback: $feedback)
                            }
                        }
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                }
                .frame(height: 175)
                let preview = draft.reviewedCopy(in: note)
                Button("Copy follow-up") {
                    guard let preview else { return }
                    let result = preview.copy(using: SystemTextPasteboardWriter(),
                                              currentDraft: { draft }, currentNote: currentNote)
                    feedback = result == .copied ? "Follow-up copied." : "Copy stopped. Check the sources and clipboard."
                }
                .disabled(preview == nil)
                .accessibilityIdentifier("meeting-combined-copy")
                .onChange(of: preview) { _, _ in feedback = nil }
                if let warning = draft.openingWarning {
                    Text(warning).font(.caption)
                } else if preview == nil {
                    Text("Check changed speakers or select changed quotes again before copying.").font(.caption)
                } else if let feedback {
                    Text(feedback).font(.caption)
                }
            }
        }
        .alert("Remove the last quote?", isPresented: Binding(
            get: { pendingLastRemoval != nil }, set: { if !$0 { pendingLastRemoval = nil } }
        ), presenting: pendingLastRemoval) { id in
            Button("Remove quote and opening", role: .destructive) {
                guard draft.items.count == 1, draft.items.first?.id == id else { return }
                draft.remove(id)
            }
            Button("Cancel", role: .cancel) {}
        } message: { _ in
            Text("This will also discard the opening message you wrote.")
        }
        .onChange(of: draft.items.map(\.id)) {
            feedback = nil
            outdatedSpeakerReview = nil
        }
        .onChange(of: draft.customOpening) { feedback = nil }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didResignActiveNotification)) { _ in
            if let owner = player.owner, draft.items.contains(where: { $0.id == owner }) {
                player.stop(owner: owner)
            }
        }
        .padding(14)
        .frame(maxWidth: MeetingLayout.editorMaxWidth, alignment: .leading)
        .frame(maxWidth: .infinity)
        .background(FlowTheme.elevated)
        .overlay(alignment: .top) { Divider() }
    }
}
