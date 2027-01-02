import AppKit
import Combine
import Foundation
import OSLog
import SwiftUI
import UniformTypeIdentifiers
@preconcurrency import UserNotifications

private let preferencesLogger = Logger(
    subsystem: Bundle.main.bundleIdentifier ?? "Cadence",
    category: "Preferences"
)
private let scribeStartupLogger = Logger(
    subsystem: Bundle.main.bundleIdentifier ?? "Cadence",
    category: "ScribeStartup"
)

/// Workspace notifications arrive on the main queue. Retire sensitive state
/// in the same delivery, before an already-queued button action can run.
@MainActor
enum DesktopSessionEvents {
    static func observe(
        workspace: NotificationCenter = NSWorkspace.shared.notificationCenter,
        system: NotificationCenter = .default,
        suspend: @escaping @MainActor (Notification.Name) -> Void,
        refresh: @escaping @MainActor (Notification.Name) -> Void
    ) -> AnyCancellable {
        let events: [(NotificationCenter, Notification.Name, @MainActor (Notification.Name) -> Void)] = [
            (workspace, NSWorkspace.willSleepNotification, suspend),
            (workspace, NSWorkspace.screensDidSleepNotification, suspend),
            (workspace, NSWorkspace.sessionDidResignActiveNotification, suspend),
            // A display wake and a return from fast user switching can
            // happen while the Mac itself stays awake. Recheck the original
            // budgets and facts on each return without restarting capture.
            (workspace, NSWorkspace.didWakeNotification, refresh),
            (workspace, NSWorkspace.screensDidWakeNotification, refresh),
            (workspace, NSWorkspace.sessionDidBecomeActiveNotification, refresh),
            (system, .NSSystemClockDidChange, refresh)
        ]
        let observers = events.map { center, name, receive in
            (center, center.addObserver(forName: name, object: nil, queue: .main) { event in
                MainActor.assumeIsolated { receive(event.name) }
            })
        }
        return AnyCancellable {
            for (center, observer) in observers { center.removeObserver(observer) }
        }
    }
}

enum MenuScreen: Equatable {
    case home
    case settings
}

private extension String {
    var nilIfEmpty: String? {
        isEmpty ? nil : self
    }
}

struct ModelReadinessSummary {
    enum Tone {
        case ready
        case working
        case attention
    }

    let title: String
    let detail: String
    let tone: Tone
}

/// Keep audio-rate changes out of the app-wide publisher. Only views that
/// display elapsed capture time subscribe, and only the rounded second changes.
@MainActor
final class MeetingCaptureClock: ObservableObject {
    @Published private(set) var seconds = 0

    func update(frameCount: Int) {
        let next = max(0, Int((Double(frameCount) / 16_000).rounded()))
        if next != seconds { seconds = next }
    }

    var displayTime: String {
        seconds < 60 ? "\(seconds)s" : String(format: "%d:%02d", seconds / 60, seconds % 60)
    }
}

@MainActor
final class AppModel: ObservableObject {
    private enum PreferenceKey {
        static let whisperModel = "FlowState.whisperModel"
        static let decodingMode = "FlowState.decodingMode"
        static let fillerWordPolicy = "FlowState.fillerWordPolicy"
        static let keepContext = "FlowState.keepContext"
        static let trimSilence = "FlowState.trimSilence"
        static let normalizeAudio = "FlowState.normalizeAudio"
        static let waveformSensitivity = "Cadence.waveformSensitivity"
        static let hudPillResponse = "Cadence.debug.hudMotion.pillResponse"
        static let hudMicFadeOutDuration = "Cadence.debug.hudMotion.micFadeOutDuration"
        static let hudAppCueFadeInDuration = "Cadence.debug.hudMotion.appCueFadeInDuration"
        static let hudWaveformFadeInDuration = "Cadence.debug.hudMotion.waveformFadeInDuration"
        static let livePreviewEnabled = "FlowState.livePreviewEnabled"
        static let prepareLargeSpeechDuringPauses = "Cadence.prepareLargeSpeechDuringPauses"
        static let tapStopsOnNextKeyPress = "FlowState.tapStopsOnNextKeyPress"
        static let appAwarePolishingEnabled = "Cadence.appAwarePolishingEnabled"
        static let requireComposeCursor = "Cadence.requireComposeCursor"
        static let resolveSpokenCorrections = "Cadence.resolveSpokenCorrections"
        static let pressEnterCommandEnabled = "Cadence.pressEnterCommandEnabled"
        static let pressEnterCommandPhrase = "Cadence.pressEnterCommandPhrase"
        static let vocabularyText = "FlowState.vocabularyText"
        static let currentVocabularyEnabled = "Cadence.currentVocabularyEnabled"
        static let analyticsEnabled = "Cadence.analyticsEnabled"
        static let googleOAuthClientID = "Cadence.googleOAuthClientID"
        static let googleOAuthClientSecret = "Cadence.googleOAuthClientSecret"
        static let googleOAuthRedirectScheme = "Cadence.googleOAuthRedirectScheme"
        static let holdEnabled = "FlowState.holdEnabled"
        static let holdKeyCode = "FlowState.holdKeyCode"
        static let holdModifiers = "FlowState.holdModifiers"
        static let holdKeyDisplay = "FlowState.holdKeyDisplay"
        static let holdSidedModifierKeyCodes = "Cadence.holdSidedModifierKeyCodes"
        static let tapEnabled = "FlowState.tapEnabled"
        static let tapKeyCode = "FlowState.tapKeyCode"
        static let tapModifiers = "FlowState.tapModifiers"
        static let tapKeyDisplay = "FlowState.tapKeyDisplay"
        static let tapSidedModifierKeyCodes = "Cadence.tapSidedModifierKeyCodes"
        static let scribeEnabled = "Cadence.scribeEnabled"
        static let scribeKeyCode = "Cadence.scribeKeyCode"
        static let scribeModifiers = "Cadence.scribeModifiers"
        static let scribeKeyDisplay = "Cadence.scribeKeyDisplay"
        static let scribeSidedModifierKeyCodes = "Cadence.scribeSidedModifierKeyCodes"
        static let scribeSelectedTextContextEnabled = "Cadence.scribeSelectedTextContextEnabled"
        static let scribeGlobalWritingDefaults = "Cadence.scribeGlobalWritingDefaults"
        static let scribeScopedWritingPreferences = "Cadence.scribeScopedWritingPreferences"
        static let scribeSelectedTextContextTextEditAllowed = "Cadence.scribeSelectedTextContextTextEditAllowed"
        static let scribeSelectedTextContextDisclosureRevision = "Cadence.scribeSelectedTextContextDisclosureRevision"
        static let scribeSessionMemoryEnabled = "Cadence.scribeSessionMemoryEnabled"
        static let scribeSessionMemoryTextEditAllowed = "Cadence.scribeSessionMemoryTextEditAllowed"
        static let scribeSessionMemoryRememberExplicitFacts = "Cadence.scribeSessionMemoryRememberExplicitFacts"
        static let scribeSessionMemoryRememberChosenDrafts = "Cadence.scribeSessionMemoryRememberChosenDrafts"
        static let scribeSessionMemoryUseFactsInLocalDrafts = "Cadence.scribeSessionMemoryUseFactsInLocalDrafts"
        static let scribeSessionMemoryDisclosureRevision = "Cadence.scribeSessionMemoryDisclosureRevision"
        static let scribePersistentMemoryEnabled = "Cadence.scribePersistentMemoryEnabled"
        static let scribePersistentMemoryTextEditAllowed = "Cadence.scribePersistentMemoryTextEditAllowed"
        static let scribePersistentMemoryUseFactsInLocalDrafts = "Cadence.scribePersistentMemoryUseFactsInLocalDrafts"
        static let scribePersistentMemoryDisclosureRevision = "Cadence.scribePersistentMemoryDisclosureRevision"
        static let transcriptHistory = "FlowState.transcriptHistory"
        static let savesTranscriptHistory = "Cadence.savesTranscriptHistory"
        static let showsShortcutDock = "Cadence.showsShortcutDock"
        static let meetingCaptureSource = "Cadence.meetingCaptureSource"
        static let keptMeetingRecordingFiles = "Cadence.keptMeetingRecordingFiles.v2"
        static let appearancePreference = "Cadence.appearancePreference"
        static let firstSuccessfulDictationTracked = "Cadence.firstSuccessfulDictationTracked"
        static let didMigrateToFastDefaults = "FlowState.didMigrateToFastDefaults"
        static let didUndoLivePreviewDefault = "FlowState.didUndoLivePreviewDefault.v1"
        static let hudPosition = "Cadence.hudPosition"
    }

    private enum AnalyticsTuning {
        static let followUpWindow: TimeInterval = 10
    }

    private enum WaveformSensitivityTuning {
        static let defaultValue = 1.0
        static let closedRange = 0.1...1.6
    }

    private enum MeetingTranscriptionTuning {
        static let rollingWindowDuration: TimeInterval = 5
        static let audioStopTimeout: Duration = .seconds(8)
        static let finalizationTimeout: Duration = .seconds(45)
    }

    @Published private(set) var permissionSetup = PermissionSetupProgress()
    @Published private(set) var permissions: PermissionsSnapshot {
        didSet {
            if oldValue.microphoneGranted && !permissions.microphoneGranted {
                activeEndingCapture?.discard()
                onboardingMicrophoneMonitor.stop()
            }
            if oldValue.accessibilityGranted && !permissions.accessibilityGranted {
                scribeCoordinator.documentAccessibilityRevoked()
            }
            if systemAudioCaptureState == .starting || systemAudioCaptureState == .capturing,
               let loss = meetingCaptureSource.missingPermission(in: permissions) {
                // Stop owns teardown and drains all audio already acknowledged by
                // this segment. A restored grant never restarts capture.
                stopMeetingCapture()
                lastError = loss.localizedDescription
            }
        }
    }
    @Published private(set) var startingDictationID: String?
    @Published private(set) var state: DictationSessionState = .idle {
        didSet { refreshRecordingIndicators() }
    }
    private var pendingReviewSpeech: Task<Void, Never>?
    @Published private(set) var scribeState: ScribeSessionState = .idle {
        didSet {
            refreshRecordingIndicators()
            if oldValue != scribeState { scheduleReviewSpeech(after: oldValue) }
        }
    }
    @Published private var pausedDraftHandle: PausedDraftHandle?

    var keptComposeDraft: PausedDraftHandle? {
        guard featureFlags.scribeEnabled, scribePersistentMemoryAvailable,
              let handle = pausedDraftHandle, handle.expiresAt > Date.now else { return nil }
        switch scribeState {
        case .idle, .cancelled, .succeeded: return handle
        default: return nil
        }
    }

    func reviewKeptComposeDraft(_ handle: PausedDraftHandle) {
        Task { @MainActor [weak self] in
            guard let self, self.keptComposeDraft == handle, self.isDictationIdle,
                  self.activeScribeTriggerMode == nil else { return }
            await self.scribeCoordinator.reviewPausedDraft(requestID: handle.id, fromMenu: true)
        }
    }

    func discardKeptComposeDraft(_ handle: PausedDraftHandle) {
        guard keptComposeDraft == handle else { return }
        scribePersistentMemoryRuntime?.discardPausedDraft(requestID: handle.id)
    }
    @Published private(set) var scribeProviderReadiness: ScribeProviderReadiness = .setupRequired
    @Published private(set) var adaptiveScribeV2Availability: AdaptiveScribeAvailability = .setupRequired
    @Published private(set) var showsLegacyWritingProfileNotice = false
    @Published private(set) var requireComposeCursor = false
    @Published private(set) var composeReadingSize: ComposeReadingSize = .standard
    @Published private(set) var scribeAppAdaptationEnabled = true
    @Published private(set) var scribeSelectedTextContextPreferences: ComposeSelectedTextContextPreferences
    @Published private(set) var scribeSessionMemoryPreferences: ComposeSessionMemoryPreferences
    @Published private(set) var scribePersistentMemoryPreferences: ComposePersistentMemoryPreferences
    @Published private(set) var scribePersistentMemoryStatus: String?
    var scribePersistentMemoryAvailable: Bool {
        featureFlags.composePersistentMemoryEnabled
            && scribePersistentMemoryRuntime?.isOpen == true
    }
    @Published private(set) var projectStyles: [ComposeProjectStyle] = []
    @Published private(set) var projectStylesUnavailable = false
    @Published private(set) var endingCaptureID: UUID?
    @Published private var endingRecordingID: UUID? {
        didSet { refreshRecordingIndicators() }
    }
    var isRecordingEnding: Bool { endingRecordingID != nil }
    private var activeEndingCapture: DictationEndingRecorder?
    @Published private var checkingMicrophone = false {
        didSet { refreshRecordingIndicators() }
    }
    @Published private(set) var scribeGlobalWritingDefaults = ComposeGlobalWritingDefaults()
    @Published private(set) var scribeGlobalWritingDefaultsUnavailable = false
    @Published private(set) var scribeTextEditWritingDefaults = ComposeTextEditWritingDefaults()
    @Published private(set) var scribeTextEditWritingDefaultsUnavailable = false
    private var appRuleLibrary: ApplicationConfigurationLoadResult = .absent
    private var appRulePresets: ScribePresetCatalogStateLoadResult = .absent

    var appWritingSettings: AppWritingSettingsSnapshot {
        AppWritingSettingsSnapshot(
            adaptsCompose: scribeAppAdaptationEnabled,
            cleansDictation: transcriptionConfiguration.appAwarePolishingEnabled,
            library: appRuleLibrary, presets: appRulePresets,
            global: scribeGlobalWritingDefaultsUnavailable ? .init() : scribeGlobalWritingDefaults,
            textEdit: scribeTextEditWritingDefaultsUnavailable ? .init() : scribeTextEditWritingDefaults
        )
    }

    var scribeTextEditWritingDefaultsSupersededByProfile: Bool {
        let application = InstalledApplicationDescriptor(
            bundleURL: URL(fileURLWithPath: "/System/Applications/TextEdit.app"),
            bundleIdentifier: ScribeTextEditDocumentIdentityAdapter.bundleIdentifier,
            displayName: "TextEdit", version: nil, build: nil,
            isInstalled: true, isRunning: false
        )
        return ScribeGuidanceResolver.resolve(
            application: .exact(application),
            adaptationEnabled: scribeAppAdaptationEnabled,
            configurationLoadResult: applicationConfigurationStore.load(),
            presetState: ScribePresetCatalogStateStore(defaults: defaults).load()
        ).resolutionSource == .configuredApplication
    }
    @Published private(set) var writingEnvironmentPreferenceState: WritingEnvironmentPreferenceLoadResult = .absent
    @Published var isScribeProviderSetupPresented = false
    @Published private(set) var hudState = HUDState.idle
    @Published private(set) var dictationDestination: DictationDestinationPrompt?
    @Published private var historyRetention: TranscriptHistoryRetention
    private var dictationPermit: (session: String, permit: UUID?)?
    private var temporaryExpiry: Task<Void, Never>?
    var savesTranscriptHistory: Bool { historyRetention.isEnabled }
    var temporaryTranscriptID: UUID? { historyRetention.temporary?.id }
    var temporaryDeliveryNotice: DictationDeliveryNotice? { historyRetention.temporary?.notice }

    func temporaryTranscriptText(_ id: UUID) -> String? {
        historyRetention.words(for: id)
    }
    @Published private var dictationOriginal: DictationOriginal?
    private var originalExpiry: Task<Void, Never>?
    private(set) var transcriptHistoryRevision = UUID()
    @Published private var historyArchive: TranscriptHistoryArchive {
        didSet {
            transcriptHistoryRevision = UUID()
            if transcriptCopyFeedback.isActive {
                transcriptCopyFeedbackTask?.cancel()
                transcriptCopyFeedbackTask = nil
                transcriptCopyFeedback = TranscriptCopyFeedback()
            }
        }
    }
    var transcriptHistory: [TranscriptHistoryItem] { historyArchive.items }
    private var historyStorageBaseline: Data?
    @Published private(set) var unsavedHistoryIDs = Set<UUID>()
    @Published private(set) var historyWriteWarning: String?
    var historySavingUnavailable: Bool { historyArchive.unreadable || historyWriteWarning != nil }
    var historyStorageNotice: String? {
        if let historyWriteWarning { return historyWriteWarning }
        guard historyArchive.unreadable else { return nil }
        return "Cadence couldn’t safely open saved history. The original is unchanged. New entries last until you quit. Export them to keep a copy."
    }
    @Published private(set) var pendingMeetingSaves: [MeetingStore.PendingSave] = []
    @Published private(set) var meetingStorageNotice: String?
    @Published private(set) var unsavedMeetingNoteIDs = Set<UUID>()
    // A search result belongs to one publication, including byte-only edits
    // that compare equal under Swift's canonical Unicode comparison.
    private(set) var meetingNotesRevision: UInt64 = 0
    @Published private(set) var meetingNotes: [MeetingNote] {
        didSet { meetingNotesRevision &+= 1 }
    }
    @Published private(set) var selectedMeetingNoteID: UUID?
    @Published private(set) var keptOrphanedRecordings: [OrphanedMeetingRecording] = []
    private var conflictingRecoveryIDs = Set<UUID>()
    private var reviewedRecoveryFiles: [String: MeetingAudioStore.RecoveryFile] = [:]
    @Published private(set) var recordingRecoveryNotice: String?
    @Published private(set) var recoverableOrphanedRecordings: [OrphanedMeetingRecording] = []
    @Published private(set) var systemAudioCaptureState: SystemAudioCaptureState = .idle
    let meetingCaptureClock = MeetingCaptureClock()
    private(set) var systemAudioCaptureLevel = 0.0
    private(set) var systemAudioCapturedFrameCount = 0 {
        didSet { meetingCaptureClock.update(frameCount: systemAudioCapturedFrameCount) }
    }
    @Published private(set) var meetingCaptureSource: MeetingCaptureSource
    @Published private(set) var googleCalendarConnectionState: GoogleCalendarConnectionState
    @Published private(set) var upcomingCalendarMeetings: [GoogleCalendarEvent]
    @Published private(set) var detectedCalendarMeeting: GoogleCalendarEvent? {
        didSet {
            if oldValue != detectedCalendarMeeting { retireCalendarReminder() }
        }
    }
    @Published private(set) var showsCalendarReminderTitles = false
    @Published private(set) var calendarReminderScope = UUID()
    @Published private(set) var isRefreshingCalendar = false
    @Published private(set) var isConnectingGoogleCalendar = false
    @Published private(set) var googleOAuthClientID: String
    @Published private(set) var googleOAuthClientSecret: String
    @Published private(set) var googleOAuthRedirectScheme: String
    @Published private(set) var livePreviewConfirmedText = ""
    @Published private(set) var livePreviewUnconfirmedText = ""
    @Published private(set) var lastError: String?
    @Published private(set) var shortcutValidationMessage: String?
    @Published private(set) var transcriptCopyFeedback = TranscriptCopyFeedback()
    private var transcriptCopyFeedbackTask: Task<Void, Never>?
    @Published private(set) var backendDescription = "Loading transcription backend"
    @Published private(set) var lastVocabularyChange: VocabularyChange?
    @Published private(set) var transcriptionConfiguration: TranscriptionConfiguration
    @Published private(set) var analyticsEnabled: Bool
    @Published private(set) var showsShortcutDock: Bool
    @Published private(set) var dictationActivationSoundEnabled: Bool
    @Published private(set) var dictationCompletionSoundEnabled: Bool
    @Published private(set) var waveformSensitivity: Double
    @Published private(set) var hudMotionTuning: HUDMotionTuning
    @Published private(set) var appearancePreference: AppearancePreference
    @Published private(set) var personalizationLibrary: PersonalizationLibrary
    @Published private(set) var personalizationSaveWarning: String?
    @Published private(set) var spokenShortcutsEnabled: Bool
    @Published private(set) var onboardingProgress: OnboardingProgress
    @Published private(set) var hudVisibility: HUDVisibilityState
    @Published var menuScreen: MenuScreen = .home
    @Published private(set) var installedApplications: [InstalledApplicationDescriptor] = []
    @Published private(set) var settingsPresentationState: SettingsPresentationState
    @Published private(set) var applicationConfigurations: [ApplicationConfiguration] = []

    @Published private(set) var holdToTalkBinding: HotkeyBinding
    @Published private(set) var tapToStartStopBinding: HotkeyBinding
    @Published private(set) var scribeBinding: HotkeyBinding
    @Published private(set) var shortcutReceipts = [HotkeyAction: ShortcutReceiptState]()
    @Published private(set) var shortcutReconnectNotice: String?
    let featureFlags: CadenceFeatureFlags

    private let permissionsService: PermissionsService
    private var permissionRefreshBurstGeneration = 0
    private let permissionSetupMonitor = PermissionSetupMonitor()
    private let hotkeyService: HotkeyService
    private let speechModelEngine: WhisperKitTranscriptionEngine
    private let coordinator: DictationCoordinator
    private let scribeContextService: ScribeContextService
    private let scribeCoordinator: ScribeCoordinator
    private let scribeScreenDraftReviewController: ComposeScreenDraftReviewController
    var dictationTimings: DictationTimingBuffer { coordinator.timingBuffer }
    let scribePerformanceSamples: ScribePerformanceSampleBuffer
    private let scribePerformanceRecorder: ScribePerformanceRecorder
    private let scribeSelectedTextContextController: ComposeSelectedTextContextController
    private let scribeSessionMemoryConsentController: ComposeSessionMemoryConsentController
    private let scribeSessionMemoryContextController: ComposeSessionMemoryContextController?
    private let scribePersistentMemoryRuntime: ComposePersistentMemoryRuntime?
    private let scribeTranscriptionEngine: TranscriptionEngine
    private let scribeProviderV2Controller: ScribeProviderV2Controller
    private let scribeProviderRuntime: ScribeProviderRuntime
    private let scribeProviderV2ConnectionManager: ScribeProviderV2ConnectionManager
    private let scribeProviderSetupSession: ScribeProviderSetupSession
    private let scribeModelCatalogService: ScribeModelCatalogService
    private let scribeConsentAuthority: ScribeProviderConsentAuthority
    private let adaptiveScribeLiveReaderService: AdaptiveScribeLiveReaderService
    private let adaptiveScribeReaderMonitor: AdaptiveScribeReaderMonitor
    private let writingEnvironmentStore: WritingEnvironmentStore
    private let settingsPresentationStore: SettingsPresentationStore
    private let applicationConfigurationStore: ApplicationConfigurationStore
    private let applicationConfigurationWriter: ApplicationConfigurationWriter
    private let installedApplicationSnapshotStore: InstalledApplicationCatalogSnapshotStore
    private let installedApplicationCatalogService: InstalledApplicationCatalogService
    private let installedApplicationLifecycleSource: WorkspaceInstalledApplicationLifecycleSource
    private let scribeDiagnosticsService: ScribeDiagnosticsService
    private var diagnosticsClearRevision = UUID()
    private var isClearingDiagnostics = false
    private let scribePanelWindowController = ScribePanelWindowController()
    private let scribeNotchWindowController = ScribeNotchWindowController()
    private let voiceSessionArbiter: VoiceSessionArbiter
    let onboardingMicrophoneMonitor: OnboardingMicrophoneMonitor
    private let hudController: HUDWindowController
    private let hudVisibilityController: HUDVisibilityController
    private var scribeReplacementCompleted = false
    private var hidesHUDForComposedDraftDiscard = false
    @Published private var activeScribeTriggerMode: DictationTriggerMode?
    @Published private var scribeStartup: (id: UUID, task: Task<Void, Never>)?
    private var isScribeReRecording = false
    private var scribeShortcutReleasePending = false
    private var interruptedScribeRefinement: ScribeRefinementInterruption?
    private var scribeRecoveryApplication: ApplicationProcessIdentity?
    private var awaitingScribeWaveform = false
    private var scribeAudioLevel = 0.0
    private var scribeWaveformLevels = Array(repeating: 0.0, count: 16)
    private let focusedApplicationSource: WorkspaceFocusedApplicationSource
    private let focusedApplicationMonitor: FocusedApplicationMonitor
    private let applicationTargetAuthority: ApplicationTargetAuthority
    private let applicationIconResolver: ApplicationIconResolver
    private let applicationPresentationArbiter: ApplicationPresentationArbiter
    private let selectionCaptureService: SelectionCaptureService
    private var dictionaryFeedbackTask: Task<Void, Never>?
    private let feedbackService: SoundFeedbackService
    private let analytics: AnalyticsService
    private let mainWindowController = MainWindowController()
    private let meetingStore: MeetingStore
    private let meetingAudioStore: MeetingAudioStore
    let meetingExcerptPlayer: MeetingExcerptPlayer
    private let systemAudioCaptureService: SystemAudioCaptureServing
    private let meetingMicrophoneCaptureService: AudioCaptureServing
    private var meetingTranscriptionService: MeetingRollingTranscriptionService
    private let meetingFinalTranscriptionService: MeetingFinalTranscriptionService
    private let meetingSummaryService: MeetingSummaryService
    private let googleCalendarService: GoogleCalendarService
    private let calendarEventCacheStore: CalendarEventCacheStore
    private let meetingDetectionService = MeetingDetectionService()
    private var googleCalendarConfiguration: GoogleCalendarOAuthConfiguration?
    private let defaults: UserDefaults
    private let personalizationStore: PersonalizationStore
    private let onboardingProgressStore: OnboardingProgressStore
    private var cancellables = Set<AnyCancellable>()
    private var installedApplicationIconSnapshot = InstalledApplicationCatalogSnapshot.empty
    private var transcriptionConfigurationTask: Task<Void, Never>?
    private var lastTrackedCorrectionTranscriptID: UUID?
    private var lastTrackedCorrectionSessionID: String?
    @Published private var meetingMicrophoneCaptureActive = false {
        didSet { refreshRecordingIndicators() }
    }
    @Published private var meetingSystemAudioCaptureActive = false {
        didSet { refreshRecordingIndicators() }
    }
    struct PausedMeeting: Equatable {
        let noteID: UUID
        let recordingID: UUID
        let source: MeetingCaptureSource
    }
    @Published private(set) var pausedMeeting: PausedMeeting?
    @Published private(set) var isFinishingMeetingSegment = false
    private var activeMeetingCaptureNoteID: UUID?
    private var activeMeetingRecordingID: UUID?
    private var activeMeetingAudioRecorder: MeetingAudioRecorder?
    private var activeMeetingCaptureChunkQueue: MeetingCaptureChunkQueue?
    @Published private var activeMeetingCaptureStartedAt: Date?
    private var meetingLiveWorker: Task<Void, Never>?
    private var meetingMeterTask: Task<Void, Never>?
    private var meetingCaptureStartTask: Task<Void, Never>?
    private var meetingCaptureStopTask: Task<Void, Never>?
    private var meetingVoiceSessionLease: VoiceSessionLease?
    private var calendarDetectionTimer: Timer?
    private var calendarGeneration = UUID()
    private var calendarSignInTask: Task<Void, Never>?
    private var calendarRefreshTask: Task<[GoogleCalendarEvent], Error>?
    private var promptedCalendarEvents: [String: Date] = [:]
    private var calendarReminderID: String?
    #if DEBUG
    private var hudMotionPreviewTask: Task<Void, Never>?
    let recordingJourney: RecordingJourney?
    #endif

    init() {
        #if DEBUG
        let defaults = ScribeLaunchFixtures.runtimeDefaults()
        let recordingJourney = RecordingJourney.requested()
        self.recordingJourney = recordingJourney
        #else
        let defaults = UserDefaults.standard
        #endif
        #if DEBUG
        ScribeLaunchFixtures.apply(to: defaults)
        #endif
        let featureFlags = CadenceFeatureFlags.resolve(defaults: defaults)
        let hudVisibilityController = HUDVisibilityController(
            store: HUDVisibilityStore(defaults: defaults)
        )
        let initialHoldBinding = AppModel.loadBinding(defaults: defaults, action: .holdToTalk)
        let initialTapBinding = AppModel.loadBinding(defaults: defaults, action: .tapToStartStop)
        var initialScribeBinding = AppModel.loadBinding(defaults: defaults, action: .scribe)
        if !featureFlags.scribeEnabled {
            initialScribeBinding.isEnabled = false
        }
        self.defaults = defaults
        self.featureFlags = featureFlags
        self.hudVisibilityController = hudVisibilityController
        self.hudVisibility = hudVisibilityController.state
        self.selectionCaptureService = SelectionCaptureService()
        let initialTranscriptionConfiguration = AppModel.loadConfiguration(defaults: defaults)
        self.transcriptionConfiguration = initialTranscriptionConfiguration
        let analyticsEnabled = defaults.bool(forKey: PreferenceKey.analyticsEnabled)
        let showsShortcutDock = (defaults.object(forKey: PreferenceKey.showsShortcutDock) as? Bool) ?? true
        let dictationActivationSoundEnabled = DictationSoundFeedbackPreference.loadActivation(from: defaults)
        let dictationCompletionSoundEnabled = DictationSoundFeedbackPreference.loadCompletion(from: defaults)
        let waveformSensitivity = Self.loadWaveformSensitivity(defaults: defaults)
        let hudMotionTuning = Self.loadHUDMotionTuning(defaults: defaults)
        let appearancePreference = Self.loadAppearancePreference(defaults: defaults)
        let personalizationStore = PersonalizationStore(defaults: defaults)
        let onboardingProgressStore = OnboardingProgressStore(defaults: defaults)
        let onboardingProgress = onboardingProgressStore.load()
        self.analyticsEnabled = analyticsEnabled
        self.showsShortcutDock = showsShortcutDock
        self.dictationActivationSoundEnabled = dictationActivationSoundEnabled
        self.dictationCompletionSoundEnabled = dictationCompletionSoundEnabled
        self.waveformSensitivity = waveformSensitivity
        self.hudMotionTuning = hudMotionTuning
        self.appearancePreference = appearancePreference
        self.personalizationStore = personalizationStore
        self.personalizationLibrary = personalizationStore.load()
        self.spokenShortcutsEnabled = personalizationStore.areSpokenShortcutsEnabled()
        self.onboardingProgressStore = onboardingProgressStore
        self.onboardingProgress = onboardingProgress
        self.meetingCaptureSource = AppModel.loadMeetingCaptureSource(defaults: defaults)
        let googleOAuthClientID = AppModel.loadGoogleOAuthClientID(defaults: defaults)
        let googleOAuthClientSecret = AppModel.loadGoogleOAuthClientSecret(defaults: defaults)
        let googleOAuthRedirectScheme = AppModel.loadGoogleOAuthRedirectScheme(defaults: defaults)
        let googleCalendarConfiguration = AppModel.makeGoogleCalendarConfiguration(
            clientID: googleOAuthClientID,
            clientSecret: googleOAuthClientSecret,
            redirectScheme: googleOAuthRedirectScheme
        )
        #if DEBUG
        let googleCalendarService = recordingJourney.map { JourneyCalendar(id: $0.id).service() } ?? GoogleCalendarService()
        let calendarEventCacheStore = CalendarEventCacheStore(
            directoryURL: recordingJourney?.meetingDirectory.appendingPathComponent("Calendar", isDirectory: true)
        )
        #else
        let googleCalendarService = GoogleCalendarService()
        let calendarEventCacheStore = CalendarEventCacheStore()
        #endif
        self.googleOAuthClientID = googleOAuthClientID
        self.googleOAuthClientSecret = googleOAuthClientSecret
        self.googleOAuthRedirectScheme = googleOAuthRedirectScheme
        self.googleCalendarConfiguration = googleCalendarConfiguration
        self.googleCalendarService = googleCalendarService
        self.calendarEventCacheStore = calendarEventCacheStore
        let connection = featureFlags.granolaEnabled
            ? googleCalendarService.connectionState(configuration: googleCalendarConfiguration) : .disconnected
        self.googleCalendarConnectionState = connection
        self.upcomingCalendarMeetings = calendarEventCacheStore.currentEvents(for: connection)?
            .map { $0.presented(in: connection.cacheScope) } ?? []
        self.detectedCalendarMeeting = nil
        self.analytics = AnalyticsService(isEnabled: analyticsEnabled)
        self.holdToTalkBinding = initialHoldBinding
        self.tapToStartStopBinding = initialTapBinding
        self.scribeBinding = initialScribeBinding
        self.historyRetention = TranscriptHistoryRetention(
            enabled: defaults.object(forKey: PreferenceKey.savesTranscriptHistory) as? Bool ?? true
        )
        let storedHistory = defaults.object(forKey: PreferenceKey.transcriptHistory)
        self.historyStorageBaseline = storedHistory as? Data
        if let storedHistory, !(storedHistory is Data) {
            self.historyArchive = TranscriptHistoryArchive(items: [], unreadable: true)
        } else {
            self.historyArchive = TranscriptHistoryArchive(data: storedHistory as? Data)
        }
        // Creating an app model must not require writable meeting storage.
        // Resolve the durable location without creating it for a disabled feature.
        let support = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Library/Application Support")
        #if DEBUG
        let root = recordingJourney?.meetingDirectory ?? support.appendingPathComponent("Cadence", isDirectory: true)
        #else
        let root = support.appendingPathComponent("Cadence", isDirectory: true)
        #endif
        let meetingStore = MeetingStore(deferredDirectory: root.appendingPathComponent("MeetingNotes", isDirectory: true))
        let meetingAudioStore = MeetingAudioStore(deferredDirectory: root.appendingPathComponent("MeetingAudio", isDirectory: true))
        self.meetingStore = meetingStore
        self.meetingAudioStore = meetingAudioStore
        var pendingSaves: [MeetingStore.PendingSave] = []
        var loadedMeetingNotes: [MeetingNote] = []
        var reviewFiles = [String: MeetingAudioStore.RecoveryFile]()
        var keptOrphans = [OrphanedMeetingRecording]()
        var visibleRecoverableOrphans: [OrphanedMeetingRecording] = []
        var storageMessage: String?
        var unsavedRecoveryIDs = Set<UUID>()
        if featureFlags.granolaEnabled {
            do {
                let result = try meetingStore.loadNotesWithDiagnostics()
                pendingSaves = result.pendingSaves
                loadedMeetingNotes = result.notes
                if result.deferredFileCount > 0 || !result.quarantinedFiles.isEmpty {
                    // An unread note may still own a recording. Never offer its
                    // audio for disposal when the inventory is incomplete.
                    storageMessage = result.deferredFileCount > 0
                        ? "Some notes are unavailable, quarantined or from a newer version. Audio recovery is paused to protect their recordings."
                        : Self.meetingQuarantineMessage(count: result.quarantinedFiles.count) + " Audio recovery is paused."
                } else {
                    // Recreating a missing folder would turn an unavailable
                    // volume into an apparently empty, authoritative scan.
                    if !result.notes.contains(where: { !$0.effectiveAudioRecordings.isEmpty }) {
                        try meetingAudioStore.prepareDirectory()
                    }
                    let recovery = meetingAudioStore.recover(notes: result.notes)
                    guard recovery.inventoryComplete else { throw MeetingAudioStoreError.incompleteRecording }
                    self.conflictingRecoveryIDs = recovery.conflictingRecordingIDs
                    loadedMeetingNotes = recovery.notes
                    for (original, recovered) in zip(result.notes, recovery.notes) where original != recovered {
                        do { try meetingStore.save(recovered) }
                        catch { unsavedRecoveryIDs.insert(recovered.id) }
                    }
                    // UUID-only reminders from older versions cannot establish
                    // which file was reviewed. Leave them intact for downgrade.
                    let kept = Set(defaults.stringArray(forKey: PreferenceKey.keptMeetingRecordingFiles) ?? [])
                    for orphan in recovery.recoverableOrphans {
                        let file = meetingAudioStore.recoveryFile(for: orphan)
                        reviewFiles[orphan.fileName] = file
                        if let file, !recovery.conflictingRecordingIDs.contains(orphan.id), kept.contains(file.keepKey) {
                            keptOrphans.append(orphan)
                        } else {
                            visibleRecoverableOrphans.append(orphan)
                        }
                    }
                    let currentKeys = keptOrphans.compactMap { reviewFiles[$0.fileName]?.keepKey }
                    if Set(currentKeys) != kept {
                        defaults.set(currentKeys, forKey: PreferenceKey.keptMeetingRecordingFiles)
                    }
                }
            } catch {
                storageMessage = "Meeting storage is unavailable. Check disk space and folder access, then reopen Cadence. Dictation remains available."
            }
        }
        self.pendingMeetingSaves = pendingSaves
        self.meetingStorageNotice = storageMessage
        self.unsavedMeetingNoteIDs = unsavedRecoveryIDs
        self.meetingNotes = loadedMeetingNotes
        self.selectedMeetingNoteID = loadedMeetingNotes.first?.id
        self.recoverableOrphanedRecordings = visibleRecoverableOrphans
        self.reviewedRecoveryFiles = reviewFiles
        self.keptOrphanedRecordings = keptOrphans
        let idleMicrophoneEngine = IdleMicrophoneEngine()
        #if DEBUG
        self.systemAudioCaptureService = recordingJourney?.systemAudio ?? (SystemAudioCaptureService() as any SystemAudioCaptureServing)
        self.meetingMicrophoneCaptureService = JourneyMeetingLoad.current
            ?? (recordingJourney?.audio as (any AudioCaptureServing)?)
            ?? AudioCaptureService(idleEngine: idleMicrophoneEngine)
        if recordingJourney != nil, JourneyMeetingLoad.current == nil {
            self.meetingFinalTranscriptionService = MeetingFinalTranscriptionService(
                audioStore: meetingAudioStore, makeEngine: { JourneySpeech() }
            )
        } else {
            self.meetingFinalTranscriptionService = MeetingFinalTranscriptionService(audioStore: meetingAudioStore)
        }
        #else
        self.systemAudioCaptureService = SystemAudioCaptureService()
        self.meetingMicrophoneCaptureService = AudioCaptureService(idleEngine: idleMicrophoneEngine)
        self.meetingFinalTranscriptionService = MeetingFinalTranscriptionService(audioStore: meetingAudioStore)
        #endif
        self.meetingTranscriptionService = Self.makeMeetingTranscriptionService()
        self.meetingSummaryService = MeetingSummaryService()

        let permissionsService = PermissionsService()
        self.permissionsService = permissionsService
        self.permissions = permissionsService.snapshot()
        let selectedTextContextPreferences = ComposeSelectedTextContextPreferences(
            isEnabled: (defaults.object(forKey: PreferenceKey.scribeSelectedTextContextEnabled) as? Bool) ?? false,
            textEditAllowed: (defaults.object(forKey: PreferenceKey.scribeSelectedTextContextTextEditAllowed) as? Bool) ?? false,
            disclosureRevision: (defaults.object(forKey: PreferenceKey.scribeSelectedTextContextDisclosureRevision) as? Int) ?? 0
        )
        self.scribeSelectedTextContextPreferences = selectedTextContextPreferences
        let savedMemoryDisclosureRevision =
            (defaults.object(forKey: PreferenceKey.scribeSessionMemoryDisclosureRevision) as? Int) ?? 0
        let memoryConsentIsCurrent =
            savedMemoryDisclosureRevision == ComposeSessionMemoryPreferences.currentDisclosureRevision
        let sessionMemoryPreferences = ComposeSessionMemoryPreferences(
            isEnabled: memoryConsentIsCurrent
                && ((defaults.object(forKey: PreferenceKey.scribeSessionMemoryEnabled) as? Bool) ?? false),
            textEditAllowed: memoryConsentIsCurrent
                && ((defaults.object(forKey: PreferenceKey.scribeSessionMemoryTextEditAllowed) as? Bool) ?? false),
            rememberExplicitFacts: memoryConsentIsCurrent
                && ((defaults.object(forKey: PreferenceKey.scribeSessionMemoryRememberExplicitFacts) as? Bool) ?? false),
            rememberChosenDrafts: memoryConsentIsCurrent
                && ((defaults.object(forKey: PreferenceKey.scribeSessionMemoryRememberChosenDrafts) as? Bool) ?? false),
            useFactsInLocalDrafts: memoryConsentIsCurrent
                && ((defaults.object(forKey: PreferenceKey.scribeSessionMemoryUseFactsInLocalDrafts) as? Bool) ?? false),
            disclosureRevision: ComposeSessionMemoryPreferences.currentDisclosureRevision
        )
        self.scribeSessionMemoryPreferences = sessionMemoryPreferences
        let persistentDisclosureRevision =
            (defaults.object(forKey: PreferenceKey.scribePersistentMemoryDisclosureRevision) as? Int) ?? 0
        let persistentConsentIsCurrent =
            persistentDisclosureRevision == ComposePersistentMemoryPreferences.currentDisclosureRevision
        let persistentMemoryPreferences = ComposePersistentMemoryPreferences(
            isEnabled: persistentConsentIsCurrent
                && ((defaults.object(forKey: PreferenceKey.scribePersistentMemoryEnabled) as? Bool) ?? false),
            textEditAllowed: persistentConsentIsCurrent
                && ((defaults.object(forKey: PreferenceKey.scribePersistentMemoryTextEditAllowed) as? Bool) ?? false),
            useFactsInLocalDrafts: persistentConsentIsCurrent
                && ((defaults.object(forKey: PreferenceKey.scribePersistentMemoryUseFactsInLocalDrafts) as? Bool) ?? false),
            acceptedDisclosureRevision: persistentDisclosureRevision
        )
        self.scribePersistentMemoryPreferences = persistentMemoryPreferences
        self.scribePersistentMemoryStatus = nil
        let sessionMemoryConsentController = ComposeSessionMemoryConsentController(
            preferences: sessionMemoryPreferences,
            enabled: { featureFlags.composeMemoryEnabled && featureFlags.composeAdaptersEnabled }
        )
        self.scribeSessionMemoryConsentController = sessionMemoryConsentController
        do { self.projectStyles = try ComposeProjectStyleStore(defaults: defaults).load() }
        catch { self.projectStylesUnavailable = true }
        do {
            self.scribeGlobalWritingDefaults = try ComposeGlobalWritingDefaultsStore(defaults: defaults, key: PreferenceKey.scribeGlobalWritingDefaults).load()
        } catch { self.scribeGlobalWritingDefaultsUnavailable = true }
        do {
            self.scribeTextEditWritingDefaults = try ComposeTextEditWritingDefaultsStore(
                archive: .init(defaults: defaults, key: PreferenceKey.scribeScopedWritingPreferences)
            ).load()
        } catch { self.scribeTextEditWritingDefaultsUnavailable = true }
        let selectedTextContextController = ComposeSelectedTextContextController(
            preferences: featureFlags.effectiveSelectedTextPreferences(selectedTextContextPreferences),
            permissions: {
                ScribeContextPlatformPermissions(
                    accessibility: permissionsService.coreSnapshot(screenRecordingGranted: false).accessibilityGranted,
                    screenRecording: false
                )
            }
        )
        self.scribeSelectedTextContextController = selectedTextContextController

        let hudController = HUDWindowController(
            defaults: defaults,
            appearancePreference: appearancePreference
        )
        hudController.viewModel.setMotionTuning(hudMotionTuning)
        self.hudController = hudController
        let focusedApplicationSource = WorkspaceFocusedApplicationSource()
        let focusedApplicationMonitor = FocusedApplicationMonitor(
            source: focusedApplicationSource,
            cadenceBundleIdentifiers: ["com.darshshah.Cadence", "com.darshshah.Cadence.debug"]
        )
        let applicationTargetAuthority = ApplicationTargetAuthority(monitor: focusedApplicationMonitor)
        let applicationIconResolver = ApplicationIconResolver()
        let applicationPresentationArbiter = ApplicationPresentationArbiter(
            resolver: applicationIconResolver
        )
        self.focusedApplicationSource = focusedApplicationSource
        self.focusedApplicationMonitor = focusedApplicationMonitor
        self.applicationTargetAuthority = applicationTargetAuthority
        self.applicationIconResolver = applicationIconResolver
        self.applicationPresentationArbiter = applicationPresentationArbiter
        let transcriptionEngine = WhisperKitTranscriptionEngine(startup: .dictation)
        self.speechModelEngine = transcriptionEngine
        let scribeTranscriptionEngine = WhisperKitTranscriptionEngine(isComposeEngine: true, dictationSource: transcriptionEngine)
        let audioCaptureService = AudioCaptureService(spokenInput: true, idleEngine: idleMicrophoneEngine)
        let scribeAudioCaptureService = AudioCaptureService(spokenInput: true, idleEngine: idleMicrophoneEngine)
        let scribeProvider = Self.makeScribeProvider()
        let legacyScribeProvider: (any ScribeProvider)?
        #if DEBUG
        legacyScribeProvider = ScribeLaunchFixtures.disablesLegacyProvider
            ? nil
            : scribeProvider
        #else
        legacyScribeProvider = scribeProvider
        #endif
        let scribeConfigurationStore = ScribeProviderConfigurationStore(defaults: defaults)
        let scribeProviderLibraryStore = ScribeProviderLibraryStore(defaults: defaults)
        #if DEBUG
        let (scribeCredentialVault, scribeTransport) = ScribeLaunchFixtures.providerDependencies()
        #else
        let scribeCredentialVault = KeychainScribeCredentialVault()
        let scribeTransport = ScribeHTTPTransport()
        #endif
        let scribeCleanupLedgerStore = ScribeCredentialCleanupLedgerStore(defaults: defaults)
        let scribeProviderRuntime = ScribeProviderRuntime(
            libraryStore: scribeProviderLibraryStore,
            legacyStore: scribeConfigurationStore,
            ledgerStore: scribeCleanupLedgerStore,
            vault: scribeCredentialVault,
            transport: scribeTransport,
            legacyLocalProvider: legacyScribeProvider
        )
        let scribeProviderV2Controller = scribeProviderRuntime.controller
        let scribeProviderV2ConnectionManager = scribeProviderRuntime.manager
        let scribeProviderSetupSession = scribeProviderRuntime.setupSession
        let scribeModelCatalogService = scribeProviderRuntime.modelCatalog
        let scribeConsentAuthority = scribeProviderRuntime.consentAuthority
        let writingEnvironmentStore = WritingEnvironmentStore(defaults: defaults)
        let settingsPresentationStore = SettingsPresentationStore(defaults: defaults)
        let settingsPresentationState: SettingsPresentationState
        switch settingsPresentationStore.loadNormalizingCategories(
            scribeEnabled: featureFlags.scribeEnabled,
            granolaEnabled: featureFlags.granolaEnabled
        ) {
        case let .valid(state):
            settingsPresentationState = state
        case .absent:
            settingsPresentationState = .init(selectedCategory: .general, isAdvancedExpanded: false)
        case .rejected:
            // A stale presentation preference must never disable Scribe or the
            // rest of Settings. It is safe to discard and start at General.
            settingsPresentationStore.clear()
            settingsPresentationState = .init(selectedCategory: .general, isAdvancedExpanded: false)
        }
        let applicationConfigurationStore = ApplicationConfigurationStore(defaults: defaults)
        let applicationConfigurationWriter = ApplicationConfigurationWriter(store: applicationConfigurationStore)
        let installedApplicationSnapshotStore = InstalledApplicationCatalogSnapshotStore()
        let rememberedApplicationURLs: Set<URL>
        if case let .valid(library) = applicationConfigurationStore.load() {
            rememberedApplicationURLs = Set(library.configurations.map(\.application.lastKnownBundleURL))
        } else {
            rememberedApplicationURLs = []
        }
        let installedApplicationCatalogService = InstalledApplicationCatalogService(
            cadenceBundleIdentifiers: ["com.darshshah.Cadence", "com.darshshah.Cadence.debug"],
            currentBundleURL: Bundle.main.bundleURL,
            snapshotStore: installedApplicationSnapshotStore,
            rememberedURLs: rememberedApplicationURLs
        )
        let installedApplicationLifecycleSource = WorkspaceInstalledApplicationLifecycleSource()
        let scribeDiagnosticsService = ScribeDiagnosticsService()
        let migrationResult = try? AdaptiveScribeMigrationService(
            defaults: defaults,
            personalizationStore: personalizationStore
        ).migrate(
            scribeEnabled: initialScribeBinding.isEnabled,
            legacyLocalAvailable: legacyScribeProvider?.capabilities.contains(.semanticGeneration) == true,
            providerConfiguration: scribeConfigurationStore.load()
        )
        let v2MigrationResult = try? AdaptiveScribeMigrationService(
            defaults: defaults,
            personalizationStore: personalizationStore
        ).migrateV2Domains(
            providerConfiguration: scribeConfigurationStore.load(),
            writingEnvironmentPreferences: writingEnvironmentStore.load()
        )
        let adaptiveScribeFeatureGateStore = AdaptiveScribeFeatureGateStore(defaults: defaults)
        if v2MigrationResult != nil {
            try? adaptiveScribeFeatureGateStore.promoteMigrationBaselineIfScribeEnabled(
                featureFlags.scribeEnabled
            )
        }
        let adaptiveScribeLiveReaderService = AdaptiveScribeLiveReaderService(
            providerStore: scribeProviderLibraryStore,
            applicationStore: applicationConfigurationStore,
            presetStore: ScribePresetCatalogStateStore(defaults: defaults),
            settingsStore: SettingsPresentationStore(defaults: defaults),
            featureGateStore: adaptiveScribeFeatureGateStore,
            markerStore: AdaptiveScribeMigrationMarkerStore(defaults: defaults),
            polishedDictationRuntimeAvailable: true
        )
        let adaptiveScribeReaderMonitor = AdaptiveScribeReaderMonitor(
            defaults: defaults,
            readerService: adaptiveScribeLiveReaderService
        )
        let textInsertionService = TextInsertionService()
        let voiceSessionArbiter = VoiceSessionArbiter()
        self.voiceSessionArbiter = voiceSessionArbiter
        self.meetingExcerptPlayer = MeetingExcerptPlayer(store: meetingAudioStore, arbiter: voiceSessionArbiter)
        self.onboardingMicrophoneMonitor = OnboardingMicrophoneMonitor(
            captureService: AudioCaptureService(idleEngine: idleMicrophoneEngine), sessionArbiter: voiceSessionArbiter
        )
        #if DEBUG
        self.scribeTranscriptionEngine = recordingJourney?.engine ?? (scribeTranscriptionEngine as any TranscriptionEngine)
        #else
        self.scribeTranscriptionEngine = scribeTranscriptionEngine
        #endif
        self.scribeProviderV2Controller = scribeProviderV2Controller
        self.scribeProviderRuntime = scribeProviderRuntime
        self.scribeProviderV2ConnectionManager = scribeProviderV2ConnectionManager
        self.scribeProviderSetupSession = scribeProviderSetupSession
        self.scribeModelCatalogService = scribeModelCatalogService
        self.scribeConsentAuthority = scribeConsentAuthority
        self.adaptiveScribeLiveReaderService = adaptiveScribeLiveReaderService
        self.adaptiveScribeReaderMonitor = adaptiveScribeReaderMonitor
        self.writingEnvironmentStore = writingEnvironmentStore
        self.settingsPresentationStore = settingsPresentationStore
        self.settingsPresentationState = settingsPresentationState
        self.applicationConfigurationStore = applicationConfigurationStore
        self.applicationConfigurationWriter = applicationConfigurationWriter
        let appRules = applicationConfigurationStore.load()
        self.appRuleLibrary = appRules
        self.appRulePresets = ScribePresetCatalogStateStore(defaults: defaults).load()
        if case let .valid(library) = appRules {
            self.applicationConfigurations = library.configurations
        }
        self.installedApplicationSnapshotStore = installedApplicationSnapshotStore
        self.installedApplicationCatalogService = installedApplicationCatalogService
        self.installedApplicationLifecycleSource = installedApplicationLifecycleSource
        self.scribeDiagnosticsService = scribeDiagnosticsService
        self.scribeProviderReadiness = scribeProviderV2Controller.readiness
        self.adaptiveScribeV2Availability = v2MigrationResult == nil
            ? .setupRequired
            : adaptiveScribeLiveReaderService.load().scribeAvailability
        self.showsLegacyWritingProfileNotice = migrationResult?.shouldShowLegacyProfileNotice ?? false
        self.scribeAppAdaptationEnabled = (
            defaults.object(forKey: AdaptiveScribeMigrationService.adaptationEnabledKey) as? Bool
        ) ?? true
        self.writingEnvironmentPreferenceState = writingEnvironmentStore.load()
        let hotkeyService = HotkeyService(
            bindings: Self.currentHotkeyBindings(
                hold: initialHoldBinding,
                tap: initialTapBinding,
                scribe: initialScribeBinding
            )
        )
        self.hotkeyService = hotkeyService

        let feedbackService = SoundFeedbackService(
            isActivationEnabled: dictationActivationSoundEnabled,
            isCompletionEnabled: dictationCompletionSoundEnabled
        )
        self.feedbackService = feedbackService

        let standardDictation = DictationCoordinator(
            hotkeyService: hotkeyService,
            permissionsService: permissionsService,
            audioCaptureService: audioCaptureService,
            transcriptionEngine: transcriptionEngine,
            textInsertionService: textInsertionService,
            hudController: hudController,
            analytics: analytics,
            feedbackService: feedbackService,
            sessionArbiter: voiceSessionArbiter,
            targetAuthority: applicationTargetAuthority,
            personalizationStore: personalizationStore,
            waveformSensitivity: waveformSensitivity
        )
        #if DEBUG
        self.coordinator = recordingJourney?.makeDictation(
            arbiter: voiceSessionArbiter, defaults: defaults, hud: hudController,
            hotkeys: hotkeyService, personalization: personalizationStore
        ) ?? standardDictation
        #else
        self.coordinator = standardDictation
        #endif
        let scribeContextService = ScribeContextService(targetAuthority: applicationTargetAuthority)
        self.scribeContextService = scribeContextService
        let requireCursor = defaults.bool(forKey: PreferenceKey.requireComposeCursor)
        self.requireComposeCursor = requireCursor
        self.composeReadingSize = .stored(in: defaults)
        scribeContextService.requiresOriginalCursor = requireCursor
        let scribePerformanceSamples = ScribePerformanceSampleBuffer()
        let scribePerformanceRecorder = ScribePerformanceRecorder(sink: scribePerformanceSamples)
        self.scribePerformanceSamples = scribePerformanceSamples
        self.scribePerformanceRecorder = scribePerformanceRecorder
        let standardCoordinator = ScribeCoordinator(
            audioCaptureService: scribeAudioCaptureService,
            recordingPermissions: permissionsService,
            transcriptionEngine: scribeTranscriptionEngine,
            provider: scribeProvider,
            providerActionResolver: { try await scribeProviderV2Controller.actionForNewRequest() },
            contextService: scribeContextService,
            sessionArbiter: voiceSessionArbiter,
            selectedTextContext: selectedTextContextController,
            personalizationStore: personalizationStore,
            applicationGuidanceResolver: { target, signature in
                let descriptor = InstalledApplicationDescriptor(
                    bundleURL: target.process.bundleURL,
                    bundleIdentifier: target.process.bundleIdentifier,
                    displayName: target.displayName
                        ?? target.process.bundleURL.deletingPathExtension().lastPathComponent,
                    version: nil,
                    build: nil,
                    isInstalled: true,
                    isRunning: true
                )
                return ScribeGuidanceResolver.resolve(
                    application: .exact(descriptor),
                    adaptationEnabled: (
                        defaults.object(
                            forKey: AdaptiveScribeMigrationService.adaptationEnabledKey
                        ) as? Bool
                    ) ?? true,
                    configurationLoadResult: applicationConfigurationStore.load(),
                    presetState: ScribePresetCatalogStateStore(defaults: defaults).load(),
                    targetSignature: signature
                )
            },
            writingEnvironmentPreferences: { writingEnvironmentStore.load() },
            globalWritingDefaults: {
                (try? ComposeGlobalWritingDefaultsStore(defaults: defaults, key: PreferenceKey.scribeGlobalWritingDefaults).load()) ?? .init()
            },
            applicationWritingDefaults: { target in
                (try? ComposeTextEditWritingDefaultsStore(
                    archive: .init(defaults: defaults, key: PreferenceKey.scribeScopedWritingPreferences)
                ).values(for: target)) ?? []
            },
            adaptationEnabled: {
                (defaults.object(forKey: AdaptiveScribeMigrationService.adaptationEnabledKey) as? Bool) ?? true
            },
            providerDispatchAuthorization: { action in
                guard adaptiveScribeReaderMonitor.authorizeProviderDispatch() else { return false }
                return await scribeProviderV2Controller.authorizeDispatch(action.actionIdentity)
            },
            performanceRecorder: scribePerformanceRecorder,
            transcriptionConfiguration: initialTranscriptionConfiguration
        )
        #if DEBUG
        let scribeCoordinator = recordingJourney?.makeCoordinator(
            arbiter: voiceSessionArbiter, personalization: personalizationStore,
            performance: scribePerformanceRecorder, configuration: initialTranscriptionConfiguration
        ) ?? standardCoordinator
        #else
        let scribeCoordinator = standardCoordinator
        #endif
        self.scribeCoordinator = scribeCoordinator
        let screenConsent = ComposeScreenContextConsentController(
            actionIsCurrent: { [weak scribeCoordinator] id in
                scribeCoordinator?.screenContextReviewCandidate?.request.id == id
            },
            captureIsCurrent: { [weak scribeCoordinator] capture in
                scribeCoordinator?.screenContextReviewCandidate?.capture == capture
            },
            providerIsCurrent: { [weak scribeCoordinator] binding in
                guard let action = scribeCoordinator?.screenContextReviewCandidate?.providerAction else {
                    return false
                }
                return action.actionIdentity == binding.actionIdentity
                    && action.destination.recipientOrigin == binding.recipientOrigin
                    && action.destination.disclosureVersion == binding.providerDisclosureRevision
            }
        )
        let screenPicker = SystemComposeScreenWindowPicker(
            enabled: { featureFlags.composeContextEnabled },
            currentActionID: { [weak scribeCoordinator] in
                scribeCoordinator?.screenContextReviewCandidate?.request.id
            },
            currentCapture: { [weak scribeCoordinator] in
                scribeCoordinator?.screenContextReviewCandidate?.capture
            }
        )
        let screenPermissions: @MainActor () -> ScribeContextPlatformPermissions = {
            let snapshot = permissionsService.snapshot()
            return .init(
                accessibility: snapshot.accessibilityGranted,
                screenRecording: snapshot.screenRecordingGranted
            )
        }
        let screenAction = ComposeScreenContextActionController(
            picker: screenPicker,
            policy: { [weak scribeCoordinator] in
                guard let candidate = scribeCoordinator?.screenContextReviewCandidate else {
                    return .init()
                }
                return screenConsent.policy(
                    actionID: candidate.request.id, capture: candidate.capture
                )
            },
            permissions: screenPermissions,
            actionIsCurrent: { [weak scribeCoordinator] id in
                scribeCoordinator?.screenContextReviewCandidate?.request.id == id
            },
            captureIsCurrent: { [weak scribeCoordinator] capture in
                scribeCoordinator?.screenContextReviewCandidate?.capture == capture
            },
            focusedWindowFrame: { capture in
                try scribeContextService.pinnedWindowFrame(for: capture)
            },
            targetIsCurrent: { capture in
                (try? scribeContextService.verifyTargetAllowingComposeReviewFocus(for: capture)) == true
            }
        )
        self.scribeScreenDraftReviewController = ComposeScreenDraftReviewController(
            consent: screenConsent, screen: screenAction,
            candidateIsCurrent: { [weak scribeCoordinator] candidate in
                scribeCoordinator?.screenContextReviewIsCurrent(candidate) == true
            },
            authorizeProviderDispatch: { [weak scribeCoordinator] candidate in
                await scribeCoordinator?.authorizeScreenContextProviderDispatch(candidate) == true
            },
            permissions: screenPermissions
        )
        let sessionMemoryContextController = try? ComposeSessionMemoryContextController(
            consent: sessionMemoryConsentController,
            enabled: { featureFlags.composeMemoryEnabled && featureFlags.composeAdaptersEnabled },
            permissions: {
                ScribeContextPlatformPermissions(
                    accessibility: permissionsService.coreSnapshot(screenRecordingGranted: false).accessibilityGranted,
                    screenRecording: false
                )
            },
            actionIsCurrent: { [weak scribeCoordinator] actionID in
                scribeCoordinator?.activeRequestID == actionID
            },
            targetIsCurrent: { capture in
                capture.recognitionSignature?.role == "AXTextArea"
                    && (try? scribeContextService.verifyTargetAllowingComposeReviewFocus(for: capture)) == true
            }
        )
        self.scribeSessionMemoryContextController = sessionMemoryContextController
        scribeCoordinator.installSessionMemoryContext(sessionMemoryContextController)

        // Constructing this owner is inert. Only a previously confirmed choice
        // may reopen an existing domain; a new key/domain requires the explicit
        // Settings confirmation action below.
        let persistentMemoryRuntime: ComposePersistentMemoryRuntime?
        do {
            guard let bundleID = Bundle.main.bundleIdentifier,
                  let support = FileManager.default.urls(
                    for: .applicationSupportDirectory, in: .userDomainMask
                  ).first else {
                throw ComposePersistentMemoryRuntimeError.unavailable
            }
            let directory = support.appendingPathComponent("Cadence", isDirectory: true)
                .appendingPathComponent("PersistentMemory", isDirectory: true)
                .appendingPathComponent(bundleID, isDirectory: true)
            let domain = try ScribePersistentMemoryDomainStore(
                directoryURL: directory, applicationBundleIdentifier: bundleID
            )
            let consent = ComposePersistentMemoryConsentController(
                preferences: persistentMemoryPreferences,
                enabled: { featureFlags.composePersistentMemoryEnabled }
            )
            persistentMemoryRuntime = try ComposePersistentMemoryRuntime(
                consent: consent, domainStore: domain,
                adapter: ScribeTextEditDocumentIdentityAdapter(),
                enabled: { featureFlags.composePersistentMemoryEnabled },
                permissions: {
                    ScribeContextPlatformPermissions(
                        accessibility: permissionsService.coreSnapshot(
                            screenRecordingGranted: false
                        ).accessibilityGranted,
                        screenRecording: false
                    )
                },
                actionIsCurrent: { [weak scribeCoordinator] actionID in
                    scribeCoordinator?.activeRequestID == actionID
                },
                targetIsCurrent: { capture in
                    capture.recognitionSignature?.role == "AXTextArea"
                        && (try? scribeContextService.verifyTargetAllowingComposeReviewFocus(for: capture)) == true
                },
                onInvalidated: { [weak scribeCoordinator] in
                    scribeCoordinator?.persistentMemoryDidInvalidate()
                }
            )
        } catch {
            persistentMemoryRuntime = nil
            if persistentMemoryPreferences.isEnabled {
                scribePersistentMemoryStatus = "Saved memory is unavailable on this Mac."
            }
        }
        self.scribePersistentMemoryRuntime = persistentMemoryRuntime
        scribeCoordinator.installPersistentMemoryContext(persistentMemoryRuntime)
        if featureFlags.composePersistentMemoryEnabled,
           persistentMemoryPreferences.permitsTextEditRetention,
           let persistentMemoryRuntime {
            do {
                if try !persistentMemoryRuntime.openExisting() {
                    scribePersistentMemoryStatus = "Saved memory could not be opened. No new store was created."
                }
            } catch {
                scribePersistentMemoryStatus = "Saved memory could not be opened. Existing data was preserved."
            }
        }

        #if DEBUG
        // This runner owns a synthetic source and a private recording store.
        // Do not start desktop observers, shortcuts, permission prompts or UI.
        if ScribeLaunchFixtures.offscreenReview {
            precondition(hotkeyService.isIsolatedFromDesktop && recordingJourney?.meetingReview == true)
            return
        }
        if let load = JourneyMeetingLoad.current {
            precondition(hotkeyService.isIsolatedFromDesktop)
            Task { @MainActor in await load.run(model: self, arbiter: self.voiceSessionArbiter) }
            return
        }
        #endif

        focusedApplicationMonitor.onChange = { [weak self] identity in
            self?.coordinator.observedForeground(identity)
            applicationPresentationArbiter.updateLive(identity)
        }
        focusedApplicationMonitor.onLaunch = { processIdentifier, bundleURL in
            applicationIconResolver.invalidate(
                processIdentifier: processIdentifier,
                bundleURL: bundleURL
            )
        }
        focusedApplicationMonitor.onTermination = { identity, processIdentifier, bundleURL, launchDate in
            if let identity {
                applicationIconResolver.invalidate(identity: identity)
            } else {
                applicationIconResolver.invalidate(
                    processIdentifier: processIdentifier,
                    bundleURL: bundleURL
                )
            }
            applicationPresentationArbiter.markTerminated(
                identity: identity,
                processIdentifier: processIdentifier,
                bundleURL: bundleURL,
                launchDate: launchDate
            )
        }
        applicationPresentationArbiter.onChange = { presentation in
            hudController.viewModel.applyApplicationPresentation(presentation)
        }
        coordinator.onTargetPin = { capture, name in
            applicationPresentationArbiter.pin(capture, displayName: name)
        }
        coordinator.onTargetClear = { id in
            applicationPresentationArbiter.clearPin(id)
        }
        scribeCoordinator.onTargetPin = { capture, name in
            applicationPresentationArbiter.pin(capture, displayName: name)
        }
        scribeCoordinator.onTargetClear = { id in
            applicationPresentationArbiter.clearPin(id)
        }

        adaptiveScribeReaderMonitor.onInvalidation = { [weak self] in
            self?.invalidateAdaptiveScribeRuntime()
        }
        if featureFlags.scribeEnabled {
            adaptiveScribeReaderMonitor.start()
        }
        focusedApplicationMonitor.start()
        installedApplicationSnapshotStore.onPublish = { [weak self] snapshot in
            self?.handleInstalledApplicationSnapshot(snapshot)
        }
        applyAppearancePreference()
        bindCoordinator()
        bindHUDVisibility()
        bindScribeCoordinator()
        bindHotkeyDiagnostics()
        onboardingMicrophoneMonitor.$isListening.removeDuplicates()
            .sink { [weak self] active in self?.checkingMicrophone = active }
            .store(in: &cancellables)
        bindPermissionRefresh()
        AppDelegate.openMainWindow = { [weak self] in
            #if DEBUG
            guard !ScribeLaunchFixtures.usesNotchPresentation else { return }
            #endif
            self?.showMainWindow()
        }
        AppDelegate.shutdownApplicationServices = { [weak self] in
            self?.coordinator.keepPendingDictation()
            installedApplicationLifecycleSource.stop()
            focusedApplicationMonitor.stop()
            applicationPresentationArbiter.stop()
            Task { await installedApplicationCatalogService.stop() }
        }
        showMainWindow()
        #if DEBUG
        presentScribeLaunchFixtureIfNeeded()
        #endif
        // Local speech startup is independent of writing providers, the
        // installed-app catalog and calendar access. Start it immediately.
        Task {
            await applyTranscriptionConfiguration(prewarm: false)
            #if DEBUG
            guard !ScribeLaunchFixtures.usesIsolatedRuntimeStorage else { return }
            #endif
            await warmBackend()
        }
        Task {
            if featureFlags.scribeEnabled {
                await scribeDiagnosticsService.load()
                try? await scribeProviderV2Controller.reconcileAtStartup()
                scribeProviderReadiness = scribeProviderV2Controller.readiness
            }
            await installedApplicationCatalogService.start(
                lifecycleSource: installedApplicationLifecycleSource
            )
            await refreshPermissions()
            if featureFlags.granolaEnabled {
                await refreshTodayTomorrowCalendarEvents()
            }
        }
        Task { @MainActor [weak self] in
            try? await Task.sleep(for: .milliseconds(350))
            #if DEBUG
            guard !ScribeLaunchFixtures.usesNotchPresentation else { return }
            #endif
            guard self?.mainWindowController.hasVisibleWindow != true else { return }
            self?.showMainWindow()
        }
        if featureFlags.granolaEnabled {
            startCalendarDetectionLoop()
        }
        analytics.track(
            "app_launched",
            properties: [
                "model": transcriptionConfiguration.model.rawValue,
                "decoding": transcriptionConfiguration.decodingMode.rawValue
            ]
        )
    }

    var menuBarSymbolName: String {
        switch state {
        case .idle:
            return "waveform.and.mic"
        case .listening:
            return "mic.fill"
        case .finalizing:
            return "ellipsis.message.fill"
        case .inserting:
            return "keyboard.fill"
        case .error(let message):
            return HUDContentSizing.feedback(for: message).symbol
        }
    }

    // The name, spoken announcement and both floating surfaces share the
    // same live source. Do not infer device activity from a saved note.
    private var recordingIndicator: RecordingIndicator? {
        if let secondary = RecordingIndicator.supplemental(
            ending: isRecordingEnding, checking: checkingMicrophone,
            microphone: meetingMicrophoneCaptureActive, systemAudio: meetingSystemAudioCaptureActive
        ) { return secondary }
        if case .listening = scribeState {
            if scribeCoordinator.isRefining { return .revision }
            if scribeCoordinator.isRecordingMemoryCommand { return .memoryCommand }
            if scribeCoordinator.isTranscriptOnly { return .transcriptOnly }
            return .compose
        }
        return state == .listening ? .dictation : nil
    }

    var recordingActivity: String? { recordingIndicator?.title }
    private var displayedRecording: RecordingIndicator?

    private func refreshRecordingIndicators() {
        #if DEBUG
        // Real capture always keeps the bar, notch and spoken indicators.
        guard JourneyMeetingLoad.current == nil else { return }
        #endif
        let next = recordingIndicator
        guard displayedRecording != next else { return }
        let previous = displayedRecording
        displayedRecording = next
        hudController.setSupplementalRecording(next?.barTitle != nil ? next : nil)
        scribeNotchWindowController.setRecordingIndicator(next)
        guard NSWorkspace.shared.isVoiceOverEnabled else { return }
        let stopped = previous == .microphoneCheck ? "Microphone check stopped" : "Recording stopped"
        NSAccessibility.post(element: NSApp as Any, notification: .announcementRequested,
                             userInfo: [.announcement: next?.title ?? stopped,
                                        .priority: NSAccessibilityPriorityLevel.high.rawValue])
    }

    private func scheduleReviewSpeech(after previous: ScribeSessionState) {
        pendingReviewSpeech?.cancel()
        pendingReviewSpeech = nil
        guard NSWorkspace.shared.isVoiceOverEnabled else { return }
        let updated: Bool
        if case .reviewing = previous { updated = previous.requestID == scribeState.requestID }
        else { updated = false }
        guard let message = ScribeReviewSpeech.message(
            for: scribeState, updatedDraft: updated, transcriptOnly: scribeCoordinator.isTranscriptOnly,
            hasRecoveryWords: scribeCoordinator.literalRecoveryTranscript?.isEmpty == false,
            literalCount: scribeCoordinator.exactLiterals.count,
            uncertainInsertion: scribeCoordinator.insertionOutcomeUncertain,
            emptySpeech: scribeCoordinator.failure == .transcriptionEmpty,
            noMicrophoneSignal: scribeCoordinator.failure == .noMicrophoneSignal
        ) else { return }
        // Let the recording-stop cue and window handoff finish. A newer state
        // retires this announcement without retaining either session snapshot.
        pendingReviewSpeech = Task { @MainActor [weak self] in
            try? await Task.sleep(for: .milliseconds(950))
            guard !Task.isCancelled, let self, self.interruptedScribeRefinement == nil,
                  !self.isActivelyRecording, NSWorkspace.shared.isVoiceOverEnabled else { return }
            NSAccessibility.post(element: NSApp as Any, notification: .announcementRequested,
                                 userInfo: [.announcement: message,
                                            .priority: NSAccessibilityPriorityLevel.high.rawValue])
        }
    }

    var isActivelyRecording: Bool { recordingActivity != nil }

    var localRecordingActions: [LocalRecordingMenuAction] {
        guard featureFlags.scribeEnabled else { return [] }
        return LocalRecordingMenuAction.available(
            in: scribeState,
            canStart: isDictationIdle && voiceSessionArbiter.activeKind == nil
                && activeScribeTriggerMode == nil && !isScribeReRecording && !scribeCoordinator.isPreparingPausedReview,
            localRecording: activeScribeTriggerMode == .tapToStartStop,
            memoryAvailable: scribePersistentMemoryAvailable,
            starting: scribeStartup?.id
        )
    }

    func saveProjectStyles(_ styles: [ComposeProjectStyle], replacing expected: [ComposeProjectStyle]) throws {
        try ComposeProjectStyleStore(defaults: defaults).save(styles, replacing: expected)
        projectStyles = styles
        projectStylesUnavailable = false
    }

    func reloadProjectStyles() {
        do {
            projectStyles = try ComposeProjectStyleStore(defaults: defaults).load()
            projectStylesUnavailable = false
        } catch {
            projectStyles = []
            projectStylesUnavailable = true
        }
    }

    func recordWithProjectStyle(_ style: ComposeProjectStyle) {
        guard localRecordingActions.contains(.recordWords) else { return }
        reloadProjectStyles()
        guard projectStyles.contains(style) else { return }
        beginScribe(triggerMode: .tapToStartStop, project: style.choices)
    }

    func performLocalRecordingAction(_ action: LocalRecordingMenuAction) {
        guard localRecordingActions.contains(action) else { return }
        switch action {
        case .recordWords:
            beginScribe(triggerMode: .tapToStartStop, mode: .wordsOnly)
        case .recordMemory:
            beginScribe(triggerMode: .tapToStartStop, mode: .savedMemory)
        case let .cancelStart(id):
            guard let startup = scribeStartup, startup.id == id else { return }
            #if DEBUG
            recordingJourney?.retired = action
            #endif
            startup.task.cancel()
        case let .stop(id):
            stopScribeRecording(expectedRequestID: id)
        }
    }

    var activeShortcutSummary: String {
        currentHotkeyBindings
            .filter(\.isEnabled)
            .map { "\($0.action.displayName): \($0.shortcut.displayName)" }
            .joined(separator: " • ")
    }

    var scribeProviderStatus: String {
        scribeProviderReadiness.statusText(
            configuredKind: configuredScribeProviderKind,
            onDeviceUnavailableReason: OnDeviceScribeService.unavailableReason
        )
    }

    var scribeReadiness: ScribeReadiness {
        let capabilities: ScribeProviderCapabilities
        if case .ready = scribeProviderReadiness {
            capabilities = [.semanticGeneration, .cancellation]
        } else {
            capabilities = []
        }
        return ScribeReadiness(
            privacyMode: Self.scribePrivacyMode,
            providerCapabilities: capabilities,
            permissionsGranted: permissions.allRequiredGranted
        )
    }

    var isOnboardingPresented: Bool {
        !onboardingProgress.isComplete && !onboardingProgress.wasSkipped
    }

    @discardableResult
    func savePersonalShortcut(_ shortcut: PersonalShortcut, replacing original: PersonalShortcut?) -> Bool {
        guard let next = personalizationLibrary.editingShortcut(shortcut, replacing: original) else {
            personalizationSaveWarning = shortcut.isValid
                ? "This shortcut changed. Review the latest version before saving."
                : "Shortcut name and replacement text are required."
            return false
        }
        return persistPersonalizationLibrary(next)
    }

    func setSpokenShortcutsEnabled(_ enabled: Bool) {
        guard spokenShortcutsEnabled != enabled else { return }
        spokenShortcutsEnabled = enabled
        personalizationStore.setSpokenShortcutsEnabled(enabled)
    }

    @discardableResult
    func deletePersonalShortcut(_ original: PersonalShortcut) -> Bool {
        let matches = personalizationLibrary.shortcuts.indices.filter {
            personalizationLibrary.shortcuts[$0].id == original.id
        }
        guard matches.count == 1, let index = matches.first,
              personalizationLibrary.shortcuts[index].matchesEditSource(original) else {
            personalizationSaveWarning = "This shortcut changed. Check the latest version before deleting it."
            return false
        }
        var next = personalizationLibrary
        next.shortcuts.remove(at: index)
        return persistPersonalizationLibrary(next)
    }

    @discardableResult
    func saveWritingStyleProfile(_ profile: WritingStyleProfile, replacing original: WritingStyleProfile?) -> Bool {
        guard let next = personalizationLibrary.editingProfile(profile, replacing: original) else {
            personalizationSaveWarning = "Check the profile name and make sure the saved version hasn’t changed."
            return false
        }
        return persistPersonalizationLibrary(next)
    }

    func setWritingStyleProfileEnabled(id: UUID, enabled: Bool) {
        var next = personalizationLibrary
        guard let index = next.styleProfiles.firstIndex(where: { $0.id == id }) else { return }
        next.styleProfiles[index].isEnabled = enabled
        persistPersonalizationLibrary(next)
    }

    func deleteWritingStyleProfile(id: UUID) {
        var next = personalizationLibrary
        next.styleProfiles.removeAll { $0.id == id }
        persistPersonalizationLibrary(next)
    }

    var availableOnboardingSteps: [OnboardingStep] {
        OnboardingStep.availableSteps(scribeEnabled: featureFlags.scribeEnabled)
    }

    var currentOnboardingStep: OnboardingStep {
        let storedStep = onboardingProgress.currentStep
        if availableOnboardingSteps.contains(storedStep) {
            return storedStep
        }
        let storedIndex = OnboardingStep.allCases.firstIndex(of: storedStep) ?? 0
        return availableOnboardingSteps.first {
            (OnboardingStep.allCases.firstIndex(of: $0) ?? 0) > storedIndex
        } ?? .ready
    }

    var currentOnboardingVisibleIndex: Int {
        availableOnboardingSteps.firstIndex(of: currentOnboardingStep) ?? 0
    }

    func advanceOnboarding() {
        let nextVisibleIndex = currentOnboardingVisibleIndex + 1
        guard nextVisibleIndex < availableOnboardingSteps.count else {
            completeOnboarding()
            return
        }
        let nextStep = availableOnboardingSteps[nextVisibleIndex]
        onboardingProgress.stepIndex = OnboardingStep.allCases.firstIndex(of: nextStep) ?? 0
        saveOnboardingProgress()
    }

    func moveBackInOnboarding() {
        let previousVisibleIndex = currentOnboardingVisibleIndex - 1
        guard previousVisibleIndex >= 0 else { return }
        let previousStep = availableOnboardingSteps[previousVisibleIndex]
        onboardingProgress.stepIndex = OnboardingStep.allCases.firstIndex(of: previousStep) ?? 0
        saveOnboardingProgress()
    }

    func skipOnboarding() {
        onboardingProgress.wasSkipped = true
        saveOnboardingProgress()
    }

    func completeOnboarding() {
        onboardingProgress.stepIndex = OnboardingStep.allCases.count - 1
        onboardingProgress.isComplete = true
        onboardingProgress.wasSkipped = false
        saveOnboardingProgress()
    }

    func replayOnboarding() {
        onboardingProgress = .fresh
        saveOnboardingProgress()
    }

    func resumeOnboarding() {
        guard !onboardingProgress.isComplete else { return }
        onboardingProgress.wasSkipped = false
        saveOnboardingProgress()
    }

    private func saveOnboardingProgress() {
        do {
            try onboardingProgressStore.save(onboardingProgress)
        } catch {
            lastError = "Cadence could not save onboarding progress on this Mac."
        }
    }

    @discardableResult
    private func persistPersonalizationLibrary(_ next: PersonalizationLibrary) -> Bool {
        do {
            try personalizationStore.save(next, replacing: personalizationLibrary)
            personalizationLibrary = next
            personalizationSaveWarning = nil
            return true
        } catch PersonalizationStore.UpdateError.changed {
            personalizationSaveWarning = "Settings changed outside this window. Your saved shortcuts and profiles were left alone. Reopen Cadence to load the latest settings."
        } catch PersonalizationStore.UpdateError.unreadable {
            personalizationSaveWarning = "Cadence can’t read the saved shortcuts and profiles. The original data was left alone."
        } catch {
            personalizationSaveWarning = "Cadence couldn’t confirm the save. Check your shortcuts and profiles before trying again."
        }
        return false
    }

    var primaryTriggerMode: DictationTriggerMode {
        if tapToStartStopBinding.isEnabled, !holdToTalkBinding.isEnabled {
            return .tapToStartStop
        }
        return .holdToTalk
    }

    var hotkeyConflictMessage: String? {
        let enabled = currentHotkeyBindings.filter(\.isEnabled)
        for index in enabled.indices {
            for otherIndex in enabled.indices where otherIndex > index {
                if enabled[index].shortcut.conflicts(with: enabled[otherIndex].shortcut) {
                    return "\(enabled[index].action.displayName) and \(enabled[otherIndex].action.displayName) need different shortcuts."
                }
            }
        }
        return nil
    }

    var setupProgressLabel: String {
        let completed = [permissions.microphoneGranted, permissions.accessibilityGranted, permissions.inputMonitoringGranted]
            .filter { $0 }
            .count
        return "\(completed)/3 permissions ready"
    }

    var setupSummaryTitle: String {
        permissions.allRequiredGranted ? "Mac setup complete" : "Finish setup"
    }

    var setupSummaryDetail: String {
        if permissions.allRequiredGranted {
            return "Cadence has microphone, accessibility, and shortcut access."
        }

        let missing = missingPermissionNames
        if missing.count == 1, let item = missing.first {
            return "Grant \(item.lowercased()) to start dictating anywhere."
        }
        return "Grant \(missing.joined(separator: ", ").lowercased()) to finish setup."
    }

    var modelReadinessSummary: ModelReadinessSummary {
        if installingSpeechModel == transcriptionConfiguration.model.recognitionModel {
            return ModelReadinessSummary(title: "Preparing speech model",
                                         detail: "Follow the download in Writing Style.", tone: .working)
        }

        let lowercasedSummary = backendDescription.lowercased()
        if backendDescription.hasPrefix("Set up ") || lowercasedSummary.contains("speech model unavailable") {
            let name = transcriptionConfiguration.model.recognitionModel.displayName
            return ModelReadinessSummary(
                title: "Set up \(name)",
                detail: "Open Writing Style to check for model files or download them.",
                tone: .attention
            )
        }
        let modelName = transcriptionConfiguration.model.recognitionModel.displayName

        if lowercasedSummary.contains("loading transcription backend") {
            return ModelReadinessSummary(title: "Checking speech model", detail: "Looking for files on this Mac.", tone: .working)
        }

        if lowercasedSummary.contains("ready to load") {
            return ModelReadinessSummary(
                title: "Loading \(transcriptionConfiguration.model.recognitionModel.displayName)",
                detail: "The speech model is on this Mac. You can start dictating while it loads.",
                tone: .working
            )
        }

        if lowercasedSummary.contains("unavailable") {
            return ModelReadinessSummary(
                title: "Model setup needs attention",
                detail: "Cadence could not prepare the selected model yet.",
                tone: .attention
            )
        }

        if lowercasedSummary.contains("download") || lowercasedSummary.contains("prepare") {
            return ModelReadinessSummary(
                title: "Preparing \(modelName)",
                detail: "Cadence may need a moment to finish local model setup.",
                tone: .working
            )
        }

        return ModelReadinessSummary(
            title: "\(modelName) is ready",
            detail: "\(transcriptionConfiguration.decodingMode.productLabel) recognition · \(primaryTriggerMode.shortDescription)",
            tone: .ready
        )
    }

    var userFacingErrorMessage: String? {
        guard let lastError = lastError?.trimmingCharacters(in: .whitespacesAndNewlines), !lastError.isEmpty else {
            return nil
        }

        return Self.humanizedErrorMessage(lastError)
    }

    var selectedMeetingNote: MeetingNote? {
        guard let selectedMeetingNoteID else { return nil }
        return meetingNotes.first { $0.id == selectedMeetingNoteID }
    }

    var googleOAuthRedirectURI: String {
        GoogleCalendarOAuthConfiguration(
            clientID: googleOAuthClientID.trimmingCharacters(in: .whitespacesAndNewlines).nilIfEmpty
                ?? "cadence-placeholder.apps.googleusercontent.com",
            redirectScheme: googleOAuthRedirectScheme.trimmingCharacters(in: .whitespacesAndNewlines).nilIfEmpty
                ?? Self.defaultGoogleOAuthRedirectScheme()
        ).redirectURI
    }

    var isGoogleCalendarSignInAvailable: Bool {
        googleCalendarConfiguration != nil
    }

    var meetingCaptureSession: MeetingCaptureSessionSummary? {
        guard let activeMeetingCaptureNoteID,
              let phase = meetingCapturePhase(for: systemAudioCaptureState) else {
            return nil
        }

        return MeetingCaptureSessionSummary(
            noteID: activeMeetingCaptureNoteID,
            noteTitle: meetingNotes.first { $0.id == activeMeetingCaptureNoteID }?.displayTitle ?? "Meeting note",
            source: meetingCaptureSource,
            phase: phase,
            startedAt: activeMeetingCaptureStartedAt,
            capturedFrameCount: systemAudioCapturedFrameCount,
            level: systemAudioCaptureLevel
        )
    }

    func refreshPermissions(includeScreenRecording: Bool = true) async {
        #if DEBUG
        if let journey = recordingJourney, journey.meetingReview {
            let current = journey.snapshot()
            if current != permissions { permissions = current }
            return
        }
        #endif
        if featureFlags.scribeEnabled, configuredScribeProviderKind == .legacyLocal {
            await scribeProviderV2Controller.reloadReadiness()
            if scribeProviderReadiness != scribeProviderV2Controller.readiness {
                scribeProviderReadiness = scribeProviderV2Controller.readiness
            }
        }
        let snapshot = includeScreenRecording
            ? permissionsService.snapshot()
            : permissionsService.coreSnapshot(screenRecordingGranted: permissions.screenRecordingGranted)
        hotkeyService.refreshModifierMonitor(
            accessGranted: snapshot.accessibilityGranted && snapshot.inputMonitoringGranted
        )
        var setup = permissionSetup
        setup.reconcile(snapshot)
        if setup != permissionSetup { permissionSetup = setup }
        if permissionSetup.active == nil { permissionSetupMonitor.stop() }
        // Only republish on an actual change. Permission refreshes fire from
        // bursts, app activation, and view appearance; unconditional
        // assignment re-rendered the whole app three times per burst even
        // when nothing moved.
        guard snapshot != permissions else { return }
        permissions = snapshot
        analytics.track(
            "permissions_granted_changed",
            properties: [
                "microphone": String(permissions.microphoneGranted),
                "accessibility": String(permissions.accessibilityGranted),
                "inputMonitoring": String(permissions.inputMonitoringGranted)
            ]
        )
        if permissions.allRequiredGranted {
            analytics.track("setup_completed")
        }

        applyHUDIdleVisibilityPolicy()
        if permissions.allRequiredGranted, hudVisibility.showsIdleBar, canRefreshIdleLogo {
            coordinator.presentLogoIdle()
        }
    }

    func requestMicrophoneAccess() { requestCorePermission(.microphone) }
    func requestAccessibilityAccess() { requestCorePermission(.accessibility) }
    func requestInputMonitoringAccess() { requestCorePermission(.inputMonitoring) }

    var canPromptForMicrophone: Bool { permissionsService.microphonePromptAvailable }
    var canPromptForInputMonitoring: Bool { permissionsService.inputMonitoringPromptAvailable }
    var permissionAppName: String {
        Bundle.main.object(forInfoDictionaryKey: "CFBundleDisplayName") as? String
            ?? Bundle.main.bundleURL.deletingPathExtension().lastPathComponent
    }
    var permissionAppPath: String { permissionsService.appLocationSummary() }

    func showPermissionAppInFinder() {
        NSWorkspace.shared.activateFileViewerSelecting([Bundle.main.bundleURL])
    }

    func requestCorePermission(_ permission: CorePermission) {
        guard permissionSetup.begin(permission, snapshot: permissions) else { return }
        permissionSetupMonitor.stop()
        analytics.track("permission_request_clicked", properties: ["permission": permission.rawValue])
        if permission == .microphone, canPromptForMicrophone {
            Task { @MainActor [weak self] in
                guard let self else { return }
                _ = await permissionsService.requestMicrophoneAccess()
                await refreshPermissions(includeScreenRecording: false)
                if permissionSetup.active != nil { permissionSetup.notDetected() }
            }
        } else if permission == .inputMonitoring, canPromptForInputMonitoring {
            permissionsService.requestInputMonitoringPrompt()
            permissionSetup.waiting()
            startPermissionSetupMonitoring()
        } else {
            openPermissionSettings(permission)
        }
    }

    func openPermissionSettings(_ permission: CorePermission) {
        guard permissionSetup.phase != .requesting || permissionSetup.active == permission else { return }
        if permissionSetup.active != permission {
            guard permissionSetup.begin(permission, snapshot: permissions) else { return }
        }
        permissionSetupMonitor.stop()
        let opened = permissionsService.openSettings(for: permission)
        permissionSetup.waiting(opened: opened)
        if opened { startPermissionSetupMonitoring() }
    }

    func checkPermissionSetup() {
        guard permissionSetup.phase != .requesting else { return }
        Task { @MainActor [weak self] in
            guard let self else { return }
            await refreshPermissions(includeScreenRecording: false)
            guard permissionSetup.active != nil else { return }
            permissionSetup.waiting()
            startPermissionSetupMonitoring()
        }
    }

    private func startPermissionSetupMonitoring() {
        guard permissionSetup.active != nil else { return }
        permissionSetupMonitor.start { [weak self] in
            guard let self else { return true }
            await refreshPermissions(includeScreenRecording: false)
            return permissionSetup.active == nil
        } onTimeout: { [weak self] in
            self?.permissionSetup.notDetected()
        }
    }

    /// Single surface for permission recovery: unfinished onboarding resumes
    /// the in-sheet setup; otherwise the main window hosts the same inline
    /// card. No floating wizard window anymore.
    func showPermissionSetup() {
        analytics.track("permissions_setup_opened")
        if !onboardingProgress.isComplete {
            resumeOnboarding()
        }
        showMainWindow()
        schedulePermissionRefreshBurst()
    }

    var cancellableDictationID: String? { coordinator.cancellableSessionID }

    func chooseDictationDestination(_ action: DictationDestinationPrompt.Action, for id: UUID) {
        coordinator.destinations.respond(action, to: id)
    }

    func cancelDictation(sessionID: String) {
        coordinator.cancelDictation(sessionID: sessionID)
    }

    func showSettingsScreen() {
        analytics.track("screen_opened", properties: ["screen": "settings"])
        menuScreen = .settings
    }

    func showSettingsWindow() {
        NSApp.activate()
        if !NSApp.sendAction(Selector(("showSettingsWindow:")), to: nil, from: nil) {
            NSApp.sendAction(Selector(("showPreferencesWindow:")), to: nil, from: nil)
        }
    }

    var canFocusComposeReview: Bool { scribeNotchWindowController.canFocusReview }

    func focusComposeReview() {
        scribeNotchWindowController.focusReview()
    }

    func showMainWindow() {
        #if DEBUG
        guard JourneyMeetingLoad.current == nil else { return }
        #endif
        preferencesLogger.info("Cadence main window requested")
        analytics.track("main_window_opened")
        mainWindowController.show(appModel: self)
    }

    func showHomeScreen() {
        analytics.track("screen_opened", properties: ["screen": "home"])
        menuScreen = .home
    }

    func showMeetingNotesWindow() {
        guard featureFlags.granolaEnabled else { return }
        refreshDerivedMeetingTitles()
        pruneBlankMeetingDrafts(keepingMostRecentIfOnlyDrafts: true)
        if selectedMeetingNoteID == nil {
            selectedMeetingNoteID = meetingNotes.first?.id
        }
        analytics.track("meeting_notes_window_opened")
        mainWindowController.show(appModel: self)
    }

    @discardableResult
    func createMeetingNote(openWindow: Bool = true) -> MeetingNote? {
        guard featureFlags.granolaEnabled else { return nil }
        pruneBlankMeetingDrafts(keepingMostRecentIfOnlyDrafts: false)
        var note = MeetingNote()
        note.updatedAt = note.createdAt
        guard persistMeetingNote(note) else { return nil }
        meetingNotes.insert(note, at: 0)
        selectedMeetingNoteID = note.id
        analytics.track("meeting_note_created")
        if openWindow {
            showMeetingNotesWindow()
        }
        return note
    }

    private func pruneBlankMeetingDrafts(keepingMostRecentIfOnlyDrafts: Bool) {
        let blankDrafts = meetingNotes
            .filter(\.isBlankDraft)
            .sorted { $0.updatedAt > $1.updatedAt }
        let hasRealNotes = meetingNotes.contains { !$0.isBlankDraft }
        let shouldKeepOneDraft = keepingMostRecentIfOnlyDrafts && !hasRealNotes
        let draftIDsToKeep = Set(shouldKeepOneDraft ? blankDrafts.prefix(1).map(\.id) : [])
        let blankDraftIDs = blankDrafts
            .map(\.id)
            .filter { !draftIDsToKeep.contains($0) }
        guard !blankDraftIDs.isEmpty else { return }

        for id in blankDraftIDs where !unsavedMeetingNoteIDs.contains(id) {
            do {
                try meetingStore.delete(id: id)
                meetingNotes.removeAll { $0.id == id }
                if selectedMeetingNoteID == id { selectedMeetingNoteID = meetingNotes.first?.id }
            } catch {
                lastError = "Cadence could not remove an empty note. It remains in the list."
            }
        }
    }

    func selectMeetingNote(id: UUID?) {
        selectedMeetingNoteID = id
    }

    func openMeetingNote(id: UUID) {
        guard featureFlags.granolaEnabled else { return }
        selectedMeetingNoteID = id
        showMeetingNotesWindow()
    }

    func reviewedRecording(_ orphan: OrphanedMeetingRecording) -> MeetingAudioStore.RecoveryFile? {
        guard recoverableOrphanedRecordings.contains(orphan) else { return nil }
        return reviewedRecoveryFiles[orphan.fileName]
    }

    func recordingHasConflict(_ recording: OrphanedMeetingRecording) -> Bool {
        conflictingRecoveryIDs.contains(recording.id)
    }

    func keepOrphanedRecording(_ orphan: OrphanedMeetingRecording) {
        guard recoverableOrphanedRecordings.contains(orphan) else { return }
        if !recordingHasConflict(orphan), let file = reviewedRecording(orphan) {
            guard meetingAudioStore.recoveryFile(for: orphan) == file else {
                recordingRecoveryNotice = "The recording changed. Reopen Cadence to review the current file."
                return
            }
            keptOrphanedRecordings.append(orphan)
            saveKeptRecordingKeys()
        } else {
            reviewedRecoveryFiles.removeValue(forKey: orphan.fileName)
        }
        recordingRecoveryNotice = nil
        recoverableOrphanedRecordings.removeAll { $0 == orphan }
    }

    private func saveKeptRecordingKeys() {
        let keys = keptOrphanedRecordings.compactMap { reviewedRecoveryFiles[$0.fileName]?.keepKey }
        defaults.set(keys, forKey: PreferenceKey.keptMeetingRecordingFiles)
    }

    var needsMeetingRecovery: Bool {
        !recoverableOrphanedRecordings.isEmpty || !pendingMeetingSaves.isEmpty ||
            !unsavedMeetingNoteIDs.isEmpty || meetingStorageNotice != nil
    }

    func reviewKeptRecordings() {
        guard !keptOrphanedRecordings.isEmpty else { return }
        recoverableOrphanedRecordings = (recoverableOrphanedRecordings + keptOrphanedRecordings)
            .sorted { $0.fileName < $1.fileName }
        keptOrphanedRecordings.removeAll()
        saveKeptRecordingKeys()
        recordingRecoveryNotice = nil
    }

    func restorePendingMeetingSave(_ save: MeetingStore.PendingSave) {
        guard pendingMeetingSaves.contains(save), !unsavedMeetingNoteIDs.contains(save.noteID),
              !meetingNotes.contains(where: { $0.id == save.noteID }) else { return }
        do {
            try meetingStore.restorePending(save)
            pendingMeetingSaves.removeAll { $0 == save }
            meetingStorageNotice = "Restored the note. Reopen Cadence to load it and check recording ownership. Audio recovery remains paused."
        } catch {
            meetingStorageNotice = "Couldn’t restore this note safely. Reopen Cadence to refresh the list. Audio recovery remains paused."
        }
    }

    func discardOrphanedRecording(_ orphan: OrphanedMeetingRecording) {
        guard let file = reviewedRecording(orphan), !recordingHasConflict(orphan), activeMeetingRecordingID != orphan.id,
              meetingStorageNotice == nil, unsavedMeetingNoteIDs.isEmpty,
              !meetingNotes.contains(where: { note in
                  note.effectiveAudioRecordings.contains { $0.id == orphan.id || $0.fileName == orphan.fileName }
              }) else {
            recordingRecoveryNotice = "Cadence couldn’t confirm that this audio is unattached. Save pending edits and reopen Cadence to refresh recovery."
            return
        }
        do {
            try meetingStore.withCurrentInventory {
                _ = try meetingAudioStore.trashReviewedRecording(file)
            }
            recordingRecoveryNotice = nil
            reviewedRecoveryFiles.removeValue(forKey: orphan.fileName)
            recoverableOrphanedRecordings.removeAll { $0 == orphan }
        } catch {
            recordingRecoveryNotice = "The file changed or could not be moved to Trash. Reopen Cadence to review it again."
        }
    }

    func updateMeetingNote(id: UUID, title: String?, userNotes: String?) {
        guard let index = meetingNotes.firstIndex(where: { $0.id == id }) else { return }

        if let title {
            meetingNotes[index].title = title
        }
        if let userNotes {
            meetingNotes[index].userNotes = userNotes
        }
        if meetingNotes[index].usesDefaultTitle, let suggestedTitle = meetingNotes[index].suggestedTitle {
            meetingNotes[index].title = suggestedTitle
        }
        meetingNotes[index].updatedAt = Date()

        let updatedNote = meetingNotes[index]
        meetingNotes.remove(at: index)
        meetingNotes.insert(updatedNote, at: 0)
        selectedMeetingNoteID = updatedNote.id
        persistMeetingNote(updatedNote)
    }

    func reviewMeetingDeletion(_ note: MeetingNote) -> MeetingAudioStore.DeletionReview {
        meetingAudioStore.reviewDeletion(of: note)
    }

    func deleteMeetingNote(_ review: MeetingAudioStore.DeletionReview) {
        let id = review.note.id
        guard selectedMeetingNote == review.note else {
            lastError = "The meeting changed. Review it again before deleting."
            return
        }
        if activeMeetingCaptureNoteID == id, systemAudioCaptureState.isCaptureBusy {
            lastError = "Stop recording before deleting this meeting note."
            return
        }

        guard let index = meetingNotes.firstIndex(where: { $0.id == id }) else { return }
        do {
            try meetingStore.delete(id: id)
        } catch {
            lastError = "The meeting note could not be deleted. Its audio was kept."
            return
        }
        meetingNotes.remove(at: index)
        if pausedMeeting?.noteID == id { pausedMeeting = nil }
        unsavedMeetingNoteIDs.remove(id)
        let remaining = meetingNotes.flatMap(\.effectiveAudioRecordings)
        let referenced = Set(remaining.map(\.fileName))
        let protectedIDs = conflictingRecoveryIDs.union(remaining.map(\.id))
        let removed = review.note.effectiveAudioRecordings.isEmpty || (
            meetingStorageNotice == nil && unsavedMeetingNoteIDs.isEmpty
            && (try? meetingStore.withCurrentInventory {
                meetingAudioStore.deleteReviewedRecordings(review, preserving: referenced, protectedIDs: protectedIDs)
            }) == true
        )
        lastError = removed ? nil : "The note was deleted, but some audio remains. Review recovered recordings on the next launch."

        if selectedMeetingNoteID == id {
            selectedMeetingNoteID = meetingNotes.first?.id
        }
        analytics.track("meeting_note_deleted")
    }

    private func refreshDerivedMeetingTitles() {
        var changedNotes = [MeetingNote]()
        for index in meetingNotes.indices {
            guard meetingNotes[index].usesDefaultTitle,
                  let suggestedTitle = meetingNotes[index].suggestedTitle else {
                continue
            }
            meetingNotes[index].title = suggestedTitle
            changedNotes.append(meetingNotes[index])
        }
        for note in changedNotes {
            persistMeetingNote(note)
        }
    }

    func filteredMeetingNotes(query: String) -> [MeetingNote] {
        meetingStore.search(meetingNotes, query: query)
    }

    func generateSummaryForSelectedMeetingNote() {
        guard let noteID = selectedMeetingNoteID else { return }
        generateSummary(for: noteID)
    }

    func copySelectedMeetingNoteMarkdown(reviewed note: MeetingNote) -> MeetingMarkdownDelivery {
        guard selectedMeetingNote?.matchesReviewedReport(note) == true else { return .noteChanged }
        let board = SystemTextPasteboardWriter()
        let generation = board.changeCount
        let text = MeetingMarkdownFormatter.markdown(for: note)
        let result = board.replaceContents(with: text, ifUnchangedSince: generation) { [self] in
            selectedMeetingNote?.matchesReviewedReport(note) == true
        }
        switch result {
        case .copied:
            analytics.track("meeting_note_markdown_copied")
            return .copied
        case .ownershipChanged:
            return selectedMeetingNote?.matchesReviewedReport(note) == true ? .clipboardChanged : .noteChanged
        case .failed:
            return .copyFailed
        }
    }

    func exportSelectedMeetingNoteMarkdown(reviewed note: MeetingNote) -> MeetingMarkdownDelivery {
        guard selectedMeetingNote?.matchesReviewedReport(note) == true else { return .noteChanged }
        let panel = NSSavePanel()
        if let markdownType = UTType(filenameExtension: "md") {
            panel.allowedContentTypes = [markdownType]
        }
        panel.nameFieldStringValue = "\(Self.sanitizedFilename(note.displayTitle)).md"
        panel.canCreateDirectories = true

        let destination = panel.runModal() == .OK ? panel.url : nil
        let outcome = MeetingMarkdownDelivery.export(
            reviewed: note, current: selectedMeetingNote, destination: destination
        )
        if outcome == .exported { analytics.track("meeting_note_markdown_exported") }
        return outcome
    }

    func connectGoogleCalendar() {
        guard featureFlags.granolaEnabled else { return }
        guard let googleCalendarConfiguration else {
            googleCalendarConnectionState = GoogleCalendarConnectionState(
                isConfigured: false,
                isConnected: false,
                accountEmail: nil,
                errorMessage: GoogleCalendarError.missingClientID.localizedDescription
            )
            lastError = GoogleCalendarError.missingClientID.localizedDescription
            return
        }

        guard !isConnectingGoogleCalendar else { return }
        retireCalendarRequests()
        let generation = calendarGeneration
        isConnectingGoogleCalendar = true
        googleCalendarConnectionState.errorMessage = nil
        analytics.track("google_calendar_connect_clicked")
        calendarSignInTask = Task { @MainActor [weak self] in
            guard let self, self.calendarGeneration == generation, !Task.isCancelled else { return }
            defer {
                if self.calendarGeneration == generation {
                    self.isConnectingGoogleCalendar = false
                    self.calendarSignInTask = nil
                }
            }
            do {
                try await self.googleCalendarService.signIn(configuration: googleCalendarConfiguration)
                guard self.calendarGeneration == generation, !Task.isCancelled else { return }
                self.clearCalendarPresentation()
                self.googleCalendarConnectionState = self.googleCalendarService.connectionState(configuration: googleCalendarConfiguration)
                self.isConnectingGoogleCalendar = false
                self.analytics.track("google_calendar_connected")
                await self.refreshTodayTomorrowCalendarEvents()
            } catch {
                guard self.calendarGeneration == generation, !Task.isCancelled else { return }
                self.googleCalendarConnectionState = self.googleCalendarService.connectionState(configuration: googleCalendarConfiguration)
                self.googleCalendarConnectionState.errorMessage = error.localizedDescription
                self.lastError = error.localizedDescription
                self.analytics.track("google_calendar_connect_failed")
            }
        }
    }

    private func retireCalendarRequests() {
        calendarGeneration = UUID()
        retireCalendarReminder()
        calendarReminderScope = UUID()
        showsCalendarReminderTitles = false
        googleCalendarService.invalidatePendingOperations()
        calendarSignInTask?.cancel()
        calendarSignInTask = nil
        calendarRefreshTask?.cancel()
        calendarRefreshTask = nil
        isConnectingGoogleCalendar = false
        isRefreshingCalendar = false
    }

    private func clearCalendarPresentation() {
        upcomingCalendarMeetings = []
        detectedCalendarMeeting = nil
        calendarReminderScope = UUID()
        showsCalendarReminderTitles = false
        promptedCalendarEvents.removeAll()
    }

    func cancelGoogleCalendarSignIn() {
        guard isConnectingGoogleCalendar else { return }
        retireCalendarRequests()
        googleCalendarConnectionState = googleCalendarService.connectionState(configuration: googleCalendarConfiguration)
    }

    func disconnectGoogleCalendar() {
        retireCalendarRequests()
        clearCalendarPresentation()
        do {
            try googleCalendarService.signOut()
            googleCalendarConnectionState = googleCalendarService.connectionState(configuration: googleCalendarConfiguration)
            analytics.track("google_calendar_disconnected")
            do { try calendarEventCacheStore.delete() }
            catch {
                lastError = "Signed out. Cadence could not remove the local calendar cache."
                googleCalendarConnectionState.errorMessage = lastError
            }
        } catch {
            googleCalendarConnectionState = googleCalendarService.connectionState(configuration: googleCalendarConfiguration)
            lastError = error.localizedDescription
            googleCalendarConnectionState.errorMessage = lastError
        }
    }

    func setGoogleOAuthClientID(_ clientID: String) {
        googleOAuthClientID = clientID
        defaults.set(clientID, forKey: PreferenceKey.googleOAuthClientID)
        reloadGoogleCalendarConfiguration()
    }

    func setGoogleOAuthRedirectScheme(_ redirectScheme: String) {
        googleOAuthRedirectScheme = redirectScheme
        defaults.set(redirectScheme, forKey: PreferenceKey.googleOAuthRedirectScheme)
        reloadGoogleCalendarConfiguration()
    }

    func copyGoogleOAuthRedirectURI() {
        guard SystemTextPasteboardWriter().replaceContents(with: googleOAuthRedirectURI) else {
            lastError = "Could not copy the redirect address. Try copying it again."
            return
        }
        analytics.track("google_oauth_redirect_uri_copied")
    }

    func openGoogleOAuthCredentialsSetup() {
        if let url = URL(string: "https://console.cloud.google.com/apis/credentials") {
            NSWorkspace.shared.open(url)
            analytics.track("google_oauth_credentials_setup_opened")
        }
    }

    func refreshUpcomingCalendarMeetings() async {
        await refreshTodayTomorrowCalendarEvents()
    }

    func refreshTodayTomorrowCalendarEvents() async {
        #if DEBUG
        if recordingJourney != nil { return }
        #endif
        guard featureFlags.granolaEnabled, !isConnectingGoogleCalendar, !isRefreshingCalendar else { return }
        let connection = googleCalendarService.connectionState(configuration: googleCalendarConfiguration)
        if !connection.isConnected || connection.cacheScope != googleCalendarConnectionState.cacheScope {
            clearCalendarPresentation()
        }
        googleCalendarConnectionState = connection
        guard connection.isConnected else { return }

        let generation = calendarGeneration
        let now = Date()
        let windowEnd = CalendarEventDashboard.endOfTomorrow(now: now)
        let request = Task { @MainActor [googleCalendarService, googleCalendarConfiguration] in
            try await googleCalendarService.upcomingEvents(
                limit: 30, now: now, timeMax: windowEnd, configuration: googleCalendarConfiguration
            )
        }
        calendarRefreshTask = request
        isRefreshingCalendar = true
        defer {
            if calendarGeneration == generation {
                calendarRefreshTask = nil
                isRefreshingCalendar = false
            }
        }
        do {
            let events = try await withTaskCancellationHandler {
                try await request.value
            } onCancel: { request.cancel() }
            guard calendarGeneration == generation, !Task.isCancelled else { return }
            let current = googleCalendarService.connectionState(configuration: googleCalendarConfiguration)
            guard current.isConnected,
                  connection.cacheScope == nil || current.cacheScope == connection.cacheScope else {
                clearCalendarPresentation()
                googleCalendarConnectionState = current
                return
            }
            googleCalendarConnectionState = current
            upcomingCalendarMeetings = events.map { $0.presented(in: current.cacheScope ?? generation) }
            if let event = detectedCalendarMeeting, !upcomingCalendarMeetings.contains(event) { detectedCalendarMeeting = nil }
            if let scope = current.cacheScope {
                do {
                    try calendarEventCacheStore.save(CalendarEventCache(
                        generatedAt: Date(), windowStart: now, windowEnd: windowEnd,
                        events: events, connectionScope: scope
                    ))
                } catch {
                    googleCalendarConnectionState.errorMessage = "Events refreshed. Offline calendar storage is unavailable."
                }
            }
            analytics.track("google_calendar_events_refreshed", properties: ["count": .int(events.count)])
            evaluateCalendarMeetingDetection()
        } catch {
            guard calendarGeneration == generation, !Task.isCancelled, !request.isCancelled else { return }
            let current = googleCalendarService.connectionState(configuration: googleCalendarConfiguration)
            googleCalendarConnectionState = current
            if !current.isConnected || current.cacheScope != connection.cacheScope { clearCalendarPresentation() }
            if let cached = calendarEventCacheStore.currentEvents(for: current) {
                upcomingCalendarMeetings = cached.map { $0.presented(in: current.cacheScope) }
            }
            googleCalendarConnectionState.errorMessage = error.localizedDescription
            analytics.track("google_calendar_events_refresh_failed")
        }
    }

    func refreshUpcomingCalendarMeetingsFromUI() {
        Task { @MainActor [weak self] in
            await self?.refreshUpcomingCalendarMeetings()
        }
    }

    func calendarMeetingCandidates(startingWithin interval: TimeInterval = 5 * 60, from date: Date = Date()) -> [GoogleCalendarEvent] {
        guard featureFlags.granolaEnabled else { return [] }
        return upcomingCalendarMeetings.filter {
            $0.isMeetingCandidate && $0.startsWithin(interval, from: date)
        }
    }

    private func isCurrentCalendarEvent(_ event: GoogleCalendarEvent) -> Bool {
        featureFlags.granolaEnabled && !isConnectingGoogleCalendar &&
            event.isCurrent(in: upcomingCalendarMeetings, connection: googleCalendarConnectionState,
                            generation: calendarGeneration)
    }

    var canStartCalendarRecording: Bool {
        featureFlags.granolaEnabled && pausedMeeting == nil && activeMeetingRecordingID == nil &&
            !systemAudioCaptureState.isCaptureBusy && !isFinishingMeetingSegment &&
            meetingCaptureStartTask == nil && meetingCaptureStopTask == nil && voiceSessionArbiter.activeKind == nil
    }

    func startDetectedCalendarMeetingCapture(_ event: GoogleCalendarEvent) {
        guard event == detectedCalendarMeeting else { return }
        startCalendarEventCapture(event)
    }

    @discardableResult
    func startCalendarEventCapture(_ event: GoogleCalendarEvent, join: Bool = false) -> MeetingNote? {
        guard canStartCalendarRecording else { return nil }
        let result = performCalendarAction(join ? .joinAndRecord : .record, for: event)
        if case let .recording(note) = result {
            if detectedCalendarMeeting == event, activeMeetingCaptureNoteID == note.id {
                detectedCalendarMeeting = nil
            }
            return note
        }
        if result == .linkFailed {
            lastError = "The meeting link could not open. No recording was started."
        }
        return nil
    }

    func openCalendarEvent(_ event: GoogleCalendarEvent) {
        if performCalendarAction(.openCalendar, for: event) == .opened {
            analytics.track("calendar_event_opened")
        }
    }

    func joinCalendarEvent(_ event: GoogleCalendarEvent) {
        guard performCalendarAction(.join, for: event) == .opened else { return }
        analytics.track(
            "calendar_event_join_clicked",
            properties: ["provider": .string(event.meetingProvider?.rawValue ?? GoogleMeetingProvider.other.rawValue)]
        )
    }

    private func performCalendarAction(
        _ action: GoogleCalendarEvent.Action, for event: GoogleCalendarEvent
    ) -> GoogleCalendarEvent.ActionResult {
        guard isCurrentCalendarEvent(event) else { return .unavailable }
        let live = googleCalendarService.connectionState(configuration: googleCalendarConfiguration)
        guard live.isConnected, live.cacheScope == googleCalendarConnectionState.cacheScope,
              live.accountEmail == googleCalendarConnectionState.accountEmail else {
            retireCalendarRequests()
            clearCalendarPresentation()
            googleCalendarConnectionState = live
            return .unavailable
        }
        return event.perform(
            action, open: { NSWorkspace.shared.open($0) },
            prepare: { self.prepareMeetingNote(for: event) },
            start: { note in
                self.selectedMeetingNoteID = note.id
                self.showMainWindow()
                self.startMeetingCaptureForSelectedMeeting()
                self.analytics.track("calendar_event_record_clicked")
            }
        )
    }

    private func prepareMeetingNote(for event: GoogleCalendarEvent) -> MeetingNote? {
        // An event ID alone cannot identify the connected account. Leave
        // unscoped historical notes intact instead of appending new audio.
        let scope = googleCalendarConnectionState.cacheScope ?? calendarGeneration
        let eventKey = scope.uuidString + "/" + event.id
        var note: MeetingNote
        if let existingIndex = meetingNotes.firstIndex(where: { $0.calendarEventID == eventKey }) {
            note = meetingNotes[existingIndex]
            selectedMeetingNoteID = note.id
        } else {
            guard let createdNote = createMeetingNote(openWindow: false) else { return nil }
            note = createdNote
        }

        if note.usesDefaultTitle || note.title == "Untitled Meeting" {
            note.title = CalendarEventDashboard.calendarMeetingNoteTitle(for: event)
        }
        if note.userNotes.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            note.userNotes = Self.calendarMeetingNoteTemplate(for: event)
        }
        note.calendarEventID = eventKey
        note.updatedAt = Date()

        if let index = meetingNotes.firstIndex(where: { $0.id == note.id }) {
            meetingNotes[index] = note
            meetingNotes.remove(at: index)
            meetingNotes.insert(note, at: 0)
            selectedMeetingNoteID = note.id
            guard persistMeetingNote(note) else { return nil }
        } else { return nil }

        return note
    }

    func requestScreenRecordingAccess() {
        analytics.track("permission_request_clicked", properties: ["permission": "screenRecording"])
        _ = permissionsService.requestScreenRecordingAccess()
        schedulePermissionRefreshBurst()
    }

    func requestMeetingCaptureSourcePermissions() {
        guard featureFlags.granolaEnabled else { return }
        if meetingCaptureSource.requiresMicrophone, !permissions.microphoneGranted {
            requestMicrophoneAccess()
        }
        if meetingCaptureSource.requiresScreenRecording, !permissions.screenRecordingGranted {
            requestScreenRecordingAccess()
        }
    }

    func setMeetingCaptureSource(_ source: MeetingCaptureSource) {
        guard pausedMeeting == nil, meetingCaptureSource != source, activeMeetingRecordingID == nil else { return }
        guard !systemAudioCaptureState.isCaptureBusy else { return }
        meetingCaptureSource = source
        defaults.set(source.rawValue, forKey: PreferenceKey.meetingCaptureSource)
        analytics.track("setting_changed", properties: ["setting": "meetingCaptureSource", "value": source.rawValue])
    }

    func cycleAppearancePreference() {
        setAppearancePreference(appearancePreference.next)
    }

    func setAppearancePreference(_ preference: AppearancePreference) {
        guard appearancePreference != preference else { return }
        appearancePreference = preference
        defaults.set(preference.rawValue, forKey: PreferenceKey.appearancePreference)
        applyAppearancePreference()
        hudController.setAppearancePreference(preference)
        analytics.track("setting_changed", properties: ["setting": "appearancePreference", "value": preference.rawValue])
    }

    func toggleMeetingCaptureForSelectedMeeting() {
        if activeMeetingRecordingID != nil || systemAudioCaptureState.isCaptureBusy {
            stopMeetingCapture()
        } else {
            startMeetingCaptureForSelectedMeeting()
        }
    }

    func toggleSystemAudioCaptureForSelectedMeeting() {
        toggleMeetingCaptureForSelectedMeeting()
    }

    func selectActiveMeetingCaptureNote() {
        guard let activeMeetingCaptureNoteID else { return }
        selectedMeetingNoteID = activeMeetingCaptureNoteID
    }

    func pauseMeetingCapture(recordingID: UUID) {
        guard recordingID == stoppableMeetingRecordingID, systemAudioCaptureState == .capturing,
              meetingCaptureStartTask == nil, let noteID = activeMeetingCaptureNoteID else { return }
        finishMeetingCapture(pausing: PausedMeeting(noteID: noteID, recordingID: recordingID, source: meetingCaptureSource))
    }

    func finishPausedMeeting(_ pause: PausedMeeting) {
        guard pausedMeeting == pause, !systemAudioCaptureState.isCaptureBusy else { return }
        pausedMeeting = nil
    }

    func resumeMeetingCapture(_ pause: PausedMeeting) {
        guard pausedMeeting == pause, pause.source == meetingCaptureSource,
              let note = meetingNotes.first(where: { $0.id == pause.noteID }),
              note.effectiveAudioRecordings.contains(where: { $0.id == pause.recordingID }),
              !unsavedMeetingNoteIDs.contains(note.id), !systemAudioCaptureState.isCaptureBusy else { return }
        selectedMeetingNoteID = note.id
        beginMeetingSegment(resuming: pause)
    }

    func startMeetingCaptureForSelectedMeeting() {
        beginMeetingSegment(resuming: nil)
    }

    private func meetingPermissions(for source: MeetingCaptureSource) -> PermissionsSnapshot {
        #if DEBUG
        if let journey = recordingJourney, journey.meetingReview { return journey.snapshot() }
        #endif
        return source.requiresScreenRecording
            ? permissionsService.snapshot()
            : permissionsService.coreSnapshot(screenRecordingGranted: permissions.screenRecordingGranted)
    }

    private func requireMeetingPermissions(for source: MeetingCaptureSource) throws {
        let fresh = meetingPermissions(for: source)
        if let missing = source.missingPermission(in: fresh) { throw missing }
    }

    private func beginMeetingSegment(resuming pause: PausedMeeting?) {
        guard featureFlags.granolaEnabled, pausedMeeting == pause else { return }
        guard meetingCaptureStartTask == nil, meetingCaptureStopTask == nil,
              activeMeetingRecordingID == nil, !systemAudioCaptureState.isCaptureBusy else { return }
        if selectedMeetingNoteID == nil {
            _ = createMeetingNote(openWindow: false)
        }
        guard let targetNoteID = selectedMeetingNoteID,
              let target = meetingNotes.first(where: { $0.id == targetNoteID }) else { return }

        let current = meetingPermissions(for: meetingCaptureSource)
        if current != permissions { permissions = current }
        if let missing = meetingCaptureSource.missingPermission(in: current) {
            systemAudioCaptureState = .failed(missing.localizedDescription)
            activeMeetingCaptureNoteID = nil
            activeMeetingCaptureStartedAt = nil
            #if DEBUG
            if recordingJourney != nil { return }
            #endif
            switch missing {
            case .microphone: requestMicrophoneAccess()
            case .systemAudio: requestScreenRecordingAccess()
            }
            return
        }

        do {
            meetingVoiceSessionLease = try voiceSessionArbiter.acquire(for: .meeting)
        } catch let VoiceSessionArbiterError.busy(activeKind) {
            systemAudioCaptureState = .failed("Stop the active \(activeKind.displayName) session before recording a meeting.")
            return
        } catch {
            systemAudioCaptureState = .failed("Cadence could not reserve audio capture for this meeting.")
            return
        }

        let captureSource = meetingCaptureSource
        let recordingID = UUID()
        let audioRecorder: MeetingAudioRecorder
        do {
            audioRecorder = try meetingAudioStore.makeRecorder(
                noteID: targetNoteID,
                recordingID: recordingID,
                source: captureSource
            )
        } catch {
            releaseMeetingVoiceSessionLease()
            systemAudioCaptureState = .failed(error.localizedDescription)
            lastError = error.localizedDescription
            return
        }

        activeMeetingCaptureNoteID = targetNoteID
        activeMeetingRecordingID = recordingID
        activeMeetingAudioRecorder = audioRecorder
        let chunkQueue = MeetingCaptureChunkQueue()
        activeMeetingCaptureChunkQueue = chunkQueue
        activeMeetingCaptureStartedAt = Date()
        let ledgerEntry = MeetingAudioRecordingMetadata(
            id: recordingID,
            fileName: MeetingAudioStore.recordingFileName(noteID: targetNoteID, recordingID: recordingID),
            source: captureSource,
            createdAt: activeMeetingCaptureStartedAt ?? Date(),
            state: .recording
        )
        // Record ownership durably before opening either capture device.
        var preparedNote = target
        preparedNote.audioRecordings = target.effectiveAudioRecordings + [ledgerEntry]
        preparedNote.transcriptState = .liveDraft
        preparedNote.transcriptStatusMessage = "Recording live draft"
        preparedNote.updatedAt = Date()
        guard let index = meetingNotes.firstIndex(where: { $0.id == targetNoteID }),
              persistMeetingNote(preparedNote) else {
            activeMeetingCaptureNoteID = nil
            activeMeetingRecordingID = nil
            activeMeetingAudioRecorder = nil
            activeMeetingCaptureChunkQueue = nil
            activeMeetingCaptureStartedAt = nil
            releaseMeetingVoiceSessionLease()
            systemAudioCaptureState = .failed("Could not save the meeting note. No recording was started.")
            Task { _ = try? await audioRecorder.finishAfterCaptureStartFailure() }
            return
        }
        meetingNotes.remove(at: index)
        meetingNotes.insert(preparedNote, at: 0)
        systemAudioCaptureState = .starting
        systemAudioCaptureLevel = 0
        systemAudioCapturedFrameCount = 0
        let transcriptionService = meetingTranscriptionService
        let liveChunks = chunkQueue.liveChunks
        let liveWorker = Task { @MainActor [weak self] in
            for await frame in liveChunks {
                guard !Task.isCancelled else { return }
                do {
                    let segments = try await transcriptionService.append(frame.audio, level: frame.level)
                    guard !Task.isCancelled else { return }
                    self?.appendMeetingTranscriptSegments(
                        segments, noteID: targetNoteID, source: captureSource,
                        origin: .liveDraft, recordingID: recordingID
                    )
                } catch {
                    guard !Task.isCancelled else { return }
                    self?.handleMeetingTranscriptionError(error)
                }
            }
        }
        meetingLiveWorker = liveWorker
        startMeetingMeter(queue: chunkQueue, noteID: targetNoteID, recordingID: recordingID)
        let chunkHandler = makeMeetingCaptureChunkHandler(
            noteID: targetNoteID,
            recorder: audioRecorder,
            recordingID: recordingID,
            queue: chunkQueue
        )
        let interrupted: @Sendable () -> Void = { [weak self, chunkQueue, audioRecorder] in
            guard chunkQueue.interrupt({ await audioRecorder.markWriteInterrupted() }) else { return }
            Task { @MainActor [weak self] in
                self?.handleMeetingAudioRecordingError(
                    MeetingAudioStoreError.incompleteRecording, noteID: targetNoteID, recordingID: recordingID
                )
            }
        }
        analytics.track("meeting_capture_started", properties: ["source": .string(meetingCaptureSource.rawValue)])

        meetingCaptureStartTask = Task { @MainActor [weak self] in
            guard let self else { return }
            defer { self.meetingCaptureStartTask = nil }
            do {
                try Task.checkCancellation()
                try await transcriptionService.start(
                    configuration: Self.meetingCaptureTranscriptionConfiguration(from: self.transcriptionConfiguration)
                )
                try Task.checkCancellation()
                try self.requireMeetingPermissions(for: captureSource)
                if captureSource.requiresMicrophone {
                    try self.meetingMicrophoneCaptureService.startCapture(chunkHandler: chunkHandler)
                    self.meetingMicrophoneCaptureActive = true
                    if let microphone = self.meetingMicrophoneCaptureService as? CaptureInterruptionObserving {
                        microphone.observeCaptureInterruption(interrupted)
                    }
                }
                if captureSource.requiresScreenRecording {
                    try self.requireMeetingPermissions(for: captureSource)
                    try await self.systemAudioCaptureService.startCapture(chunkHandler: chunkHandler)
                    self.meetingSystemAudioCaptureActive = true
                    if let system = self.systemAudioCaptureService as? CaptureInterruptionObserving {
                        system.observeCaptureInterruption(interrupted)
                    }
                }
                try Task.checkCancellation()
                try self.requireMeetingPermissions(for: captureSource)
                self.pausedMeeting = nil
                self.systemAudioCaptureState = .capturing
                self.lastError = nil
            } catch {
                // Stop owns the only teardown once it has claimed this start.
                guard !Task.isCancelled else { return }
                _ = await self.stopActiveMeetingCaptureServices()
                await chunkQueue.drain()
                self.finishMeetingMeter(queue: chunkQueue)
                liveWorker.cancel()
                self.meetingLiveWorker = nil
                self.meetingTranscriptionService = Self.makeMeetingTranscriptionService()
                await transcriptionService.cancel()
                do {
                    let preservedRecording = try await audioRecorder.finishAfterCaptureStartFailure()
                    if let preservedRecording {
                        self.appendMeetingAudioRecording(preservedRecording, noteID: targetNoteID)
                        self.updateMeetingTranscriptState(
                            noteID: targetNoteID,
                            state: .finalizationFailed,
                            message: "Recording was interrupted while starting. Your audio and draft transcript are saved — run the final transcript when ready."
                        )
                    } else {
                        self.removeEmptyMeetingRecordingLedger(
                            recordingID: recordingID,
                            noteID: targetNoteID
                        )
                    }
                } catch {
                    self.setMeetingRecordingState(.finalizationFailed, recordingID: recordingID, noteID: targetNoteID)
                    self.updateMeetingTranscriptState(
                        noteID: targetNoteID,
                        state: .finalizationFailed,
                        message: "Recording could not start, and Cadence could not clean up its empty audio file."
                    )
                }
                self.activeMeetingCaptureNoteID = nil
                self.activeMeetingRecordingID = nil
                self.activeMeetingAudioRecorder = nil
                self.activeMeetingCaptureChunkQueue = nil
                self.activeMeetingCaptureStartedAt = nil
                self.releaseMeetingVoiceSessionLease()
                self.systemAudioCaptureState = .failed(error.localizedDescription)
                self.lastError = error.localizedDescription
                self.analytics.track(
                    "meeting_capture_failed",
                    properties: [
                        "source": .string(self.meetingCaptureSource.rawValue),
                        "reason": .string(Self.analyticsErrorReason(for: error))
                    ]
                )
            }
        }
    }

    func startSystemAudioCaptureForSelectedMeeting() {
        startMeetingCaptureForSelectedMeeting()
    }

    var stoppableMeetingRecordingID: UUID? {
        guard systemAudioCaptureState == .starting || systemAudioCaptureState == .capturing else { return nil }
        return activeMeetingRecordingID
    }

    func stopMeetingCapture(recordingID: UUID) {
        guard recordingID == stoppableMeetingRecordingID else { return }
        stopMeetingCapture()
    }

    func stopMeetingCapture() {
        finishMeetingCapture(pausing: nil)
    }

    private func finishMeetingCapture(pausing pause: PausedMeeting?) {
        guard meetingCaptureStopTask == nil else { return }
        guard systemAudioCaptureState.isCaptureBusy ||
            activeMeetingCaptureNoteID != nil ||
            meetingMicrophoneCaptureActive ||
            meetingSystemAudioCaptureActive else { return }
        let starting = meetingCaptureStartTask
        starting?.cancel()
        // Stop the mic immediately even if ScreenCaptureKit is still starting.
        if starting != nil, meetingMicrophoneCaptureActive {
            _ = meetingMicrophoneCaptureService.stopCapture()
            meetingMicrophoneCaptureActive = false
        }
        systemAudioCaptureState = .stopping
        systemAudioCaptureLevel = 0
        analytics.track("meeting_capture_stopped", properties: ["source": .string(meetingCaptureSource.rawValue)])
        meetingCaptureStopTask = Task { @MainActor [weak self] in
            guard let self else { return }
            defer {
                self.meetingCaptureStopTask = nil
                self.isFinishingMeetingSegment = false
            }
            await starting?.value
            guard self.activeMeetingRecordingID != nil else { return }
            let noteID = self.activeMeetingCaptureNoteID
            let recordingID = self.activeMeetingRecordingID
            let recorder = self.activeMeetingAudioRecorder
            let chunkQueue = self.activeMeetingCaptureChunkQueue
            let liveWorker = self.meetingLiveWorker
            self.meetingLiveWorker = nil
            let source = self.meetingCaptureSource
            let service = self.meetingTranscriptionService
            self.systemAudioCaptureLevel = 0
            let metrics = await self.stopActiveMeetingCaptureServicesWithTimeout()
            self.releaseMeetingVoiceSessionLease()
            await chunkQueue?.drain()
            if let chunkQueue { self.finishMeetingMeter(queue: chunkQueue) }
            self.systemAudioCapturedFrameCount = max(self.systemAudioCapturedFrameCount, metrics.frameCount)
            var recording = await recorder?.finish(fallbackMetrics: metrics)
            if recording?.state != .finalizationFailed { recording?.state = .recorded }
            if starting != nil, let recorder, let noteID, let recordingID,
               recording?.frameCount == 0 {
                do {
                    recording = try await recorder.finishAfterCaptureStartFailure()
                    if recording == nil {
                        self.removeEmptyMeetingRecordingLedger(recordingID: recordingID, noteID: noteID)
                    }
                } catch {
                    self.lastError = "The empty recording could not be removed. Its recovery information was kept."
                    recording?.state = .finalizationFailed
                }
            }

            if self.meetingTranscriptionService === service {
                self.meetingTranscriptionService = Self.makeMeetingTranscriptionService()
            }
            self.isFinishingMeetingSegment = true
            self.activeMeetingCaptureNoteID = nil
            self.activeMeetingRecordingID = nil
            self.activeMeetingAudioRecorder = nil
            self.activeMeetingCaptureChunkQueue = nil
            self.activeMeetingCaptureStartedAt = nil
            self.systemAudioCaptureState = .idle

            if let noteID, var recording {
                let interrupted = recording.state == .finalizationFailed
                if !interrupted { recording.state = .finalizing }
                self.appendMeetingAudioRecording(recording, noteID: noteID)
                self.updateMeetingTranscriptState(
                    noteID: noteID,
                    state: interrupted ? .finalizationFailed : .finalizing,
                    message: interrupted ? "Recording was interrupted. Check the saved audio and live draft before using them."
                        : "Creating final transcript from saved audio"
                )
            }

            if recording == nil {
                liveWorker?.cancel()
                await service.cancel()
                return
            }
            let drained = await self.finalizeMeetingTranscription(
                for: noteID, liveWorker: liveWorker,
                source: source,
                service: service,
                recordingID: recordingID,
                origin: .liveDraft
            )

            if let noteID, let recording, recording.state != .finalizationFailed {
                let ready = drained ? await service.takeEngineForFinalPass() : nil
                await self.runFinalTranscriptionPass(
                    noteID: noteID, recording: recording, reusing: ready
                )
                // Pause closes a whole take. The next segment gets its own
                // recorder, permission checks, lease and timestamp origin.
                if let pause, pause.noteID == noteID, pause.recordingID == recording.id,
                   recording.frameCount > 0, recording.hasAudioWriteGap != true,
                   self.meetingNotes.contains(where: { $0.id == noteID }) {
                    self.pausedMeeting = pause
                }
            }
        }
    }

    func stopSystemAudioCapture() {
        stopMeetingCapture()
    }

    /// Re-runs the final pass for a previously failed recording, straight from
    /// its saved audio. Idempotent and unlimited — re-running replaces that
    /// recording's segments rather than duplicating them.
    func retryFinalTranscriptionPass(noteID: UUID, recordingID: UUID) {
        guard let note = meetingNotes.first(where: { $0.id == noteID }),
              note.effectiveAudioRecordings.filter({ $0.id == recordingID }).count == 1,
              let recording = note.effectiveAudioRecordings.first(where: { $0.id == recordingID }),
              recording.hasAudioWriteGap != true, recording.effectiveState != .recording, recording.effectiveState != .finalizing,
              activeMeetingRecordingID != recordingID, meetingCaptureStopTask == nil else {
            return
        }
        setMeetingRecordingState(.finalizing, recordingID: recordingID, noteID: noteID)
        updateMeetingTranscriptState(
            noteID: noteID,
            state: .finalizing,
            message: "Retrying final transcript from saved audio"
        )
        Task { @MainActor [weak self] in
            guard let self else { return }
            await self.runFinalTranscriptionPass(noteID: noteID, recording: recording)
        }
    }

    func resolveTranscriptReview(_ decision: MeetingTranscriptDecision) -> Bool {
        guard let index = meetingNotes.firstIndex(where: { $0.id == decision.snapshot.id }),
              selectedMeetingNoteID == decision.snapshot.id,
              let note = decision.resolved(current: meetingNotes[index], summarize: meetingSummaryService.generateSummary)
        else { return false }
        meetingNotes.remove(at: index)
        meetingNotes.insert(note, at: 0)
        persistMeetingNote(note)
        return true
    }

    func renameSpeaker(noteID: UUID, speakerID: UUID, displayName: String) {
        let trimmedName = displayName.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedName.isEmpty else { return }
        commitSpeakerEdit(noteID: noteID) { note in
            note.renameSpeaker(id: speakerID, to: trimmedName)
        }
    }

    func mergeSpeakers(noteID: UUID, sourceID: UUID, targetID: UUID) {
        guard sourceID != targetID else { return }
        commitSpeakerEdit(noteID: noteID) { note in
            note.mergeSpeakers(from: sourceID, into: targetID)
        }
    }

    func splitSpeaker(noteID: UUID, sourceID: UUID, displayName: String, segmentIDs: [UUID]) {
        let trimmedName = displayName.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedName.isEmpty, !segmentIDs.isEmpty else { return }
        commitSpeakerEdit(noteID: noteID) { note in
            note.splitSpeaker(from: sourceID, named: trimmedName, turnSegmentIDs: segmentIDs)
        }
    }

    func assignSpeaker(noteID: UUID, displayName: String, segmentIDs: [UUID]) {
        let trimmedName = displayName.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedName.isEmpty, !segmentIDs.isEmpty else { return }
        commitSpeakerEdit(noteID: noteID) { note in
            note.assignSpeaker(named: trimmedName, turnSegmentIDs: segmentIDs)
        }
    }

    private func commitSpeakerEdit(noteID: UUID, mutate: (inout MeetingNote) -> Void) {
        guard let index = meetingNotes.firstIndex(where: { $0.id == noteID }) else { return }
        let originalNote = meetingNotes[index]
        mutate(&meetingNotes[index])
        guard meetingNotes[index] != originalNote else { return }
        let updatedNote = meetingNotes[index]
        meetingNotes.remove(at: index)
        meetingNotes.insert(updatedNote, at: 0)
        selectedMeetingNoteID = updatedNote.id
        persistMeetingNote(updatedNote)
    }

    @Published private(set) var installingSpeechModel: WhisperModelOption?
    @Published private(set) var stoppingSpeechDownload = false
    @Published private(set) var speechModelNotice: [WhisperModelOption: String] = [:]
    private var speechModelTask: Task<Void, Never>?

    func downloadSpeechModel(_ choice: WhisperModelOption) {
        let model = choice.recognitionModel
        guard speechModelTask == nil,
              model == transcriptionConfiguration.model.recognitionModel ||
              (model == .baseEnglish && featureFlags.granolaEnabled) else { return }
        installingSpeechModel = model
        speechModelNotice[model] = nil
        let engine = speechModelEngine
        speechModelTask = Task { @MainActor [weak self] in
            defer {
                self?.installingSpeechModel = nil
                self?.stoppingSpeechDownload = false
                self?.speechModelTask = nil
            }
            do {
                try await engine.installSpeechModel(model)
                try Task.checkCancellation()
                guard let self else { return }
                self.speechModelNotice[model] = "Model loaded on this Mac."
                if self.transcriptionConfiguration.model.recognitionModel == model {
                    await self.warmBackend()
                }
            } catch {
                self?.speechModelNotice[model] = Task.isCancelled
                    ? "Download stopped. Files already received may remain on this Mac."
                    : "Setup failed. Check your connection and free space, then try Download again."
            }
        }
    }

    func cancelSpeechDownload(for model: WhisperModelOption) {
        guard installingSpeechModel == model, let speechModelTask else { return }
        stoppingSpeechDownload = true
        speechModelTask.cancel()
    }

    func runSetupCheck() {
        analytics.track("setup_check_started")
        Task { @MainActor [weak self] in
            guard let self else { return }
            await self.refreshPermissions()
            await self.warmBackend()
        }
    }

    func warmBackend() async {
        let startedAt = Date()
        let expectedModel = transcriptionConfiguration.model
        let properties = backendAnalyticsProperties()
        analytics.track("engine_prepare_started", properties: properties)
        do {
            let summary = try await coordinator.prewarmBackend()
            guard !Task.isCancelled, transcriptionConfiguration.model == expectedModel else { return }
            if lastError == SpeechModelSetupError(model: expectedModel).localizedDescription { lastError = nil }
            backendDescription = summary
            var completedProperties = properties
            completedProperties["durationMs"] = .int(Self.analyticsMilliseconds(Date().timeIntervalSince(startedAt)))
            completedProperties["backend"] = .string("whisperkit")
            analytics.track("engine_prepare_completed", properties: completedProperties)
        } catch {
            guard !Task.isCancelled, transcriptionConfiguration.model == expectedModel,
                  !Self.isBenignModelLoadCancellation(error) else {
                preferencesLogger.info("Ignored canceled background model load")
                return
            }
            if error is SpeechModelSetupError {
                backendDescription = error.localizedDescription
                return
            }
            lastError = error.localizedDescription
            backendDescription = "Transcription backend unavailable"
            var failureProperties = properties
            failureProperties["durationMs"] = .int(Self.analyticsMilliseconds(Date().timeIntervalSince(startedAt)))
            failureProperties["reason"] = .string(Self.analyticsErrorReason(for: error))
            analytics.track("engine_prepare_failed", properties: failureProperties)
            analytics.track("model_load_failed", properties: failureProperties)
        }
    }

    func setWhisperModel(_ model: WhisperModelOption) {
        analytics.track("setting_changed", properties: ["setting": "model", "value": model.rawValue])
        updateTranscriptionConfiguration { $0.model = model }
    }

    func setDecodingMode(_ decodingMode: WhisperDecodingMode) {
        guard transcriptionConfiguration.decodingMode != decodingMode else { return }
        analytics.track("setting_changed", properties: ["setting": "decoding", "value": decodingMode.rawValue])
        updateTranscriptionConfiguration { $0.decodingMode = decodingMode }
    }

    func setResolveSpokenCorrections(_ enabled: Bool) {
        updateTranscriptionConfiguration { $0.resolveSpokenCorrections = enabled }
    }

    func setFillerWordPolicy(_ fillerWordPolicy: FillerWordPolicy) {
        analytics.track("setting_changed", properties: ["setting": "fillers", "value": fillerWordPolicy.rawValue])
        updateTranscriptionConfiguration { $0.fillerWordPolicy = fillerWordPolicy }
    }

    func setKeepContext(_ keepContext: Bool) {
        analytics.track("setting_changed", properties: ["setting": "keepContext", "value": String(keepContext)])
        updateTranscriptionConfiguration { $0.keepContext = keepContext }
    }

    func setTrimSilence(_ trimSilence: Bool) {
        analytics.track("setting_changed", properties: ["setting": "trimSilence", "value": String(trimSilence)])
        updateTranscriptionConfiguration { $0.trimSilence = trimSilence }
    }

    func setNormalizeAudio(_ normalizeAudio: Bool) {
        analytics.track("setting_changed", properties: ["setting": "normalizeAudio", "value": String(normalizeAudio)])
        updateTranscriptionConfiguration { $0.normalizeAudio = normalizeAudio }
    }

    func setWaveformSensitivity(_ sensitivity: Double) {
        let sanitizedSensitivity = Self.sanitizedWaveformSensitivity(sensitivity)
        guard waveformSensitivity != sanitizedSensitivity else { return }
        waveformSensitivity = sanitizedSensitivity
        defaults.set(sanitizedSensitivity, forKey: PreferenceKey.waveformSensitivity)
        coordinator.updateWaveformSensitivity(sanitizedSensitivity)
        analytics.track(
            "setting_changed",
            properties: [
                "setting": "waveformSensitivity",
                "value": String(format: "%.1f", sanitizedSensitivity)
            ]
        )
    }

    #if DEBUG
    func setHUDMotionTuning(_ tuning: HUDMotionTuning) {
        let sanitized = Self.sanitizedHUDMotionTuning(tuning)
        guard hudMotionTuning != sanitized else { return }
        hudMotionTuning = sanitized
        defaults.set(sanitized.pillResponse, forKey: PreferenceKey.hudPillResponse)
        defaults.set(sanitized.micFadeOutDuration, forKey: PreferenceKey.hudMicFadeOutDuration)
        defaults.set(sanitized.appCueFadeInDuration, forKey: PreferenceKey.hudAppCueFadeInDuration)
        defaults.set(sanitized.waveformFadeInDuration, forKey: PreferenceKey.hudWaveformFadeInDuration)
        hudController.viewModel.setMotionTuning(sanitized)
    }

    func resetHUDMotionTuning() {
        setHUDMotionTuning(.default)
    }

    private var canPreviewHUDMotion: Bool { canRefreshIdleLogo }

    func previewHUDMotionTransition() {
        guard canPreviewHUDMotion else { return }
        hudMotionPreviewTask?.cancel()
        let previewBars = [
            0.10, 0.22, 0.38, 0.58, 0.76, 0.92, 0.68, 0.48,
            0.34, 0.62, 0.86, 0.72, 0.52, 0.32, 0.20, 0.12
        ]
        hudController.update(with: .logoIdle)
        hudMotionPreviewTask = Task { @MainActor [weak self] in
            try? await Task.sleep(for: .milliseconds(300))
            guard !Task.isCancelled,
                  let self,
                  self.canPreviewHUDMotion else { return }
            self.hudController.update(with: HUDState(
                visualState: .recording(triggerMode: .holdToTalk, showsHint: false),
                subtitle: "",
                level: 0.7,
                waveformLevels: previewBars,
                isVisible: true,
                showsSubtitle: false
            ))
            try? await Task.sleep(for: .milliseconds(1_100))
            guard !Task.isCancelled, self.canPreviewHUDMotion else { return }
            self.hudController.update(with: HUDState(
                visualState: .transcribing,
                subtitle: "",
                level: 0,
                waveformLevels: Array(repeating: 0, count: 16),
                isVisible: true,
                showsSubtitle: false
            ))
            try? await Task.sleep(for: .milliseconds(850))
            guard !Task.isCancelled, self.canPreviewHUDMotion else { return }
            self.hudController.update(with: HUDState(
                visualState: .copied,
                subtitle: "",
                level: 0,
                waveformLevels: Array(repeating: 0, count: 16),
                isVisible: true,
                showsSubtitle: false
            ))
            try? await Task.sleep(for: .milliseconds(900))
            guard !Task.isCancelled, self.canPreviewHUDMotion else { return }
            let previewError = "Nothing was captured. Check your microphone and try again."
            self.hudController.update(with: HUDState(
                visualState: .error(message: previewError),
                subtitle: "",
                level: 0,
                waveformLevels: Array(repeating: 0, count: 16),
                isVisible: true,
                showsSubtitle: false
            ))
            try? await Task.sleep(for: .milliseconds(
                HUDTerminalTiming.displayMilliseconds(for: .error(message: previewError))
            ))
            guard !Task.isCancelled, self.canPreviewHUDMotion else { return }
            self.hudController.update(with: .logoIdle)
        }
    }
    #endif

    func setSpeechPauseBehavior(_ behavior: SpeechPauseBehavior) {
        updateTranscriptionConfiguration { $0.speechPauseBehavior = behavior }
    }

    func setLivePreviewEnabled(_ livePreviewEnabled: Bool) {
        analytics.track("setting_changed", properties: ["setting": "livePreviewEnabled", "value": String(livePreviewEnabled)])
        updateTranscriptionConfiguration { $0.livePreviewEnabled = livePreviewEnabled }
    }

    func setTapStopsOnNextKeyPress(_ enabled: Bool) {
        analytics.track("setting_changed", properties: ["setting": "tapStopsOnNextKeyPress", "value": String(enabled)])
        updateTranscriptionConfiguration { $0.tapStopsOnNextKeyPress = enabled }
    }

    func setAppAwarePolishingEnabled(_ enabled: Bool) {
        analytics.track("setting_changed", properties: ["setting": "appAwarePolishingEnabled", "value": String(enabled)])
        updateTranscriptionConfiguration { $0.appAwarePolishingEnabled = enabled }
    }

    func setPressEnterCommandEnabled(_ enabled: Bool) {
        analytics.track("setting_changed", properties: ["setting": "pressEnterCommandEnabled", "value": String(enabled)])
        updateTranscriptionConfiguration { $0.pressEnterCommandEnabled = enabled }
    }

    func setPressEnterCommandPhrase(_ phrase: String) {
        let sanitized = DictationCommandPhrase.sanitizedForStorage(phrase)
        analytics.track(
            "setting_changed",
            properties: [
                "setting": "pressEnterCommandPhrase",
                "value": sanitized.trimmingCharacters(in: .whitespaces).isEmpty
                    ? "empty"
                    : (sanitized == DictationCommandPhrase.defaultValue ? "default" : "custom")
            ]
        )
        updateTranscriptionConfiguration { $0.pressEnterCommandPhrase = sanitized }
    }

    @discardableResult
    func saveVocabularyAddition(_ updated: String, applicationID: String?, fromTray: Bool = false) -> UUID {
        let addition = VocabularyChange(before: transcriptionConfiguration.vocabularyText, after: updated,
                                          applicationID: applicationID)
        setVocabularyText(updated)
        lastVocabularyChange = addition
        if fromTray { hudController.viewModel.dictionaryUndoID = addition.id }
        return addition.id
    }

    func moveVocabularyRule(_ rule: VocabularyScopeRule, to destination: String?) throws {
        let before = transcriptionConfiguration.vocabularyText
        let updated = try rule.moving(to: destination, current: before)
        setVocabularyText(updated)
        lastVocabularyChange = VocabularyChange(before: before, after: updated, applicationID: destination,
                                                movedSpelling: rule.spelling)
    }

    @discardableResult
    func undoVocabularyChange(_ id: UUID) -> Bool {
        guard let previous = lastVocabularyChange?.restoring(id, current: transcriptionConfiguration.vocabularyText)
        else { return false }
        setVocabularyText(previous)
        return true
    }

    private func clearVocabularyUndo() {
        lastVocabularyChange = nil
        hudController.viewModel.dictionaryUndoID = nil
        if hudController.viewModel.dictionaryFeedback == .added {
            dictionaryFeedbackTask?.cancel()
            hudController.viewModel.dictionaryFeedback = .idle
        }
    }

    func setCurrentVocabularyEnabled(_ enabled: Bool) {
        updateTranscriptionConfiguration { $0.currentVocabularyEnabled = enabled }
    }

    func setVocabularyText(_ vocabularyText: String) {
        clearVocabularyUndo()
        analytics.track(
            "setting_changed",
            properties: [
                "setting": "vocabularyText",
                "value": vocabularyText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? "empty" : "custom"
            ]
        )
        updateTranscriptionConfiguration { $0.vocabularyText = vocabularyText }
    }

    func resetToRecommendedPreset() {
        analytics.track("recommended_preset_reset")
        setDecodingMode(TranscriptionConfiguration().decodingMode)
    }

    func setHoldToTalkEnabled(_ isEnabled: Bool) {
        setHotkeyEnabled(isEnabled, for: .holdToTalk)
    }

    func setTapToStartStopEnabled(_ isEnabled: Bool) {
        setHotkeyEnabled(isEnabled, for: .tapToStartStop)
    }

    func setScribeEnabled(_ isEnabled: Bool) {
        guard featureFlags.scribeEnabled else { return }
        setHotkeyEnabled(isEnabled, for: .scribe)
    }

    func setPrimaryTriggerMode(_ mode: DictationTriggerMode) {
        guard primaryTriggerMode != mode || holdToTalkBinding.isEnabled == tapToStartStopBinding.isEnabled else { return }
        analytics.track("shortcut_mode_changed", properties: ["mode": mode.rawValue])

        switch mode {
        case .holdToTalk:
            holdToTalkBinding.isEnabled = true
            tapToStartStopBinding.isEnabled = false
        case .tapToStartStop:
            holdToTalkBinding.isEnabled = false
            tapToStartStopBinding.isEnabled = true
        }

        persist(binding: holdToTalkBinding)
        persist(binding: tapToStartStopBinding)
        refreshRegisteredHotkeys()
    }

    func setShortcut(_ shortcut: HotkeyConfiguration, for action: HotkeyAction) {
        guard action != .scribe || featureFlags.scribeEnabled else { return }
        guard action.supports(shortcut) else {
            shortcutValidationMessage = "\(action.displayName) shortcut rejected. \(action.shortcutRuleDescription)"
            return
        }

        var binding = hotkeyBinding(for: action)
        guard binding.shortcut != shortcut else { return }
        binding.shortcut = shortcut
        guard validateHotkeyCandidate(binding, stage: "change") else { return }
        shortcutValidationMessage = nil
        analytics.track("shortcut_changed", properties: ["shortcut": action.rawValue])
        assignHotkeyBinding(binding)
        persist(binding: binding)
        refreshRegisteredHotkeys()
    }

    private func setHotkeyEnabled(_ isEnabled: Bool, for action: HotkeyAction) {
        var binding = hotkeyBinding(for: action)
        guard binding.isEnabled != isEnabled else { return }
        binding.isEnabled = isEnabled
        guard validateHotkeyCandidate(binding, stage: "enable") else { return }
        shortcutValidationMessage = nil
        analytics.track(
            "shortcut_enabled_changed",
            properties: ["shortcut": action.rawValue, "enabled": String(isEnabled)]
        )
        assignHotkeyBinding(binding)
        persist(binding: binding)
        refreshRegisteredHotkeys()
    }

    private func validateHotkeyCandidate(_ candidate: HotkeyBinding, stage: String) -> Bool {
        var bindings = currentHotkeyBindings
        guard let index = bindings.firstIndex(where: { $0.action == candidate.action }) else { return false }
        bindings[index] = candidate
        let enabled = bindings.filter(\.isEnabled)
        for leftIndex in enabled.indices {
            for rightIndex in enabled.indices where rightIndex > leftIndex {
                guard enabled[leftIndex].shortcut.conflicts(with: enabled[rightIndex].shortcut) else { continue }
                shortcutValidationMessage = "\(enabled[leftIndex].action.displayName) and \(enabled[rightIndex].action.displayName) need different shortcuts."
                analytics.track(
                    "shortcut_conflict_detected",
                    properties: ["shortcut": candidate.action.rawValue, "stage": stage]
                )
                return false
            }
        }
        return true
    }

    private func hotkeyBinding(for action: HotkeyAction) -> HotkeyBinding {
        switch action {
        case .holdToTalk: return holdToTalkBinding
        case .tapToStartStop: return tapToStartStopBinding
        case .scribe: return scribeBinding
        }
    }

    private func assignHotkeyBinding(_ binding: HotkeyBinding) {
        switch binding.action {
        case .holdToTalk: holdToTalkBinding = binding
        case .tapToStartStop: tapToStartStopBinding = binding
        case .scribe: scribeBinding = binding
        }
    }

    func setShortcutRecordingActive(_ isActive: Bool) {
        coordinator.setHotkeysPaused(isActive)
    }

    @discardableResult
    func copyTranscript(_ item: TranscriptHistoryItem, whileCurrent: @MainActor () -> Bool = { true }) -> Bool {
        guard whileCurrent(), historyArchive.containsCurrent(item) else { return false }
        transcriptCopyFeedbackTask?.cancel()
        let attempt = transcriptCopyFeedback.begin(item.id)
        let copied = TranscriptCopyCommit.copyCurrent(item.text, authorized: { [self] in
            whileCurrent() && historyArchive.containsCurrent(item)
        }) { [self] in
            if !item.isComposeResult {
                let wordCount = Self.wordCount(in: item.text)
                analytics.track(
                    "transcript_copied",
                    properties: [
                        "sessionID": .string(item.analyticsSessionID ?? "history-only"),
                        "charactersBucket": .string(Self.countBucket(item.text.count)),
                        "characterCount": .int(item.text.count),
                        "wordsBucket": .string(Self.countBucket(wordCount)),
                        "wordCount": .int(wordCount)
                    ]
                )
                if Date().timeIntervalSince(item.createdAt) <= AnalyticsTuning.followUpWindow {
                    analytics.track(
                        "manual_copy_after_dictation",
                        properties: [
                            "sessionID": .string(item.analyticsSessionID ?? "history-only"),
                            "secondsSinceTranscript": .double(Self.analyticsSeconds(Date().timeIntervalSince(item.createdAt))),
                            "characterCount": .int(item.text.count),
                            "wordCount": .int(wordCount)
                        ]
                    )
                }
            }
        }
        if transcriptCopyFeedback.finish(attempt, copied: copied) {
            transcriptCopyFeedbackTask = Task { @MainActor [weak self] in
                do { try await Task.sleep(for: .seconds(copied ? 1.2 : 4)) } catch { return }
                self?.transcriptCopyFeedback.expire(attempt)
            }
        }
        return copied
    }

    func deleteHistoryEntry(_ snapshot: TranscriptHistoryItem) -> Bool {
        guard let next = historyArchive.removing(snapshot) else { return false }
        if let data = next.data, !writeTranscriptHistory(data) { return false }
        let wasLatest = transcriptHistory.first?.id == snapshot.id
        historyArchive = next
        unsavedHistoryIDs.remove(snapshot.id)
        historyRetention.removed(snapshot.id, wasLatest: wasLatest)
        if !snapshot.isComposeResult { coordinator.dismissRecovery(for: snapshot.analyticsSessionID) }
        activeEndingCapture?.discardIfSourceExpired()
        if temporaryTranscriptID == nil {
            temporaryExpiry?.cancel()
            temporaryExpiry = nil
        }
        forgetOriginalWords(for: snapshot.id)
        refreshHUDCanCopyLast()
        return true
    }

    func exportTranscriptHistory(includeOriginals: Bool, limitingTo ids: Set<UUID>? = nil,
                                 expectedRevision: UUID? = nil, whileCurrent: @MainActor () -> Bool = { true }) {
        let revision = transcriptHistoryRevision
        guard whileCurrent(), expectedRevision == nil || revision == expectedRevision else {
            lastError = "History changed. Review the current entries and export again."
            return
        }
        let key = PreferenceKey.transcriptHistory
        guard let export = TranscriptHistoryExport(
            history: transcriptHistory, ids: ids, revision: revision, unsaved: unsavedHistoryIDs,
            stored: defaults.data(forKey: key), includeOriginals: includeOriginals
        ) else { return }
        let entries = export.entries

        let panel = NSSavePanel()
        if let markdownType = UTType(filenameExtension: "md") {
            panel.allowedContentTypes = [markdownType]
        }
        panel.nameFieldStringValue = "Cadence-Dictation-History.md"
        let count = entries.count == 1 ? "1 entry" : "\(entries.count) entries"
        panel.message = includeOriginals
            ? "Export \(count), including original Compose dictation. Choose a private location."
            : "Export \(count) without separate Compose originals. Choose a private location."
        panel.canCreateDirectories = true

        guard panel.runModal() == .OK, let url = panel.url else { return }

        guard let markdown = export.markdown(
            ifRevision: transcriptHistoryRevision, unsaved: unsavedHistoryIDs,
            stored: defaults.data(forKey: key), selectionIsCurrent: whileCurrent()
        ) else {
            lastError = "History changed while the save panel was open. Review the current entries and export again."
            return
        }
        do {
            try markdown.write(to: url, atomically: true, encoding: .utf8)
            lastError = nil
        } catch {
            lastError = "Cadence could not save your dictation history."
        }
    }

    func setAnalyticsEnabled(_ isEnabled: Bool) {
        guard analyticsEnabled != isEnabled else { return }
        analyticsEnabled = isEnabled
        defaults.set(isEnabled, forKey: PreferenceKey.analyticsEnabled)
        analytics.setEnabled(isEnabled)
    }

    func setShowsShortcutDock(_ isVisible: Bool) {
        guard showsShortcutDock != isVisible else { return }
        showsShortcutDock = isVisible
        defaults.set(isVisible, forKey: PreferenceKey.showsShortcutDock)
        analytics.track("shortcut_dock_visibility_changed", properties: ["visible": String(isVisible)])
    }

    func setSavesTranscriptHistory(_ enabled: Bool) {
        historyRetention.setEnabled(enabled)
        defaults.set(enabled, forKey: PreferenceKey.savesTranscriptHistory)
        if !enabled { replaceOriginalWords(with: nil) }
        refreshHUDCanCopyLast()
    }

    func forgetTemporaryTranscript(_ id: UUID) {
        guard temporaryTranscriptID == id else { return }
        temporaryExpiry?.cancel()
        temporaryExpiry = nil
        coordinator.dismissRecovery(for: historyRetention.temporary?.dictationSession)
        historyRetention.forget(id)
        activeEndingCapture?.discardIfSourceExpired()
        refreshHUDCanCopyLast()
    }

    func temporaryUnsentText(_ id: UUID) -> DictationUnsentText? {
        historyRetention.unsentText(for: id)
    }

    func copyTemporaryUnsentText(
        _ id: UUID, reviewed unsent: DictationUnsentText, whileCurrent: @MainActor () -> Bool = { true }
    ) -> Bool {
        TranscriptCopyCommit.copyResolved { [self] in
            guard whileCurrent(), let current = temporaryUnsentText(id), current == unsent else { return nil }
            return current.remainder
        }
    }

    func copyUnsentText(_ item: TranscriptHistoryItem, whileCurrent: @MainActor () -> Bool = { true }) -> Bool {
        TranscriptCopyCommit.copyResolved { [self] in
            guard whileCurrent(), historyArchive.containsCurrent(item) else { return nil }
            return item.unsentText?.remainder
        }
    }

    func copyDictationRemainder(after ending: String, occurrence: Int? = nil, from source: InterruptedDictationSource) -> Bool {
        TranscriptCopyCommit.copyResolved { [self] in
            source.remainder(after: ending, occurrence: occurrence, archive: historyArchive, retention: historyRetention)
        }
    }

    func stopEndingCapture(id: UUID) {
        guard endingCaptureID == id, isRecordingEnding else { return }
        activeEndingCapture?.stop()
    }

    func cancelEndingCapture(id: UUID) {
        guard endingCaptureID == id else { return }
        activeEndingCapture?.discard()
    }

    func makeEndingRecorder(for source: InterruptedDictationSource) -> DictationEndingRecorder {
        let id = UUID()
        let recorder = coordinator.makeEndingRecorder { [weak self] in
            guard let self else { return false }
            return source.isCurrent(archive: self.historyArchive, retention: self.historyRetention)
        }
        recorder.onCaptureOwnershipChanged = { [weak self] owner, active in
            guard let self else { return }
            if active {
                self.activeEndingCapture = owner
                // A single review can record several takes. A control from a
                // discarded take must never stop the next one.
                self.endingCaptureID = UUID()
            } else if self.activeEndingCapture === owner {
                self.activeEndingCapture = nil
                self.endingCaptureID = nil
            }
        }
        recorder.onRecordingChanged = { [weak self] recording in
            if recording { self?.endingRecordingID = id }
            else if self?.endingRecordingID == id { self?.endingRecordingID = nil }
        }
        return recorder
    }

    func copyReviewedDictation(_ edit: String, from source: InterruptedDictationSource) -> Bool {
        guard let text = source.reviewedText(edit, archive: historyArchive, retention: historyRetention) else { return false }
        return TranscriptCopyCommit.copyCurrent(text, authorized: { [self] in
            source.isCurrent(archive: historyArchive, retention: historyRetention)
        })
    }

    func copyTemporaryTranscript(_ id: UUID, whileCurrent: @MainActor () -> Bool = { true }) -> Bool {
        TranscriptCopyCommit.copyResolved { [self] in
            whileCurrent() ? historyRetention.words(for: id) : nil
        }
    }

    private func shouldArchive(_ text: String, permit: UUID?, sourceID: UUID? = nil,
                               dictationSession: String? = nil, notice: DictationDeliveryNotice? = nil,
                               stoppedAfterUTF16: Int? = nil) -> Bool {
        temporaryExpiry?.cancel()
        temporaryExpiry = nil
        let archive = historyRetention.route(text, permit: permit, sourceID: sourceID,
                                             dictationSession: dictationSession, notice: notice,
                                             stoppedAfterUTF16: stoppedAfterUTF16)
        activeEndingCapture?.discardIfSourceExpired()
        if archive { return true }
        replaceOriginalWords(with: nil)
        if let entry = historyRetention.temporary {
            let id = entry.id
            let deadline = entry.deadline
            temporaryExpiry = Task { [weak self] in
                do { try await ContinuousClock().sleep(until: deadline) } catch { return }
                self?.forgetTemporaryTranscript(id)
            }
        }
        refreshHUDCanCopyLast()
        return false
    }

    var missedDictation: HUDViewModel.CopyTarget? {
        guard canRefreshIdleLogo, voiceSessionArbiter.activeKind == nil else { return nil }
        return hudController.viewModel.missedDictation
    }

    func copyMissedDictation(_ displayed: HUDViewModel.CopyTarget) {
        guard missedDictation?.revision == displayed.revision else { return }
        hudController.viewModel.requestCopy(.full, from: displayed)
    }

    private func refreshHUDCanCopyLast() {
        let model = hudController.viewModel
        if historyRetention.usesArchive {
            let item = transcriptHistory.first
            model.updateCopyTarget(id: item?.id, hasUnsentText: item?.unsentText != nil, notice: item?.deliveryNotice)
        } else {
            let id = temporaryTranscriptID
            model.updateCopyTarget(id: id, hasUnsentText: id.flatMap(temporaryUnsentText) != nil, notice: temporaryDeliveryNotice)
        }
    }

    private func captureDictionaryTerm(from source: SelectionCaptureSource) {
        dictionaryFeedbackTask?.cancel()
        hudController.viewModel.dictionaryFeedback = .capturing
        do {
            guard let capture = try selectionCaptureService.capture(from: source) else {
                finishDictionaryCapture(.nothingSelected)
                return
            }
            guard let updatedVocabulary = VocabularyTextAppender.appending(
                capture.text,
                to: transcriptionConfiguration.vocabularyText,
                applicationID: capture.applicationID
            ) else {
                finishDictionaryCapture(.failed)
                return
            }
            saveVocabularyAddition(updatedVocabulary, applicationID: capture.applicationID, fromTray: true)
            finishDictionaryCapture(.added)
        } catch {
            finishDictionaryCapture(.failed)
        }
    }

    private func finishDictionaryCapture(_ outcome: DictionaryCaptureOutcome) {
        switch outcome {
        case .added:
            hudController.viewModel.dictionaryFeedback = .added
        case .nothingSelected:
            hudController.viewModel.dictionaryFeedback = .nothingSelected
        case .failed:
            hudController.viewModel.dictionaryFeedback = .failed
        }
        dictionaryFeedbackTask = Task { @MainActor [weak self] in
            do { try await Task.sleep(for: .seconds(2)) } catch { return }
            self?.hudController.viewModel.dictionaryFeedback = .idle
        }
        analytics.track("dictionary_capture_completed", properties: outcome.analyticsProperties)
    }

    private func hideHUD(for duration: HUDHideDuration) {
        hudVisibilityController.hide(for: duration)
        analytics.track("hud_visibility_changed", properties: ["action": duration.rawValue])
    }

    var isCadenceBarHidden: Bool {
        !hudVisibility.showsIdleBar
    }

    func showCadenceBar() {
        hudVisibilityController.show()
        analytics.track("hud_visibility_changed", properties: ["action": "show"])
        if permissions.allRequiredGranted, canRefreshIdleLogo {
            coordinator.presentLogoIdle()
        }
    }

    private func bindHUDVisibility() {
        hudVisibilityController.onChange = { [weak self] visibility in
            guard let self else { return }
            self.hudVisibility = visibility
            self.applyHUDIdleVisibilityPolicy()
            if visibility.showsIdleBar, self.permissions.allRequiredGranted, self.canRefreshIdleLogo {
                self.coordinator.presentLogoIdle()
            }
        }
        applyHUDIdleVisibilityPolicy()
    }

    private func applyHUDIdleVisibilityPolicy() {
        let showsIdleBar = HUDIdleVisibilityPolicy.showsIdleBar(
            visibility: hudVisibility,
            permissionsGranted: permissions.allRequiredGranted
        )
        hudController.setIdleSuppressed(!showsIdleBar)
    }

    private var isDictationIdle: Bool {
        state == .idle && coordinator.canYieldPresentation
    }

    private var canRefreshIdleLogo: Bool {
        guard coordinator.canRefreshIdleLogo, interruptedScribeRefinement == nil else { return false }
        switch scribeState {
        case .idle, .cancelled, .succeeded, .persistentMemoryProposal, .persistentMemoryForgetProposal, .memoryNotice:
            return true
        default:
            return false
        }
    }

    func setDictationActivationSoundEnabled(_ enabled: Bool) {
        guard dictationActivationSoundEnabled != enabled else { return }
        dictationActivationSoundEnabled = enabled
        DictationSoundFeedbackPreference.setActivation(
            enabled,
            defaults: defaults,
            service: feedbackService
        )
    }

    func setDictationCompletionSoundEnabled(_ enabled: Bool) {
        guard dictationCompletionSoundEnabled != enabled else { return }
        dictationCompletionSoundEnabled = enabled
        DictationSoundFeedbackPreference.setCompletion(
            enabled,
            defaults: defaults,
            service: feedbackService
        )
    }

    private var currentHotkeyBindings: [HotkeyBinding] {
        Self.currentHotkeyBindings(
            hold: holdToTalkBinding,
            tap: tapToStartStopBinding,
            scribe: scribeBinding
        )
    }

    private func bindCoordinator() {
        coordinator.destinations.onChange = { [weak self] question in
            guard let self else { return }
            self.dictationDestination = question
            self.hudController.showDestination(question) { [weak self] action, id in
                self?.chooseDictationDestination(action, for: id)
            }
        }
        coordinator.onStartupChange = { [weak self] id in
            guard let self else { return }
            if let id { self.dictationPermit = (id, self.historyRetention.permit) }
            self.startingDictationID = id
        }
        coordinator.onStateChange = { [weak self] state in
            guard let self else { return }
            self.state = state
            if case .listening = state {
                self.clearTransientCaptureErrorIfNeeded()
                self.interruptScribeRefinementForDictationIfNeeded()
            } else if case .idle = state {
                self.restoreInterruptedScribeRefinementIfReady()
            }
        }

        coordinator.onHUDChange = { [weak self] hudState in
            guard let self else { return }
            self.hudState = hudState
            self.restoreInterruptedScribeRefinementIfReady()
        }

        coordinator.onTranscript = { [weak self] transcript, sessionID, recognized, notice in
            self?.clearTransientCaptureErrorIfNeeded()
            self?.appendTranscriptToHistory(transcript, sessionID: sessionID, recognized: recognized, notice: notice)
            self?.livePreviewConfirmedText = ""
            self?.livePreviewUnconfirmedText = ""
        }

        coordinator.onDeliveryNotice = { [weak self] sessionID, notice, stoppedAfter in
            // The transcript is saved before insertion. Only annotate that
            // recording, even if another entry appeared or history was cleared.
            guard let self else { return }
            defer { self.refreshHUDCanCopyLast() }
            if self.historyRetention.annotateTemporary(session: sessionID, notice: notice, stoppedAfterUTF16: stoppedAfter) { return }
            guard let index = self.transcriptHistory.firstIndex(where: {
                $0.analyticsSessionID == sessionID && !$0.isComposeResult
            }) else { return }
            let current = self.transcriptHistory[index]
            guard current.deliveryNotice != notice || current.stoppedAfterUTF16 != stoppedAfter else { return }
            self.historyArchive.annotate(at: index, notice: notice, stoppedAfterUTF16: stoppedAfter)
            self.persistTranscriptHistory(changed: current.id)
        }

        coordinator.onPreviewTranscript = { [weak self] preview in
            if !preview.confirmedText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ||
                !preview.unconfirmedText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                self?.clearTransientCaptureErrorIfNeeded()
            }
            self?.livePreviewConfirmedText = preview.confirmedText
            self?.livePreviewUnconfirmedText = preview.unconfirmedText
        }

        coordinator.onError = { [weak self] message in
            self?.lastError = message
        }

        coordinator.onPermissionsBlocked = { [weak self] in
            self?.showPermissionSetup()
        }

        coordinator.onBackendStatus = { [weak self] summary in
            guard let self, self.coordinator.currentSpeechModel == self.transcriptionConfiguration.model else { return }
            self.backendDescription = summary
        }

        hudController.viewModel.onCopyRecovery = { [weak self] target, choice in
            guard let self else { return }
            let id = target.id
            // A new recording can keep the previously latest transcript in
            // History. Copy Last must still belong to the displayed revision.
            let current = { self.hudController.viewModel.canCopy(choice, from: target) }
            guard current() else { return }
            let copied: Bool
            if self.historyRetention.usesArchive {
                copied = HUDCopyLastAction.perform(history: self.transcriptHistory, displayedID: id) { item in
                    choice == .unsent
                        ? self.copyUnsentText(item, whileCurrent: current)
                        : self.copyTranscript(item, whileCurrent: current)
                }
            } else {
                guard self.temporaryTranscriptID == id else { return }
                if choice == .unsent {
                    guard let unsent = self.temporaryUnsentText(id) else { return }
                    copied = self.copyTemporaryUnsentText(id, reviewed: unsent, whileCurrent: current)
                } else {
                    copied = self.copyTemporaryTranscript(id, whileCurrent: current)
                }
            }
            self.hudController.showCopyResult(copied, choice: choice, for: target)
        }

        hudController.viewModel.onUndoDictionaryAddition = { [weak self] id in
            _ = self?.undoVocabularyChange(id)
        }

        hudController.onAddToDictionary = { [weak self] source in
            guard let self else { return }
            self.captureDictionaryTerm(from: source)
        }

        hudController.onHide = { [weak self] duration in
            guard let self else { return }
            self.hideHUD(for: duration)
        }

        refreshHUDCanCopyLast()
    }

    var canReconnectKeyboardShortcuts: Bool {
        voiceSessionArbiter.activeKind == nil && startingDictationID == nil
            && scribeStartup == nil && activeScribeTriggerMode == nil
    }

    func reconnectKeyboardShortcuts() {
        guard canReconnectKeyboardShortcuts else { return }
        let current = permissionsService.coreSnapshot(screenRecordingGranted: permissions.screenRecordingGranted)
        let granted = current.accessibilityGranted && current.inputMonitoringGranted
        shortcutReceipts.removeAll()
        let connected = hotkeyService.reconnect(accessGranted: granted)
        if !granted {
            shortcutReconnectNotice = "Check Accessibility and Input Monitoring in Settings."
        } else {
            shortcutReconnectNotice = connected
                ? "Reconnected. Try a shortcut in another app."
                : "Couldn’t reconnect. Finish editing shortcuts and try again."
        }
        if current != permissions { Task { await refreshPermissions(includeScreenRecording: false) } }
    }

    private func bindHotkeyDiagnostics() {
        hotkeyService.onShortcutReceipt = { [weak self] action, receipt in
            guard let self, self.shortcutReceipts[action] != receipt else { return }
            self.shortcutReceipts[action] = receipt
            self.shortcutReconnectNotice = nil
        }
        hotkeyService.onRecognitionDelay = { [weak self] release, elapsed in
            self?.dictationTimings.recordShortcut(release: release, nanoseconds: elapsed)
        }
        hotkeyService.onDiagnosticsEvent = { [weak self] name, properties in
            self?.analytics.track(name, properties: properties)
        }

        hotkeyService.onObservedKeyEvent = { [weak self] event in
            self?.handleObservedKeyEvent(event)
        }
    }

    private func bindPermissionRefresh() {
        DesktopSessionEvents.observe(suspend: { [weak self] _ in
            self?.hotkeyService.suspendForDesktopSession()
            self?.coordinator.keepPendingDictation()
            self?.activeEndingCapture?.discard()
            self?.meetingExcerptPlayer.suspend()
            self?.scribeScreenDraftReviewController.cancel()
            self?.scribeCoordinator.hideMemoryNoticeOnSleep()
        }, refresh: { [weak self] event in
            if event != .NSSystemClockDidChange {
                self?.hotkeyService.resumeDesktopSession()
                Task { await self?.refreshPermissions(includeScreenRecording: false) }
            }
            self?.scribePersistentMemoryRuntime?.refreshPausedDraftDeadline()
            self?.scribeCoordinator.refreshMemoryDeadlines()
        }).store(in: &cancellables)

        NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)
            .receive(on: RunLoop.main)
            .sink { [weak self] _ in
                Task { await self?.refreshPermissions() }
            }
            .store(in: &cancellables)

    }

    private func schedulePermissionRefreshBurst() {
        // A newer click supersedes any in-flight burst instead of stacking a
        // second one on top of it.
        permissionRefreshBurstGeneration += 1
        let generation = permissionRefreshBurstGeneration
        Task {
            for nanoseconds in [300_000_000, 1_000_000_000, 2_500_000_000] {
                try? await Task.sleep(nanoseconds: UInt64(nanoseconds))
                guard generation == self.permissionRefreshBurstGeneration, !Task.isCancelled else { return }
                await self.refreshPermissions()
            }
        }
    }

    private func startCalendarDetectionLoop() {
        guard featureFlags.granolaEnabled else { return }
        calendarDetectionTimer?.invalidate()
        calendarDetectionTimer = Timer.scheduledTimer(withTimeInterval: 30, repeats: true) { [weak self] _ in
            Task { @MainActor [weak self] in
                guard let self else { return }
                await self.refreshUpcomingCalendarMeetings()
                self.evaluateCalendarMeetingDetection()
            }
        }
    }

    private func evaluateCalendarMeetingDetection(now: Date = Date()) {
        guard featureFlags.granolaEnabled, googleCalendarConnectionState.isConnected,
              !isConnectingGoogleCalendar else {
            detectedCalendarMeeting = nil
            return
        }
        // A transient refresh omission must not repeat a reminder. Drop the
        // deduplication key when the meeting ends, even during an offline spell.
        promptedCalendarEvents = promptedCalendarEvents.filter { $0.value > now }
        if let event = detectedCalendarMeeting, !isCurrentCalendarEvent(event) { detectedCalendarMeeting = nil }
        guard detectedCalendarMeeting == nil,
              let event = meetingDetectionService.nextPrompt(
                from: upcomingCalendarMeetings,
                now: now,
                promptedEventIDs: Set(promptedCalendarEvents.keys)
              )
        else {
            return
        }

        promptedCalendarEvents[event.id] = event.endDate
        detectedCalendarMeeting = event
        deliverMeetingDetectionNotification(for: event)
        analytics.track("calendar_meeting_detected")
    }

    func setShowsCalendarReminderTitles(_ enabled: Bool, for scope: UUID) {
        guard scope == calendarReminderScope, enabled != showsCalendarReminderTitles else { return }
        guard !enabled || (featureFlags.granolaEnabled && googleCalendarConnectionState.isConnected &&
                           !isConnectingGoogleCalendar) else { return }
        showsCalendarReminderTitles = enabled
        if !enabled { retireCalendarReminder() }
    }

    private static func removeCalendarReminder(_ id: String) {
        let center = UNUserNotificationCenter.current()
        center.removePendingNotificationRequests(withIdentifiers: [id])
        center.removeDeliveredNotifications(withIdentifiers: [id])
    }

    private func retireCalendarReminder() {
        guard let id = calendarReminderID else { return }
        calendarReminderID = nil
        Self.removeCalendarReminder(id)
    }

    private func ownsCalendarReminder(_ id: String, generation: UUID) -> Bool {
        guard calendarReminderID == id, calendarGeneration == generation,
              let event = detectedCalendarMeeting else { return false }
        return isCurrentCalendarEvent(event)
    }

    private func deliverMeetingDetectionNotification(for event: GoogleCalendarEvent) {
        #if DEBUG
        if recordingJourney != nil { return }
        #endif
        guard detectedCalendarMeeting == event, isCurrentCalendarEvent(event) else { return }
        retireCalendarReminder()
        let generation = calendarGeneration
        let reminder = CalendarMeetingReminder(event: event, includeTitle: showsCalendarReminderTitles)
        let id = reminder.identifier
        calendarReminderID = id
        Task { @MainActor [weak self] in
            guard self?.ownsCalendarReminder(id, generation: generation) == true else { return }
            let center = UNUserNotificationCenter.current()
            do {
                guard try await center.requestAuthorization(options: [.alert, .sound]),
                      self?.ownsCalendarReminder(id, generation: generation) == true else {
                    if self?.calendarReminderID == id { self?.retireCalendarReminder() }
                    return
                }
                let content = UNMutableNotificationContent()
                content.title = "Meeting starting"
                content.body = reminder.body
                content.sound = .default
                try await center.add(UNNotificationRequest(identifier: id, content: content, trigger: nil))
                // Removal while add was suspended may have arrived too early.
                // Only remove this attempt, even for a repeated provider event.
                if self?.ownsCalendarReminder(id, generation: generation) != true {
                    Self.removeCalendarReminder(id)
                }
            } catch {
                if self?.calendarReminderID == id { self?.retireCalendarReminder() }
            }
        }
    }

    private func refreshRegisteredHotkeys() {
        coordinator.updateHotkeyBindings(sanitizedHotkeyBindings())
        shortcutReceipts.removeAll()
        shortcutReconnectNotice = nil
    }

    var configuredScribeProviderKind: ScribeProviderKind? {
        scribeProviderV2Controller.configuredKind
    }

    var configuredScribeProviderIsEnabled: Bool {
        scribeProviderV2Controller.configuredProviderIsEnabled
    }

    var configuredScribeRecipient: String? {
        scribeProviderV2Controller.configuredRecipient
    }

    var savedScribeProviders: [ScribeSavedProvider] { scribeProviderV2Controller.savedProviders }
    @Published private(set) var isUpdatingSavedProvider = false
    @Published private(set) var savedProviderNotice: String?

    var onDeviceScribeUnavailableReason: String? {
        OnDeviceScribeService.unavailableReason
    }

    func selectOnDeviceScribeProvider() async throws {
        try await scribeProviderV2Controller.selectOnDevice(
            activeAction: scribeCoordinator.activeProviderActionIdentity,
            mayCommit: { self.scribeCoordinator.activeProviderActionIdentity == nil }
        )
        scribeProviderReadiness = scribeProviderV2Controller.readiness
    }

    func presentScribeProviderSetup() {
        guard featureFlags.scribeEnabled, !isScribeProviderSetupPresented else { return }
        guard scribeStartup == nil, activeScribeTriggerMode == nil, !isScribeReRecording,
              scribeCoordinator.permitsProviderSetup else {
            savedProviderNotice = "Finish or dismiss the current Compose review before opening provider setup."
            return
        }
        savedProviderNotice = nil
        scribePanelWindowController.close()
        scribeNotchWindowController.close()
        restoreIdleHUDAfterScribe()
        isScribeProviderSetupPresented = true
        showMainWindow()
    }

    func dismissScribeProviderSetup() {
        isScribeProviderSetupPresented = false
        scribeProviderSetupSession.retire(to: nil)
    }

    /// Makes the session-memory catalog available only after the caller has
    /// explicitly accepted the recipient disclosure. The candidate credential
    /// remains in the setup session and is cleared on cancellation/dismissal.
    func discoverScribeModels(
        for provider: ScribeProviderKind,
        credential: String,
        disclosureAccepted: Bool,
        matching query: String
    ) async -> [ScribeSearchableModelEntry] {
        guard disclosureAccepted,
              provider == .openAIDirect || provider == .openRouter,
              !credential.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return [] }
        let origin = provider == .openAIDirect ? "https://api.openai.com" : "https://openrouter.ai"
        guard let receipt = await scribeProviderSetupSession.authorizedReceipt(for: provider, origin: origin) else {
            return []
        }
        let revision = scribeProviderSetupSession.prepareAttempt(
            providerKind: provider,
            credential: credential
        )
        scribeProviderSetupSession.setModelSearchQuery(query)
        defer { scribeProviderSetupSession.completeAttempt(revision: revision) }
        let fence: ScribeModelCatalogService.AttemptFence = { [weak scribeProviderSetupSession] in
            guard let scribeProviderSetupSession else { return false }
            return await scribeProviderSetupSession.acceptsCallback(revision: revision)
        }
        if provider == .openAIDirect {
            _ = await scribeModelCatalogService.refreshOpenAI(
                selectedModelID: "", consentReceipt: receipt, discoveryOnly: true, attemptFence: fence
            )
        } else {
            _ = await scribeModelCatalogService.refreshOpenRouter(
                selectedModelID: "", consentReceipt: receipt, discoveryOnly: true, attemptFence: fence
            )
        }
        guard !Task.isCancelled, scribeProviderSetupSession.acceptsCallback(revision: revision) else { return [] }
        let results = await scribeModelCatalogService.searchModels(for: provider, matching: query)
        guard !Task.isCancelled, scribeProviderSetupSession.acceptsCallback(revision: revision) else { return [] }
        return results
    }

    func switchScribeProviderSetup(to kind: ScribeProviderKind) {
        scribeProviderSetupSession.retire(to: kind)
    }

    /// Records an affirmative acknowledgement of the currently visible setup
    /// disclosure. Connect and model-discovery calls require this session-only
    /// receipt, so callers cannot turn a boolean parameter into egress.
    func acceptScribeProviderSetupDisclosure(
        for kind: ScribeProviderKind,
        advancedBaseURL: String? = nil
    ) async throws {
        if scribeProviderSetupSession.providerKind != kind {
            scribeProviderSetupSession.retire(to: kind)
        }
        let revision = scribeProviderSetupSession.attemptRevision
        await scribeProviderSetupSession.waitForRetirement()
        guard !Task.isCancelled, revision == scribeProviderSetupSession.attemptRevision,
              scribeProviderSetupSession.providerKind == kind else { throw ScribeProviderConnectionError.staleAttempt }
        let recipient: (origin: String, routing: ScribeProviderRoutingPolicy, retention: ScribeProviderRetentionPolicy, data: ScribeProviderDataPolicy)
        switch kind {
        case .deepSeek:
            recipient = ("https://api.deepseek.com", .providerControlledSingleModel, .providerControlled, .providerControlled)
        case .openAIDirect:
            recipient = ("https://api.openai.com", .directSingleModel, .requestStorageDisabled, .providerPolicyApplies)
        case .openRouter:
            recipient = ("https://openrouter.ai", .zeroDataRetentionSingleModel, .zeroDataRetentionRequired, .collectionDenied)
        case .advanced:
            guard let advancedBaseURL else { throw ScribeProviderConnectionError.consentRequired }
            let endpoint = try AdvancedScribeEndpoint(advancedBaseURL)
            recipient = (endpoint.normalizedOrigin, .providerControlledSingleModel, .providerControlled, .providerControlled)
        case .legacyLocal:
            throw ScribeProviderConnectionError.consentRequired
        }
        let receipt = await scribeConsentAuthority.issueEphemeral(
            providerKind: kind,
            recipientOrigin: recipient.origin,
            routingPolicy: recipient.routing,
            retentionPolicy: recipient.retention,
            dataPolicy: recipient.data
        )
        guard revision == scribeProviderSetupSession.attemptRevision,
              await scribeProviderSetupSession.authorizeDisclosure(receipt) else {
            await scribeConsentAuthority.revoke(receipt.id)
            throw ScribeProviderConnectionError.consentRequired
        }
    }

    func connectDeepSeekForScribe(credential: String, confirmed: Bool = false) async throws {
        await recordScribeDiagnostic(
            kind: .validationStarted,
            phase: .validation,
            provider: .deepSeek,
            outcome: .success
        )
        do {
            guard let entry = ScribeProviderCatalog.releaseOne.deepSeekEntries.first else {
                throw ScribeProviderConnectionError.validationFailed
            }
            guard let receipt = await scribeProviderSetupSession.authorizedReceipt(
                for: .deepSeek, origin: "https://api.deepseek.com"
            ) else { throw ScribeProviderConnectionError.consentRequired }
            let candidate = ScribeProviderConnectionCandidate(
                id: UUID(),
                kind: .deepSeek,
                displayName: ScribeProviderKind.deepSeek.displayName,
                normalizedOrigin: "https://api.deepseek.com",
                baseURL: URL(string: "https://api.deepseek.com")!,
                requestURL: entry.endpoint,
                selectedModelID: entry.modelID,
                catalogID: entry.catalogID,
                consentReceipt: receipt,
                acceptedAt: receipt.acceptedAt
            )
            let transport = scribeProviderRuntime.transport
            try await connectV2(candidate: candidate, credential: credential, confirmed: confirmed) { candidate, key in
                try await DeepSeekScribeProvider(
                    credentialLoader: { key }, transport: transport
                ).validateConnection()
            }
            await recordScribeDiagnostic(
                kind: .validationCompleted,
                phase: .validation,
                provider: .deepSeek,
                outcome: .success
            )
        } catch {
            await recordScribeDiagnostic(
                kind: .validationCompleted,
                phase: .validation,
                provider: .deepSeek,
                outcome: Self.diagnosticOutcome(for: error)
            )
            throw error
        }
    }

    func connectAdvancedScribeProvider(
        baseURL: String,
        model: String,
        credential: String,
        confirmed: Bool = false
    ) async throws {
        await recordScribeDiagnostic(
            kind: .validationStarted,
            phase: .validation,
            provider: .advanced,
            outcome: .success
        )
        do {
            let endpoint = try AdvancedScribeEndpoint(baseURL)
            let modelID = try ScribeModelIdentifier(model)
            guard let receipt = await scribeProviderSetupSession.authorizedReceipt(
                for: .advanced, origin: endpoint.normalizedOrigin
            ) else { throw ScribeProviderConnectionError.consentRequired }
            let candidate = ScribeProviderConnectionCandidate(
                id: UUID(),
                kind: .advanced,
                displayName: "Custom OpenAI-compatible",
                normalizedOrigin: endpoint.normalizedOrigin,
                baseURL: endpoint.normalizedBaseURL,
                requestURL: endpoint.requestURL,
                selectedModelID: modelID.rawValue,
                catalogID: nil,
                consentReceipt: receipt,
                acceptedAt: receipt.acceptedAt
            )
            let transport = scribeProviderRuntime.transport
            try await connectV2(candidate: candidate, credential: credential, confirmed: confirmed) { candidate, key in
                try await OpenAICompatibleScribeProvider(
                    endpoint: try AdvancedScribeEndpoint(candidate.baseURL.absoluteString),
                    model: try ScribeModelIdentifier(candidate.selectedModelID),
                    credentialLoader: { key }, transport: transport
                ).validateConnection()
            }
            await recordScribeDiagnostic(
                kind: .validationCompleted,
                phase: .validation,
                provider: .advanced,
                outcome: .success
            )
        } catch {
            await recordScribeDiagnostic(
                kind: .validationCompleted,
                phase: .validation,
                provider: .advanced,
                outcome: Self.diagnosticOutcome(for: error)
            )
            throw error
        }
    }

    func connectOpenAIForScribe(model: String, credential: String, confirmed: Bool = false) async throws {
        let modelID = try ScribeModelIdentifier(model)
        guard let receipt = await scribeProviderSetupSession.authorizedReceipt(
            for: .openAIDirect, origin: "https://api.openai.com"
        ) else { throw ScribeProviderConnectionError.consentRequired }
        let candidate = ScribeProviderConnectionCandidate(
            id: UUID(), kind: .openAIDirect, displayName: ScribeProviderKind.openAIDirect.displayName,
            normalizedOrigin: "https://api.openai.com",
            baseURL: URL(string: "https://api.openai.com")!,
            requestURL: URL(string: "https://api.openai.com/v1/responses")!,
            selectedModelID: modelID.rawValue, catalogID: nil,
            consentReceipt: receipt, acceptedAt: receipt.acceptedAt
        )
        try await connectCatalogV2(candidate: candidate, credential: credential, confirmed: confirmed)
    }

    func connectOpenRouterForScribe(model: String, credential: String, confirmed: Bool = false) async throws {
        let modelID = try ScribeModelIdentifier(model)
        guard let receipt = await scribeProviderSetupSession.authorizedReceipt(
            for: .openRouter, origin: "https://openrouter.ai"
        ) else { throw ScribeProviderConnectionError.consentRequired }
        let candidate = ScribeProviderConnectionCandidate(
            id: UUID(), kind: .openRouter, displayName: ScribeProviderKind.openRouter.displayName,
            normalizedOrigin: "https://openrouter.ai",
            baseURL: URL(string: "https://openrouter.ai")!,
            requestURL: URL(string: "https://openrouter.ai/api/v1/chat/completions")!,
            selectedModelID: modelID.rawValue, catalogID: nil,
            consentReceipt: receipt, acceptedAt: receipt.acceptedAt
        )
        try await connectCatalogV2(candidate: candidate, credential: credential, confirmed: confirmed)
    }

    private func connectCatalogV2(
        candidate: ScribeProviderConnectionCandidate,
        credential: String,
        confirmed: Bool
    ) async throws {
        try await confirmActiveProviderMutation(confirmed: confirmed)
        _ = try await scribeProviderRuntime.connectCatalogValidated(
            candidate: candidate, credential: credential,
            mayCommit: { [weak self] in
                guard let self else { return false }
                return self.scribeCoordinator.activeProviderActionIdentity == nil
            }
        )
        scribeProviderReadiness = scribeProviderV2Controller.readiness
    }

    private func connectV2(
        candidate: ScribeProviderConnectionCandidate,
        credential: String,
        confirmed: Bool,
        validate: @escaping ScribeProviderV2ConnectionManager.Validator
    ) async throws {
        try await confirmActiveProviderMutation(confirmed: confirmed)
        let revision = scribeProviderSetupSession.prepareAttempt(
            providerKind: candidate.kind,
            credential: credential
        )
        let fence: @Sendable () async -> Bool = { [weak self] in
            guard let self else { return false }
            return await MainActor.run {
                self.scribeProviderSetupSession.acceptsCallback(revision: revision)
                    && self.scribeCoordinator.activeProviderActionIdentity == nil
            }
        }
        do {
            _ = try await scribeProviderV2ConnectionManager.connect(
                candidate: candidate,
                credential: credential,
                attemptFence: fence,
                validate: validate
            )
            scribeProviderSetupSession.completeAttempt(revision: revision)
            scribeProviderReadiness = scribeProviderV2Controller.readiness
        } catch {
            scribeProviderSetupSession.completeAttempt(revision: revision)
            scribeProviderReadiness = scribeProviderV2Controller.readiness
            throw error
        }
    }

    private func confirmActiveProviderMutation(confirmed: Bool) async throws {
        guard ScribeProviderMutationPolicy.activationDecision(
            activeAction: scribeCoordinator.activeProviderActionIdentity
        ) == .confirmationRequired else { return }
        guard confirmed else { throw ScribeProviderConnectionError.activeActionConfirmationRequired }
        await scribeCoordinator.cancel()
        guard scribeCoordinator.activeProviderActionIdentity == nil else {
            throw ScribeProviderConnectionError.activeActionConfirmationRequired
        }
    }

    func generateScribePracticeDraft() async throws -> String {
        try await scribeProviderV2Controller.generatePracticeDraft()
    }

    func updateSavedProvider(_ choice: ScribeSavedProvider, enabled: Bool?) {
        guard !isUpdatingSavedProvider, featureFlags.scribeEnabled || enabled == nil else { return }
        guard savedScribeProviders.contains(choice) else {
            savedProviderNotice = "Provider settings changed. Review the current choices."
            return
        }
        // Even removing an inactive entry changes the library revision
        // pinned by a draft. Never silently invalidate that draft.
        guard scribeCoordinator.activeProviderActionIdentity == nil else {
            savedProviderNotice = "Finish or cancel the current Compose action before changing providers."
            return
        }
        savedProviderNotice = nil
        isUpdatingSavedProvider = true
        Task { @MainActor [weak self] in
            guard let self else { return }
            defer {
                self.scribeProviderReadiness = self.scribeProviderV2Controller.readiness
                self.isUpdatingSavedProvider = false
            }
            let mayCommit: @MainActor () -> Bool = {
                self.scribeCoordinator.activeProviderActionIdentity == nil
            }
            do {
                let controller = self.scribeProviderV2Controller
                let decision: ScribeProviderMutationDecision
                if let enabled {
                    decision = try await controller.setEnabled(
                        configurationID: choice.id, enabled: enabled,
                        activeAction: nil, confirmed: false, expectedRevision: choice.revision,
                        mayCommit: mayCommit, cancelActiveAction: {}
                    )
                } else {
                    decision = try await controller.remove(
                        configurationID: choice.id, activeAction: nil, confirmed: false,
                        expectedRevision: choice.revision, mayCommit: mayCommit, cancelActiveAction: {}
                    )
                }
                guard decision == .allowed else { throw ScribeProviderConnectionError.staleAttempt }
                if enabled == nil, self.featureFlags.scribeEnabled {
                    await self.scribeDiagnosticsService.record(ScribeDiagnosticEvent(
                        kind: .providerRemoved, phase: .readiness, provider: .none, outcome: .success
                    ))
                }
            } catch {
                await self.scribeProviderV2Controller.reloadReadiness()
                if enabled == nil, !self.savedScribeProviders.contains(where: { $0.id == choice.id }) {
                    self.savedProviderNotice = "The entry is no longer visible. Credential cleanup could not be confirmed."
                } else if enabled == true {
                    self.savedProviderNotice = "Could not activate this provider. Finish any current draft and check the saved connection."
                } else {
                    self.savedProviderNotice = "Could not confirm the change. Review the current provider settings."
                }
            }
        }
    }

    func setComposeReadingSize(_ value: ComposeReadingSize) {
        guard composeReadingSize != value else { return }
        composeReadingSize = value
        value.save(in: defaults)
        scribeNotchWindowController.viewModel.readingSize = value
        scribePanelWindowController.viewModel.readingSize = value
    }

    func setRequireComposeCursor(_ enabled: Bool) {
        scribeContextService.requiresOriginalCursor = enabled
        requireComposeCursor = enabled
        defaults.set(enabled, forKey: PreferenceKey.requireComposeCursor)
        updateComposeCursorAvailability()
    }

    private func updateComposeCursorAvailability() {
        let reason = scribeCoordinator.cursorCopyReason
        scribeNotchWindowController.viewModel.cursorCopyReason = reason
        scribePanelWindowController.viewModel.cursorCopyReason = reason
    }

    func setScribeAppAdaptationEnabled(_ enabled: Bool) {
        scribeAppAdaptationEnabled = enabled
        defaults.set(enabled, forKey: AdaptiveScribeMigrationService.adaptationEnabledKey)
    }

    func setScribeSelectedTextContextEnabled(_ enabled: Bool) {
        var preferences = scribeSelectedTextContextPreferences
        preferences.isEnabled = enabled
        saveScribeSelectedTextContextPreferences(preferences)
    }

    func saveScribeGlobalWritingDefaults(_ value: ComposeGlobalWritingDefaults, replacing expected: ComposeGlobalWritingDefaults) throws {
        try ComposeGlobalWritingDefaultsStore(defaults: defaults, key: PreferenceKey.scribeGlobalWritingDefaults).save(value, replacing: expected)
        scribeGlobalWritingDefaults = value
    }

    func reloadScribeGlobalWritingDefaults() {
        do {
            scribeGlobalWritingDefaults = try ComposeGlobalWritingDefaultsStore(defaults: defaults, key: PreferenceKey.scribeGlobalWritingDefaults).load()
            scribeGlobalWritingDefaultsUnavailable = false
        } catch { scribeGlobalWritingDefaultsUnavailable = true }
    }

    func removeUnreadableScribeGlobalWritingDefaults() throws {
        try ComposeGlobalWritingDefaultsStore(defaults: defaults, key: PreferenceKey.scribeGlobalWritingDefaults).removeUnreadableDefaults()
        reloadScribeGlobalWritingDefaults()
    }

    func resetScribeGlobalWritingDefaults(replacing expected: ComposeGlobalWritingDefaults) throws {
        try ComposeGlobalWritingDefaultsStore(defaults: defaults, key: PreferenceKey.scribeGlobalWritingDefaults).reset(replacing: expected)
        scribeGlobalWritingDefaults = .init()
    }

    func saveScribeTextEditWritingDefaults(
        _ value: ComposeTextEditWritingDefaults,
        replacing expected: ComposeTextEditWritingDefaults
    ) throws {
        try ComposeTextEditWritingDefaultsStore(
            archive: .init(defaults: defaults, key: PreferenceKey.scribeScopedWritingPreferences)
        ).save(value, replacing: expected)
        reloadScribeTextEditWritingDefaults()
    }

    func reloadScribeTextEditWritingDefaults() {
        do {
            scribeTextEditWritingDefaults = try ComposeTextEditWritingDefaultsStore(
                archive: .init(defaults: defaults, key: PreferenceKey.scribeScopedWritingPreferences)
            ).load()
            scribeTextEditWritingDefaultsUnavailable = false
        } catch { scribeTextEditWritingDefaultsUnavailable = true }
    }

    func resetScribeTextEditWritingDefaults(
        replacing expected: ComposeTextEditWritingDefaults
    ) throws {
        try ComposeTextEditWritingDefaultsStore(
            archive: .init(defaults: defaults, key: PreferenceKey.scribeScopedWritingPreferences)
        ).reset(replacing: expected)
        reloadScribeTextEditWritingDefaults()
    }

    func removeUnreadableScribeScopedWritingPreferences() throws {
        try ComposeScopedWritingPreferenceArchive(
            defaults: defaults, key: PreferenceKey.scribeScopedWritingPreferences
        ).removeUnreadableArchive()
        reloadScribeTextEditWritingDefaults()
    }

    func setScribeSelectedTextTextEditAllowed(_ allowed: Bool) {
        var preferences = scribeSelectedTextContextPreferences
        preferences.textEditAllowed = allowed
        saveScribeSelectedTextContextPreferences(preferences)
    }

    private func saveScribeSelectedTextContextPreferences(
        _ preferences: ComposeSelectedTextContextPreferences
    ) {
        var preferences = preferences
        preferences.disclosureRevision = ComposeSelectedTextContextPreferences.currentDisclosureRevision
        guard preferences != scribeSelectedTextContextPreferences else { return }
        defaults.set(preferences.isEnabled, forKey: PreferenceKey.scribeSelectedTextContextEnabled)
        defaults.set(preferences.textEditAllowed, forKey: PreferenceKey.scribeSelectedTextContextTextEditAllowed)
        defaults.set(preferences.disclosureRevision, forKey: PreferenceKey.scribeSelectedTextContextDisclosureRevision)
        scribeSelectedTextContextPreferences = preferences
        scribeSelectedTextContextController.updatePreferences(
            featureFlags.effectiveSelectedTextPreferences(preferences)
        )
    }

    func setScribeSessionMemoryEnabled(_ enabled: Bool) {
        var preferences = scribeSessionMemoryPreferences
        preferences.isEnabled = enabled
        saveScribeSessionMemoryPreferences(preferences)
    }

    func setScribeSessionMemoryTextEditAllowed(_ allowed: Bool) {
        var preferences = scribeSessionMemoryPreferences
        preferences.textEditAllowed = allowed
        saveScribeSessionMemoryPreferences(preferences)
    }

    func setScribeSessionMemoryRememberExplicitFacts(_ allowed: Bool) {
        var preferences = scribeSessionMemoryPreferences
        preferences.rememberExplicitFacts = allowed
        saveScribeSessionMemoryPreferences(preferences)
    }

    func setScribeSessionMemoryRememberChosenDrafts(_ allowed: Bool) {
        var preferences = scribeSessionMemoryPreferences
        preferences.rememberChosenDrafts = allowed
        saveScribeSessionMemoryPreferences(preferences)
    }

    func setScribeSessionMemoryUseFactsInLocalDrafts(_ allowed: Bool) {
        var preferences = scribeSessionMemoryPreferences
        preferences.useFactsInLocalDrafts = allowed
        saveScribeSessionMemoryPreferences(preferences)
    }

    private func saveScribeSessionMemoryPreferences(_ value: ComposeSessionMemoryPreferences) {
        var preferences = value
        preferences.disclosureRevision = ComposeSessionMemoryPreferences.currentDisclosureRevision
        guard preferences != scribeSessionMemoryPreferences else { return }
        defaults.set(preferences.isEnabled, forKey: PreferenceKey.scribeSessionMemoryEnabled)
        defaults.set(preferences.textEditAllowed, forKey: PreferenceKey.scribeSessionMemoryTextEditAllowed)
        defaults.set(preferences.rememberExplicitFacts, forKey: PreferenceKey.scribeSessionMemoryRememberExplicitFacts)
        defaults.set(preferences.rememberChosenDrafts, forKey: PreferenceKey.scribeSessionMemoryRememberChosenDrafts)
        defaults.set(preferences.useFactsInLocalDrafts, forKey: PreferenceKey.scribeSessionMemoryUseFactsInLocalDrafts)
        defaults.set(preferences.disclosureRevision, forKey: PreferenceKey.scribeSessionMemoryDisclosureRevision)
        scribeSessionMemoryPreferences = preferences
        if let scribeSessionMemoryContextController {
            scribeSessionMemoryContextController.updatePreferences(preferences)
        } else {
            scribeSessionMemoryConsentController.updatePreferences(preferences)
        }
        scribeCoordinator.sessionMemoryDidInvalidate()
    }

    /// Called only from the Settings confirmation after the retention and
    /// backup terms are visible. It does not save or infer a fact.
    func enableScribePersistentMemory() throws {
        guard featureFlags.composePersistentMemoryEnabled,
              let scribePersistentMemoryRuntime else {
            throw ComposePersistentMemoryRuntimeError.unavailable
        }
        let previous = scribePersistentMemoryPreferences
        let accepted = ComposePersistentMemoryPreferences(
            isEnabled: true, textEditAllowed: true,
            acceptedDisclosureRevision: ComposePersistentMemoryPreferences.currentDisclosureRevision
        )
        scribePersistentMemoryRuntime.updatePreferences(accepted)
        do {
            try scribePersistentMemoryRuntime.activate(authority: .confirmedByUser)
        } catch {
            scribePersistentMemoryRuntime.updatePreferences(previous)
            scribePersistentMemoryStatus = "Saved memory could not be enabled. Existing data was preserved."
            throw error
        }
        persistScribePersistentMemoryPreferences(accepted)
        scribePersistentMemoryStatus = nil
    }

    func retryOpeningSavedMemory() {
        guard featureFlags.composePersistentMemoryEnabled,
              scribePersistentMemoryPreferences.permitsTextEditRetention,
              let runtime = scribePersistentMemoryRuntime, !runtime.isOpen else { return }
        do {
            scribePersistentMemoryStatus = try runtime.openExisting()
                ? nil : "No existing saved-memory store was found. Nothing was created."
        } catch {
            scribePersistentMemoryStatus = "Saved memory is unavailable. Check access to your Keychain and local files, then retry."
        }
    }

    var canRetryOpeningSavedMemory: Bool {
        featureFlags.composePersistentMemoryEnabled && scribePersistentMemoryPreferences.permitsTextEditRetention
            && scribePersistentMemoryRuntime != nil && !scribePersistentMemoryAvailable
    }

    func disableScribePersistentMemory() {
        var preferences = scribePersistentMemoryPreferences
        preferences.isEnabled = false
        scribePersistentMemoryRuntime?.updatePreferences(preferences)
        persistScribePersistentMemoryPreferences(preferences)
        scribePersistentMemoryStatus = nil
    }

    func setScribePersistentMemoryUseFactsInLocalDrafts(_ allowed: Bool) {
        guard scribePersistentMemoryPreferences.permitsTextEditRetention,
              scribePersistentMemoryRuntime?.isOpen == true else { return }
        var preferences = scribePersistentMemoryPreferences
        preferences.useFactsInLocalDrafts = allowed
        guard preferences != scribePersistentMemoryPreferences else { return }
        scribePersistentMemoryRuntime?.updatePreferences(preferences)
        persistScribePersistentMemoryPreferences(preferences)
    }

    /// A separate Settings confirmation authorizes durable deletion even if
    /// the feature has since been disabled or rolled back.
    @discardableResult
    func forgetAllScribePersistentMemory() throws -> Bool {
        guard let scribePersistentMemoryRuntime else {
            throw ComposePersistentMemoryRuntimeError.unavailable
        }
        do {
            let didHaveStore = try scribePersistentMemoryRuntime.forgetAll(authority: .confirmedByUser)
            if canRetryOpeningSavedMemory {
                scribePersistentMemoryStatus = didHaveStore
                    ? "Saved facts were removed. The empty store could not be reopened. Retry opening saved memory."
                    : "No existing saved-memory store was found. Nothing was created."
            } else {
                scribePersistentMemoryStatus = nil
            }
            return didHaveStore
        } catch {
            scribePersistentMemoryStatus = "Cadence could not confirm deletion. Saved facts may remain on this Mac."
            throw error
        }
    }

    private func persistScribePersistentMemoryPreferences(_ preferences: ComposePersistentMemoryPreferences) {
        defaults.set(preferences.isEnabled, forKey: PreferenceKey.scribePersistentMemoryEnabled)
        defaults.set(preferences.textEditAllowed, forKey: PreferenceKey.scribePersistentMemoryTextEditAllowed)
        defaults.set(preferences.useFactsInLocalDrafts,
                     forKey: PreferenceKey.scribePersistentMemoryUseFactsInLocalDrafts)
        defaults.set(preferences.acceptedDisclosureRevision,
                     forKey: PreferenceKey.scribePersistentMemoryDisclosureRevision)
        scribePersistentMemoryPreferences = preferences
    }

    func selectSettingsCategory(_ category: SettingsCategoryID) {
        let category = category.normalized(
            scribeEnabled: featureFlags.scribeEnabled,
            granolaEnabled: featureFlags.granolaEnabled
        )
        updateSettingsPresentation(.init(
            selectedCategory: category,
            isAdvancedExpanded: settingsPresentationState.isAdvancedExpanded
        ))
    }

    func setAdvancedSettingsExpanded(_ isExpanded: Bool) {
        updateSettingsPresentation(.init(
            selectedCategory: settingsPresentationState.selectedCategory,
            isAdvancedExpanded: isExpanded
        ))
    }

    func resetSettingsPresentation() {
        settingsPresentationStore.clear()
        settingsPresentationState = .init(selectedCategory: .general, isAdvancedExpanded: false)
    }

    func upsertApplicationConfiguration(
        for application: InstalledApplicationDescriptor,
        familyID: ScribeEnvironmentFamilyID,
        presetSelection: ScribePresetSelection = .familyDefault,
        customGuidance: ScribeCustomGuidance? = nil,
        promptOverride: ScribeCustomGuidance? = nil,
        isEnabled: Bool = true,
        createOnly: Bool = false
    ) async throws -> ApplicationConfiguration {
        let configuration = try await applicationConfigurationWriter.upsert(
            application: application,
            familyID: familyID,
            presetSelection: presetSelection,
            customGuidance: customGuidance,
            promptOverride: promptOverride,
            isEnabled: isEnabled,
            createOnly: createOnly
        )
        refreshApplicationConfigurationState()
        if case let .valid(library) = applicationConfigurationStore.load() {
            await installedApplicationCatalogService.updateRememberedURLs(
                Set(library.configurations.map(\.application.lastKnownBundleURL))
            )
        }
        return configuration
    }

    func setApplicationConfigurationEnabled(_ id: UUID, enabled: Bool) async throws -> ApplicationConfiguration {
        guard case let .valid(library) = applicationConfigurationStore.load(),
              let current = library.configurations.first(where: { $0.id == id }) else {
            throw ApplicationConfigurationWriterError.missingConfiguration
        }
        return try await updateApplicationConfiguration(
            current,
            in: library,
            isEnabled: enabled,
            familyID: current.familyID,
            presetSelection: current.presetSelection,
            customGuidance: current.customGuidance,
            promptOverride: current.promptOverride
        )
    }

    func updateApplicationConfiguration(
        _ id: UUID,
        isEnabled: Bool,
        familyID: ScribeEnvironmentFamilyID,
        presetSelection: ScribePresetSelection,
        customGuidance: ScribeCustomGuidance?,
        promptOverride: ScribeCustomGuidance? = nil,
        replacing expected: ApplicationConfiguration? = nil
    ) async throws -> ApplicationConfiguration {
        guard case let .valid(library) = applicationConfigurationStore.load(),
              let current = library.configurations.first(where: { $0.id == id }) else {
            throw ApplicationConfigurationWriterError.missingConfiguration
        }
        guard expected == nil || current == expected else {
            throw ApplicationConfigurationWriterError.staleSnapshot
        }
        return try await updateApplicationConfiguration(
            current,
            in: library,
            isEnabled: isEnabled,
            familyID: familyID,
            presetSelection: presetSelection,
            customGuidance: customGuidance,
            promptOverride: promptOverride
        )
    }

    private func updateApplicationConfiguration(
        _ current: ApplicationConfiguration,
        in library: ApplicationConfigurationLibrary,
        isEnabled: Bool,
        familyID: ScribeEnvironmentFamilyID,
        presetSelection: ScribePresetSelection,
        customGuidance: ScribeCustomGuidance?,
        promptOverride: ScribeCustomGuidance?
    ) async throws -> ApplicationConfiguration {
        let updated = try ApplicationConfiguration(
            id: current.id,
            application: current.application,
            isEnabled: isEnabled,
            familyID: familyID,
            presetSelection: presetSelection,
            customGuidance: customGuidance,
            promptOverride: promptOverride,
            revision: current.revision + 1
        )
        try await applicationConfigurationWriter.replaceConfiguration(
            updated,
            expectedLibraryRevision: library.revision,
            expectedConfigurationRevision: current.revision
        )
        refreshApplicationConfigurationState()
        return updated
    }

    func setWritingEnvironmentBehavior(
        _ behaviorID: WritingBehaviorID,
        for environmentID: WritingEnvironmentID
    ) {
        guard environmentID != .global,
              let definition = WritingEnvironmentCatalog.releaseOne.environment(id: environmentID),
              definition.supportedBehaviorIDs.contains(behaviorID) else { return }
        guard case let .valid(existing) = normalizedWritingEnvironmentPreferences() else {
            lastError = "Restore writing environment defaults before changing this setting."
            return
        }
        var preferences = existing.filter { $0.environmentID != environmentID }
        let current = existing.first { $0.environmentID == environmentID }
        preferences.append(WritingEnvironmentPreference(
            environmentID: environmentID,
            isEnabled: current?.isEnabled ?? true,
            selectedBehaviorID: behaviorID,
            definitionVersion: definition.definitionVersion
        ))
        saveWritingEnvironmentPreferences(preferences)
    }

    func setWritingEnvironmentEnabled(
        _ enabled: Bool,
        for environmentID: WritingEnvironmentID
    ) {
        guard environmentID != .global,
              let definition = WritingEnvironmentCatalog.releaseOne.environment(id: environmentID) else { return }
        guard case let .valid(existing) = normalizedWritingEnvironmentPreferences() else {
            lastError = "Restore writing environment defaults before changing this setting."
            return
        }
        var preferences = existing.filter { $0.environmentID != environmentID }
        let current = existing.first { $0.environmentID == environmentID }
        preferences.append(WritingEnvironmentPreference(
            environmentID: environmentID,
            isEnabled: enabled,
            selectedBehaviorID: current?.selectedBehaviorID ?? definition.defaultBehaviorID,
            definitionVersion: definition.definitionVersion
        ))
        saveWritingEnvironmentPreferences(preferences)
    }

    func resetWritingEnvironment(_ environmentID: WritingEnvironmentID) {
        guard case let .valid(existing) = normalizedWritingEnvironmentPreferences() else { return }
        saveWritingEnvironmentPreferences(existing.filter { $0.environmentID != environmentID })
    }

    func restoreWritingEnvironmentDefaults() {
        resetAllApplicationSettings()
    }

    func resetApplicationConfiguration(_ id: UUID) {
        Task { @MainActor [weak self] in
            guard let self else { return }
            do {
                try await AdaptiveScribeMigrationService(
                    defaults: self.defaults,
                    personalizationStore: self.personalizationStore
                ).resetApplicationConfiguration(
                    id,
                    writer: self.applicationConfigurationWriter
                )
                self.refreshApplicationConfigurationState()
                self.adaptiveScribeV2Availability = self.adaptiveScribeLiveReaderService.load().scribeAvailability
            } catch {
                self.lastError = "Cadence could not reset this application setting."
            }
        }
    }

    func resetAllApplicationSettings() {
        Task { @MainActor [weak self] in
            guard let self else { return }
            do {
                try await Self.performResetAllApplicationSettings(
                    defaults: self.defaults,
                    writer: self.applicationConfigurationWriter,
                    personalizationStore: self.personalizationStore
                )
                self.scribeAppAdaptationEnabled = true
                self.refreshApplicationConfigurationState()
                self.adaptiveScribeV2Availability = self.adaptiveScribeLiveReaderService.load().scribeAvailability
                self.lastError = nil
            } catch {
                self.lastError = "Cadence could not reset application settings."
            }
        }
    }

    static func performResetAllApplicationSettings(
        defaults: UserDefaults,
        writer: ApplicationConfigurationWriter,
        personalizationStore: PersonalizationStore
    ) async throws {
        try await AdaptiveScribeMigrationService(
            defaults: defaults,
            personalizationStore: personalizationStore
        ).resetAllApplicationSettings(
            writer: writer
        )
    }

    func refreshInstalledApplications() {
        refreshApplicationConfigurationState()
        Task { await installedApplicationCatalogService.pageAppeared() }
    }

    func chooseInstalledApplication(at url: URL) async -> InstalledApplicationDescriptor? {
        await installedApplicationCatalogService.chooseApplication(at: url)
    }

    private func updateSettingsPresentation(_ state: SettingsPresentationState) {
        do {
            try settingsPresentationStore.save(state)
            settingsPresentationState = state
        } catch {
            lastError = "Cadence could not save the Settings view preference."
        }
    }

    private func refreshApplicationConfigurationState() {
        let updated = applicationConfigurationStore.load()
        let presets = ScribePresetCatalogStateStore(defaults: defaults).load()
        guard updated != appRuleLibrary || presets != appRulePresets else { return }
        appRuleLibrary = updated
        appRulePresets = presets
        if case let .valid(library) = updated {
            applicationConfigurations = library.configurations
        } else {
            applicationConfigurations = []
        }
    }

    private func handleInstalledApplicationSnapshot(_ snapshot: InstalledApplicationCatalogSnapshot) {
        let affectedIconURLs = InstalledApplicationIconInvalidation.affectedBundleURLs(
            previous: installedApplicationIconSnapshot,
            next: snapshot
        )
        installedApplicationIconSnapshot = snapshot
        applicationIconResolver.invalidate(bundleURLs: affectedIconURLs)
        if installedApplications != snapshot.applications {
            installedApplications = snapshot.applications
        }
        guard case let .valid(library) = applicationConfigurationStore.load() else { return }
        let configurationIDs = library.configurations.map(\.id)
        Task { [weak self] in
            guard let self else { return }
            for configurationID in configurationIDs {
                guard case let .valid(currentLibrary) = self.applicationConfigurationStore.load(),
                      let configuration = currentLibrary.configurations.first(where: {
                          $0.id == configurationID
                      }) else { continue }
                let savedURLExists = FileManager.default.fileExists(
                    atPath: configuration.application.lastKnownBundleURL.path
                )
                guard ApplicationIdentityResolver.resolve(
                    reference: configuration.application,
                    applications: snapshot.applications,
                    savedURLExists: savedURLExists
                ).isUniqueRebind else { continue }
                do {
                    _ = try await self.applicationConfigurationWriter.rebind(
                        configurationID: configuration.id,
                        expectedLibraryRevision: currentLibrary.revision,
                        expectedConfigurationRevision: configuration.revision,
                        expectedReferenceID: configuration.application.id,
                        expectedOldURL: configuration.application.lastKnownBundleURL,
                        snapshot: snapshot,
                        newestSnapshot: {
                            await MainActor.run { self.installedApplicationSnapshotStore.snapshot }
                        },
                        savedURLExists: {
                            FileManager.default.fileExists(
                                atPath: configuration.application.lastKnownBundleURL.path
                            )
                        },
                        onCommittedRememberedURLs: { urls in
                            await self.installedApplicationCatalogService.updateRememberedURLs(urls)
                        }
                    )
                } catch {
                    continue
                }
            }
        }
    }

    func dismissLegacyWritingProfileNotice() {
        AdaptiveScribeMigrationService(
            defaults: defaults,
            personalizationStore: personalizationStore
        ).dismissLegacyProfileNotice()
        showsLegacyWritingProfileNotice = false
    }

    func removeLegacyWritingProfiles() {
        var next = personalizationLibrary
        next.styleProfiles = []
        if persistPersonalizationLibrary(next) { dismissLegacyWritingProfileNotice() }
    }

    func clearScribeDiagnostics() {
        let revision = UUID()
        diagnosticsClearRevision = revision
        isClearingDiagnostics = true
        scribePerformanceSamples.clear()
        Task { @MainActor [weak self] in
            guard let self else { return }
            let cleared = await self.scribeDiagnosticsService.clear()
            guard self.diagnosticsClearRevision == revision else { return }
            self.isClearingDiagnostics = false
            let message = "Compose diagnostics cleared from memory. The saved file could not be removed. Try Clear again."
            if !cleared { self.lastError = message }
            else if self.lastError == message { self.lastError = nil }
        }
    }

    func exportScribeDiagnostics() {
        guard !isClearingDiagnostics else { return }
        let revision = diagnosticsClearRevision
        Task { @MainActor [weak self] in
            guard let self, self.diagnosticsClearRevision == revision else { return }
            let data: Data
            do {
                data = try await ScribeDiagnosticsExportService.makeExport(
                    events: await self.scribeDiagnosticsService.events(),
                    generatedAt: Date(),
                    appVersion: Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "unknown",
                    build: Bundle.main.object(forInfoDictionaryKey: "CFBundleVersion") as? String ?? "unknown",
                    macOSMajorVersion: ProcessInfo.processInfo.operatingSystemVersion.majorVersion,
                    readiness: Self.diagnosticReadiness(self.scribeProviderReadiness),
                    permissions: ScribeDiagnosticPermissionSnapshot(
                        microphone: self.permissions.microphoneGranted,
                        accessibility: self.permissions.accessibilityGranted,
                        inputMonitoring: self.permissions.inputMonitoringGranted
                    ),
                    provider: self.diagnosticProvider,
                    appAdaptationEnabled: self.scribeAppAdaptationEnabled
                )
            } catch {
                self.lastError = "Cadence could not prepare the Compose diagnostics export."
                return
            }

            guard self.diagnosticsClearRevision == revision else { return }
            let panel = NSSavePanel()
            panel.allowedContentTypes = [.json]
            panel.nameFieldStringValue = "Cadence-Compose-Diagnostics.json"
            panel.message = "This content-free export is saved only where you choose. Cadence does not upload it."
            guard panel.runModal() == .OK, let url = panel.url,
                  self.diagnosticsClearRevision == revision else { return }
            do {
                try data.write(to: url, options: .atomic)
                self.lastError = nil
            } catch {
                self.lastError = "Cadence could not save the Compose diagnostics export."
            }
        }
    }

    private func normalizedWritingEnvironmentPreferences() -> WritingEnvironmentPreferenceLoadResult {
        switch writingEnvironmentPreferenceState {
        case .absent:
            return .valid([])
        case .valid, .rejected:
            return writingEnvironmentPreferenceState
        }
    }

    private func saveWritingEnvironmentPreferences(_ preferences: [WritingEnvironmentPreference]) {
        do {
            try writingEnvironmentStore.save(preferences)
            writingEnvironmentPreferenceState = .valid(preferences)
            lastError = nil
        } catch {
            lastError = "Cadence could not save writing environment settings."
        }
    }

    func showScribe() {
        guard featureFlags.scribeEnabled else { return }
        if case .listening = scribeState, scribeCoordinator.isTranscriptOnly || scribeCoordinator.isRecordingMemoryCommand {
            stopScribeRecording()
            return
        }
        guard revalidateAdaptiveScribeReaders() else { return }
        switch scribeState {
        case .idle, .succeeded, .cancelled, .failed, .memoryNotice:
            beginScribe(triggerMode: .tapToStartStop)
        case .listening:
            stopScribeRecording()
        default:
            updateScribePresentation(scribeState)
        }
    }

    private func handleScribeShortcutPress() {
        switch scribeState {
        case .idle, .succeeded, .cancelled, .failed, .memoryNotice:
            beginScribe(triggerMode: .holdToTalk)
        case .listening where activeScribeTriggerMode == .tapToStartStop:
            activeScribeTriggerMode = nil
            stopScribeRecording()
        default:
            break
        }
    }

    private func handleScribeShortcutRelease() {
        guard activeScribeTriggerMode == .holdToTalk else { return }
        if case .listening = scribeState {
            activeScribeTriggerMode = nil
            stopScribeRecording()
        } else {
            // Provider resolution and microphone startup are asynchronous. If
            // the user releases during startup, finish immediately once the
            // listening state is established instead of leaving Scribe latched.
            scribeShortcutReleasePending = true
        }
    }

    private func handleScribeShortcutDoublePress() {
        switch scribeState {
        case .idle, .succeeded, .cancelled, .failed, .memoryNotice:
            if activeScribeTriggerMode == .holdToTalk {
                activeScribeTriggerMode = .tapToStartStop
                scribeShortcutReleasePending = false
            } else {
                beginScribe(triggerMode: .tapToStartStop)
            }
        case .listening where activeScribeTriggerMode == .holdToTalk:
            activeScribeTriggerMode = .tapToStartStop
            scribeShortcutReleasePending = false
        case .listening where activeScribeTriggerMode == .tapToStartStop:
            activeScribeTriggerMode = nil
            stopScribeRecording()
        default:
            break
        }
    }

    private var composeRecordingPermissions: any DictationPermissionsServing {
        #if DEBUG
        if let recordingJourney { return recordingJourney }
        #endif
        return permissionsService
    }

    #if DEBUG
    func beginJourneyDictation() {
        guard let journey = recordingJourney, voiceSessionArbiter.activeKind == nil,
              cancellableDictationID == nil, scribeStartup == nil, activeScribeTriggerMode == nil else { return }
        journey.select(.ready)
        Task { [weak self] in await self?.coordinator.startDictation() }
    }

    func prepareJourneyMeeting() {
        guard let journey = recordingJourney, journey.meetingReview,
              !systemAudioCaptureState.isCaptureBusy, pausedMeeting == nil else { return }
        googleCalendarConfiguration = GoogleCalendarOAuthConfiguration(clientID: "fixture.invalid")
        googleCalendarConnectionState = googleCalendarService.connectionState(configuration: googleCalendarConfiguration)
        let now = Date()
        let event = GoogleCalendarEvent(
            id: UUID().uuidString, title: "Local meeting rehearsal",
            startDate: now.addingTimeInterval(150), endDate: now.addingTimeInterval(1_800),
            meetingURL: nil, calendarURL: nil, attendeeEmails: ["first@example.invalid", "second@example.invalid"]
        )
        upcomingCalendarMeetings = [event.presented(in: journey.id)]
        evaluateCalendarMeetingDetection(now: now)
    }

    func setJourneySystemAudio(_ granted: Bool) {
        guard let journey = recordingJourney, journey.meetingReview else { return }
        journey.systemAccess = granted
        permissions = journey.snapshot()
    }

    func beginTemporaryEndingJourney() {
        guard recordingJourney != nil, ScribeLaunchFixtures.current == .history,
              let item = ScribeLaunchFixtures.transcriptHistory.first, item.deliveryNotice == .interrupted,
              activeEndingCapture == nil else { return }
        _ = shouldArchive(item.text, permit: nil, notice: .interrupted)
    }

    func setJourneyMicrophone(_ granted: Bool) {
        guard let journey = recordingJourney else { return }
        journey.setAccess(granted)
        let current = journey.snapshot()
        if journey.meetingReview { permissions = current; return }
        permissions = .init(microphoneGranted: current.microphoneGranted,
                            accessibilityGranted: permissions.accessibilityGranted,
                            inputMonitoringGranted: permissions.inputMonitoringGranted,
                            screenRecordingGranted: permissions.screenRecordingGranted)
    }

    func beginRecordingJourney(_ stage: RecordingJourney.Stage) {
        guard let recordingJourney, scribeStartup == nil, activeScribeTriggerMode == nil,
              voiceSessionArbiter.activeKind == nil, localRecordingActions.contains(.recordWords) else { return }
        recordingJourney.select(stage)
        beginScribe(triggerMode: .tapToStartStop)
    }
    #endif

    private func beginScribe(
        triggerMode: DictationTriggerMode, mode: ScribeCoordinator.RecordingMode = .writing,
        project: ComposeStyleChoices? = nil
    ) {
        guard !isScribeProviderSetupPresented, !isUpdatingSavedProvider,
              scribeStartup == nil, activeScribeTriggerMode == nil, !isScribeReRecording,
              !scribeCoordinator.isPreparingPausedReview else { return }
        // Local modes never resolve a writing provider. Keep the separate
        // saved-memory rollout, open-store and document checks in force.
        guard mode != .writing || revalidateAdaptiveScribeReaders() else { return }
        guard mode != .savedMemory || scribePersistentMemoryAvailable else { return }

        coordinator.keepPendingDictation()
        let startupID = UUID()
        let historyPermit = historyRetention.permit
        scribePerformanceRecorder.begin(actionID: startupID)
        scribeRecoveryApplication = focusedApplicationMonitor.currentExternal.flatMap { candidate in
            focusedApplicationMonitor.matchesForeground(candidate.process) ? candidate.process : nil
        }
        activeScribeTriggerMode = triggerMode
        scribeShortcutReleasePending = false
        let startupTask = Task { @MainActor [weak self] in
            guard let self else { return }
            var recordingStarted = false
            var startupOutcome: ScribePerformanceTerminalOutcome = .failed
            defer {
                if self.scribeStartup?.id == startupID {
                    self.scribeStartup = nil
                    if Task.isCancelled {
                        startupOutcome = .cancelled
                        self.activeScribeTriggerMode = nil
                        self.scribeShortcutReleasePending = false
                    }
                }
                if !recordingStarted {
                    self.scribePerformanceRecorder.finish(actionID: startupID, outcome: startupOutcome)
                }
            }
            guard !Task.isCancelled else { return }
            let currentPermissions = await ScribePermissionGate.evaluate(using: self.composeRecordingPermissions)
            guard !Task.isCancelled else { return }
            self.scribePerformanceRecorder.mark(.permissionsChecked, actionID: startupID)
            if self.permissions != currentPermissions {
                self.permissions = currentPermissions
            }
            if let permissionMessage = currentPermissions.scribePermissionMessage {
                guard !Task.isCancelled else { return }
                self.activeScribeTriggerMode = nil
                self.scribeShortcutReleasePending = false
                self.presentScribeStartFailure(
                    permissionMessage,
                    failureRecovery: .openPermissions
                )
                return
            }

            do {
                if mode == .writing, self.configuredScribeProviderKind == .legacyLocal {
                    await self.scribeProviderV2Controller.reloadReadiness()
                    try Task.checkCancellation()
                    self.scribeProviderReadiness = self.scribeProviderV2Controller.readiness
                }
                if mode == .writing {
                    self.scribePerformanceRecorder.mark(.providerPreflightCompleted, actionID: startupID)
                }
                try await self.scribeTranscriptionEngine.updateConfiguration(self.transcriptionConfiguration)
                try Task.checkCancellation()
                self.scribePerformanceRecorder.mark(.transcriptionConfigured, actionID: startupID)
                try await self.scribeCoordinator.beginDirectDictation(
                    actionID: startupID, mode: mode, historyPermit: historyPermit, project: project
                )
                recordingStarted = true
                self.scribeStartup = nil
                guard self.scribeCoordinator.state == .listening(requestID: startupID) else { return }
                if let elapsed = self.scribePerformanceRecorder.elapsedNanoseconds(
                    for: .listening, actionID: startupID
                ) {
                    scribeStartupLogger.debug("Compose recognized-shortcut-to-listening milliseconds=\(elapsed / 1_000_000, privacy: .public)")
                }
                self.feedbackService.playScribeActivationSound()
                self.lastError = nil
                if self.activeScribeTriggerMode == .holdToTalk,
                   self.scribeShortcutReleasePending {
                    self.activeScribeTriggerMode = nil
                    self.scribeShortcutReleasePending = false
                    await self.scribeCoordinator.finishRecording()
                }
            } catch let error as ScribeProviderFailure {
                guard !Task.isCancelled else { return }
                self.activeScribeTriggerMode = nil
                self.scribeShortcutReleasePending = false
                await self.scribeProviderV2Controller.reloadReadiness()
                guard !Task.isCancelled else { return }
                self.scribeProviderReadiness = self.scribeProviderV2Controller.readiness
                let local = self.configuredScribeProviderKind == .legacyLocal
                let message = local && error.category == .providerUnavailable
                    ? "Apple Intelligence is unavailable. Record your words on this Mac and review them before inserting."
                    : (local ? OnDeviceScribeService.unavailableReason ?? error.userMessage : error.userMessage)
                self.presentScribeStartFailure(
                    message,
                    failureRecovery: mode == .writing
                        ? .providerStartup(.init(id: startupID, failure: error, allowsMemory: self.scribePersistentMemoryAvailable))
                        : .providerRecovery(for: error)
                )
            } catch let change as ScribeRecordingPermissionChanged {
                guard !Task.isCancelled else { return }
                self.activeScribeTriggerMode = nil
                self.scribeShortcutReleasePending = false
                self.presentScribeStartFailure(change.message, failureRecovery: .openPermissions)
            } catch let error as ScribeContextError {
                guard !Task.isCancelled else { return }
                self.activeScribeTriggerMode = nil
                self.scribeShortcutReleasePending = false
                self.presentScribeStartFailure(
                    error.userMessage,
                    failureRecovery: .contextRecovery(for: error)
                )
            } catch let VoiceSessionArbiterError.busy(activeKind) {
                guard !Task.isCancelled else { return }
                self.activeScribeTriggerMode = nil
                self.scribeShortcutReleasePending = false
                self.presentScribeStartFailure("Stop the active \(activeKind.displayName) session before starting Compose.")
            } catch is CancellationError {
                self.activeScribeTriggerMode = nil
                self.scribeShortcutReleasePending = false
                startupOutcome = .cancelled
                return
            } catch {
                guard !Task.isCancelled else { return }
                self.activeScribeTriggerMode = nil
                self.scribeShortcutReleasePending = false
                self.presentScribeStartFailure((error as? SpeechModelSetupError)?.localizedDescription
                    ?? "Compose could not start recording. Try again.")
            }
        }
        scribeStartup = (startupID, startupTask)
    }

    private func presentScribeStartFailure(
        _ message: String,
        failureRecovery: ScribeNotchFailureRecovery? = nil
    ) {
        lastError = message
        scribeState = .failed(requestID: nil, error: .unavailable)
        updateScribePresentation(
            scribeState,
            failureMessageOverride: message,
            failureRecoveryOverride: failureRecovery
        )
    }

    private func stopScribeRecording(expectedRequestID: UUID? = nil) {
        guard case let .listening(id) = scribeState,
              expectedRequestID == nil || expectedRequestID == id else { return }
        activeScribeTriggerMode = nil
        scribeShortcutReleasePending = false
        Task { @MainActor [weak self] in
            guard let self, self.scribeCoordinator.state == .listening(requestID: id) else { return }
            await self.scribeCoordinator.finishRecording()
        }
    }

    private func cancelScribe(
        dismissImmediately: Bool = false,
        discardsReviewedDraft: Bool = false
    ) {
        scribeScreenDraftReviewController.cancel()
        scribeStartup?.task.cancel()
        activeScribeTriggerMode = nil
        scribeShortcutReleasePending = false
        if discardsReviewedDraft,
           scribeReplacementCompleted,
           case .reviewing = scribeState {
            hidesHUDForComposedDraftDiscard = true
        }
        if dismissImmediately {
            scribePanelWindowController.close()
            restoreIdleHUDAfterScribe()
        }
        Task { @MainActor [weak self] in
            guard let self else { return }
            await self.scribeCoordinator.cancel()
            let cancelledRevision = self.scribeCoordinator.presentationRevision
            try? await Task.sleep(for: .milliseconds(500))
            guard self.scribeCoordinator.presentationRevision == cancelledRevision,
                  case .cancelled = self.scribeState else { return }
            let discardedComposedDraft = self.hidesHUDForComposedDraftDiscard
            self.hidesHUDForComposedDraftDiscard = false
            self.scribeState = .idle
            self.scribePanelWindowController.close()
            self.scribeNotchWindowController.close()
            self.restoreIdleHUDAfterScribe(
                discardedComposedDraft: discardedComposedDraft
            )
        }
    }

    private func retryScribe() {
        guard scribeStartup == nil, activeScribeTriggerMode == nil else { return }
        if case .failed(nil, _) = scribeState {
            guard scribeNotchWindowController.viewModel.failureRecovery == .retryGeneration else { return }
            showScribe()
            return
        }
        guard scribeState == scribeCoordinator.state, scribeCoordinator.canRetryGeneration else { return }
        let revision = scribeCoordinator.presentationRevision
        Task { @MainActor [weak self] in
            guard let self, self.scribeCoordinator.presentationRevision == revision else { return }
            await self.scribeCoordinator.retryGeneration()
        }
    }

    private func insertScribeResult(unpolished: Bool = false) {
        guard let requestID = scribeCoordinator.activeRequestID else { return }
        let revision = scribeCoordinator.presentationRevision
        Task { @MainActor [weak self] in
            guard let self, self.scribeCoordinator.activeRequestID == requestID,
                  self.scribeCoordinator.presentationRevision == revision else { return }
            do {
                if unpolished { try await self.scribeCoordinator.insertUnpolishedResult() }
                else { try await self.scribeCoordinator.insertReviewedResult() }
            } catch is ScribeContextError {
                // The coordinator already published the recovery state, including
                // a known stopping point or access loss after posting started.
                return
            } catch {
                guard !(error is CancellationError), self.scribeCoordinator.activeRequestID == requestID,
                      self.scribeCoordinator.presentationRevision == revision else { return }
                self.lastError = "Check the original editor and the current draft before trying another action."
            }
        }
    }

    private func refreshScribeSelectedSource(id: UUID) {
        Task { @MainActor [weak self] in
            guard let self else { return }
            _ = await self.scribeCoordinator.refreshSelectedTextSource(id: id)
        }
    }

    private func regenerateScribeExcludingFacts(_ selection: ScribeSessionFactsReviewSource.Exclusion) {
        Task { @MainActor [weak self] in
            guard let self else { return }
            await self.scribeCoordinator.regenerateExcludingFacts(selection)
        }
    }

    private func reRecordScribe(excludingSourceID: UUID? = nil) {
        guard !isScribeReRecording else { return }
        if let excludingSourceID {
            guard let source = scribeCoordinator.selectedTextReviewSource,
                  source.id == excludingSourceID, source.isExcluded else { return }
        }
        let historyPermit = historyRetention.permit
        isScribeReRecording = true
        let revision = scribeCoordinator.presentationRevision
        Task { @MainActor [weak self] in
            guard let self else { return }
            defer { self.isScribeReRecording = false }
            guard self.scribeCoordinator.presentationRevision == revision else { return }
            self.activeScribeTriggerMode = .tapToStartStop
            self.scribeShortcutReleasePending = false
            do {
                if let excludingSourceID {
                    guard try await self.scribeCoordinator.recordReplacementWithoutSelectedSource(
                        id: excludingSourceID, historyPermit: historyPermit
                    ) else {
                        self.activeScribeTriggerMode = nil
                        return
                    }
                } else {
                    try await self.scribeCoordinator.reRecord(historyPermit: historyPermit)
                }
            } catch let error as ScribeContextError {
                self.activeScribeTriggerMode = nil
                self.presentScribeStartFailure(
                    error.userMessage,
                    failureRecovery: .contextRecovery(for: error)
                )
            } catch {
                self.activeScribeTriggerMode = nil
                self.presentScribeStartFailure(
                    "Compose could not start a new recording.",
                    failureRecovery: .retryGeneration
                )
            }
        }
    }

    private func refineScribeDraft() {
        guard scribeCoordinator.canRefineReviewedDraft else { return }
        let revision = scribeCoordinator.presentationRevision
        Task { @MainActor [weak self] in
            guard let self, self.scribeCoordinator.presentationRevision == revision else { return }
            let currentPermissions = await ScribePermissionGate.evaluate(using: self.composeRecordingPermissions)
            guard self.scribeCoordinator.presentationRevision == revision else { return }
            if self.permissions != currentPermissions {
                self.permissions = currentPermissions
            }
            guard self.scribeCoordinator.presentationRevision == revision,
                  self.scribeCoordinator.canRefineReviewedDraft else { return }
            guard currentPermissions.microphoneGranted else {
                self.presentScribeRefinementFailure("Allow microphone access in Cadence settings to refine this draft. Your previous draft is still here.")
                return
            }
            do {
                try await self.scribeTranscriptionEngine.updateConfiguration(self.transcriptionConfiguration)
                guard self.scribeCoordinator.presentationRevision == revision,
                  self.scribeCoordinator.canRefineReviewedDraft else { return }
                self.activeScribeTriggerMode = .tapToStartStop
                self.scribeShortcutReleasePending = false
                try await self.scribeCoordinator.beginRefinement()
                self.feedbackService.playScribeActivationSound()
                self.lastError = nil
            } catch is CancellationError {
                self.activeScribeTriggerMode = nil
                self.scribeShortcutReleasePending = false
                self.updateScribePresentation(self.scribeState)
            } catch let VoiceSessionArbiterError.busy(activeKind) {
                self.presentScribeRefinementFailure("Stop the active \(activeKind.displayName) session before refining. Your previous draft is still here.")
            } catch let change as ScribeRecordingPermissionChanged {
                self.presentScribeRefinementFailure("\(change.message) Your previous draft is still here.")
            } catch let error as ScribeContextError {
                self.presentScribeRefinementFailure("\(error.userMessage) Your previous draft is still here.")
            } catch {
                let detail = (error as? SpeechModelSetupError)?.localizedDescription
                    ?? "Refinement could not start recording. Try again."
                self.presentScribeRefinementFailure("\(detail) Your previous draft is still here.")
            }
        }
    }

    private func presentScribeRefinementFailure(_ message: String) {
        activeScribeTriggerMode = nil
        scribeShortcutReleasePending = false
        if scribeCoordinator.failure == .memoryUnavailable {
            updateScribePresentation(scribeState)
            return
        }
        lastError = message
        updateScribePresentation(scribeState, failureMessageOverride: message)
    }

    private func cancelScribeRefinement() {
        guard scribeCoordinator.isRefining else { return }
        activeScribeTriggerMode = nil
        scribeShortcutReleasePending = false
        let revision = scribeCoordinator.presentationRevision
        Task { @MainActor [weak self] in
            guard let self, self.scribeCoordinator.presentationRevision == revision else { return }
            await self.scribeCoordinator.cancelRefinement()
        }
    }

    private func updateScribeComparison() {
        let options = scribeCoordinator.comparisonOptions
        let comparison = scribeCoordinator.comparison
        scribeNotchWindowController.viewModel.updateComparison(options: options, comparison: comparison)
        scribePanelWindowController.viewModel.updateComparison(options: options, comparison: comparison)
    }

    private func toggleScribeComparison(_ versionID: UUID, _ source: ScribeDraftComparison.Source) {
        scribeCoordinator.toggleComparison(versionID: versionID, source: source)
        updateScribeComparison()
    }

    private func restoreScribeRevision(from base: UUID, to destination: UUID) {
        guard !scribeNotchWindowController.viewModel.isInspectingContext else { return }
        scribeCoordinator.restoreRevision(from: base, to: destination)
    }

    private func interruptScribeRefinementForDictationIfNeeded() {
        guard scribeCoordinator.isRefining,
              let actionID = scribeCoordinator.activeRequestID else { return }
        let interruption = ScribeRefinementInterruption(actionID: actionID)
        interruptedScribeRefinement = interruption
        scribeCoordinator.invalidateRefinementCompletion()
        activeScribeTriggerMode = nil
        scribeShortcutReleasePending = false
        scribePanelWindowController.close()
        scribeNotchWindowController.close()
        Task { @MainActor [weak self] in
            guard let self,
                  self.interruptedScribeRefinement == interruption,
                  self.scribeCoordinator.activeRequestID == actionID else { return }
            await self.scribeCoordinator.cancelRefinement()
            self.restoreInterruptedScribeRefinementIfReady()
        }
    }

    private func interruptedScribeRefinementResolution(
        _ interruption: ScribeRefinementInterruption
    ) -> ScribeRefinementInterruption.Resolution {
        interruption.resolution(
            dictationState: state,
            dictationHUD: hudState.visualState,
            activeActionID: scribeCoordinator.activeRequestID,
            scribeState: scribeState,
            isRefining: scribeCoordinator.isRefining
        )
    }

    private func restoreInterruptedScribeRefinementIfReady() {
        guard let interruption = interruptedScribeRefinement else { return }
        switch interruptedScribeRefinementResolution(interruption) {
        case .wait:
            return
        case .forget:
            interruptedScribeRefinement = nil
        case .restoreReview:
            // Dictation publishes its HUD immediately after its callback.
            // Resume on the next main-actor turn so that write cannot hide
            // the restored review, and recheck ownership before presenting.
            Task { @MainActor [weak self] in
                guard let self,
                      self.interruptedScribeRefinement == interruption,
                      self.interruptedScribeRefinementResolution(interruption) == .restoreReview else { return }
                self.interruptedScribeRefinement = nil
                self.updateScribePresentation(self.scribeState)
            }
        }
    }

    private func copyPolishedScribeResult() {
        guard let copy = scribeCoordinator.prepareReviewedCopy() else { return }
        commitScribeCopy(copy.text, historyDraft: copy.history, authorized: { [self] in
            scribeCoordinator.stillOwnsCopy(copy)
        }) { [self] in
            scribeCoordinator.noteReviewedDraftCopied(copy)
        }
    }

    private func copyUnpolishedScribeResult() {
        guard let text = scribeCoordinator.takeUnpolishedDraftForCopy(),
              let historyDraft = scribeCoordinator.unpolishedHistoryDraft() else { return }
        commitScribeCopy(text, historyDraft: historyDraft, authorized: { [self] in
            scribeCoordinator.activeRequestID == historyDraft.requestID
                && scribeCoordinator.takeUnpolishedDraftForCopy()?.utf8.elementsEqual(text.utf8) == true
        })
    }

    private func commitScribeCopy(
        _ text: String, historyDraft: ComposeHistoryDraft?, unsentOnly: Bool = false,
        authorized: @MainActor () -> Bool, onCopied: (() -> Void)? = nil
    ) {
        let revision = scribeCoordinator.presentationRevision
        let board = SystemTextPasteboardWriter()
        let outcome = board.replaceContents(with: text, ifUnchangedSince: board.changeCount) { [self] in
            guard revision == scribeCoordinator.presentationRevision, authorized() else { return false }
            return revision == scribeCoordinator.presentationRevision
        }
        guard outcome == .copied else {
            guard revision == scribeCoordinator.presentationRevision else { return }
            let message = outcome == .ownershipChanged ? "Copy stopped. Check the draft and clipboard." : "Couldn't copy — try again"
            scribeNotchWindowController.showReviewFeedback(message)
            return
        }
        guard revision == scribeCoordinator.presentationRevision else { return }
        onCopied?()
        guard revision == scribeCoordinator.presentationRevision else { return }
        if let historyDraft { appendComposeDraftToHistory(historyDraft) }
        guard revision == scribeCoordinator.presentationRevision else { return }
        if unsentOnly {
            scribeNotchWindowController.showReviewFeedback("Unsent text copied. Check the editor before pasting.")
        } else if scribeCoordinator.insertionOutcomeUncertain {
            scribeNotchWindowController.showReviewFeedback("Full text copied. Check for duplicates before pasting.")
        } else {
            scribeNotchWindowController.showCopyFeedback("Copied to clipboard")
        }
    }

    private var scribeFailureMessage: String? {
        switch scribeCoordinator.failure {
        case let .provider(error):
            if scribeCoordinator.refinementRetryID != nil {
                switch error {
                case .timedOut: return "The edit timed out. Retry with the same instruction."
                case .busy: return "The local model is busy. Retry when it’s ready."
                default: return "The local model was unavailable. Retry without recording again."
                }
            }
            if let provider = scribeCoordinator.providerFailure {
                let message: String
                if scribeCoordinator.waitingForProviderRetry, let delay = provider.retryAfterSeconds {
                    message = "The provider asked Cadence to wait \(delay) seconds. Retry becomes available afterward."
                } else if provider.retryAfterSeconds != nil && provider.retryDisposition == .manualAfterWait {
                    message = "The provider’s wait has ended. You can try again."
                } else {
                    message = provider.userMessage
                }
                return scribeCoordinator.usesSelectedTextContext
                    ? message + " Cadence did not change your selection." : message
            }
            if scribeCoordinator.usesSelectedTextContext {
                return error.selectedTextRewriteMessage + " Compose has not changed your selected text."
            }
            return error.userMessage
        case .context(.captureCleared) where scribeCoordinator.insertionOutcomeUncertain:
            return "Access changed during insertion. Check the editor for text already entered before starting again."
        case .context(.insertionUnconfirmed) where scribeCoordinator.unsentRecovery != nil:
            return "Check the original app for missing words. Copy unsent includes only the text Cadence never tried to type."
        case let .context(error):
            return error.userMessage
        case let .voiceSessionBusy(kind):
            return "Stop the active \(kind.displayName) session before starting Compose."
        case .captureInterrupted:
            return "Recording interrupted. Check for missing words or record again."
        case .noMicrophoneSignal:
            return "No microphone signal. Check the input device and mute setting, then try again."
        case .transcriptionEmpty:
            return "Cadence did not hear a request. Record the request again or use Dictation."
        case .transcription:
            return "Cadence could not transcribe that request. Try again or use Dictation."
        case .memoryUnavailable:
            if scribeCoordinator.insertionOutcomeUncertain {
                return "Document memory changed during insertion. Check the editor for text already entered before starting again."
            }
            return "Memory for this document changed or is unavailable. Start a new Compose request. Cadence did not insert this result."
        case .memoryAmbiguous:
            return "This document has several saved facts. Say which issue you want an update on, then try again. No new draft was generated."
        case .persistentMemoryUnavailable:
            return "Cadence could not confirm the memory change. Check the saved document and review its facts before trying again."
        case .literalRepair:
            return "Cadence could not resolve an exact literal. Use the spoken words, record the request again, or cancel Compose."
        case .missingSource:
            return "Include the text you want rewritten in your recording, then say how to change it. Your original words are still available."
        case .missingConversationSource:
            return "Cadence cannot verify which message you mean by ‘this.’ Say the reply you want to send, or start a new request with the message details. Your original words are still available."
        case let .capability(rejection):
            if scribeCoordinator.usesSelectedTextContext {
                switch rejection {
                case .inputTooLarge:
                    return "This selection is too long for Compose. Select less text and start again."
                case .unavailable, .unsupportedModality, .unsupportedTask:
                    return "The selected provider cannot rewrite this selection. Cancel this request."
                }
            }
            return rejection.userMessage
        case .recipientRestriction:
            if scribeCoordinator.usesSelectedTextContext {
                return "The rewrite may have dropped a restriction in the selection. Try again or cancel. Compose has not changed your selected text."
            }
            return "The draft may have dropped a restriction you gave the recipient. Try again or use your original words."
        case .spokenCorrectionMismatch:
            return "The draft changed a detail or made a tentative plan sound definite. Try again or review your original words."
        case .correctionUnavailable:
            return "I couldn’t match one editable value. Your draft is unchanged. Try naming the sentence and the change."
        case .figuresUnavailable:
            return "I couldn’t match the numbers to that draft. Your draft is unchanged. Choose an earlier draft or name the value to change."
        case .revisionUnavailable:
            return "Choose one available step, Undo or Redo. Your draft is unchanged."
        case .comparisonUnavailable:
            return "Choose a specific earlier draft that’s still available. Your draft is unchanged."
        case .refinementFactsChanged:
            return "I kept your draft because the edit may have changed a number, date or commitment."
        case .refinementUnchanged:
            return "No changes made. Your draft is unchanged."
        case .selectedTextUnchanged:
            return "The rewrite matches your selected text."
        case nil:
            return nil
        }
    }

    private func updateScribePresentation(
        _ state: ScribeSessionState,
        failureMessageOverride: String? = nil,
        failureRecoveryOverride: ScribeNotchFailureRecovery? = nil
    ) {
        if interruptedScribeRefinement != nil {
            restoreInterruptedScribeRefinementIfReady()
            if interruptedScribeRefinement != nil { return }
        }
        if case .failed = state,
           scribeCoordinator.failure == .transcriptionEmpty || scribeCoordinator.failure == .noMicrophoneSignal,
           scribeCoordinator.reviewedResult == nil,
           scribeCoordinator.literalTranscript?.isEmpty != false {
            scribePanelWindowController.close()
            scribeNotchWindowController.close()
            let message = scribeCoordinator.failure == .noMicrophoneSignal
                ? CadenceError.audioInputUnavailable.localizedDescription : "No speech"
            updateScribeHUD(for: state, failureMessage: message)
            return
        }
        switch state {
        case .listening, .transcribing, .generating, .generatingSlow:
            scribeReplacementCompleted = false
        default:
            break
        }

        let resolvedFailureMessage = failureMessageOverride ?? scribeFailureMessage
        let selectedTextContextStatus: String?
        switch state {
        case .reviewing, .insertionRecovery:
            selectedTextContextStatus = scribeCoordinator.usesSelectedTextContext
                ? scribeCoordinator.selectedTextContextStatus : nil
        default:
            selectedTextContextStatus = nil
        }
        scribeNotchWindowController.viewModel.updateSelectedTextContextStatus(selectedTextContextStatus)
        scribePanelWindowController.viewModel.updateSelectedTextContextStatus(selectedTextContextStatus)
        let sessionFactsSource: ScribeSessionFactsReviewSource?
        switch state {
        case .reviewing, .insertionRecovery:
            sessionFactsSource = scribeCoordinator.sessionFactsReviewSource
        default:
            sessionFactsSource = nil
        }
        let sessionMemoryStatus = sessionFactsSource?.status
        scribeNotchWindowController.viewModel.updateSessionMemoryContextStatus(sessionMemoryStatus)
        scribePanelWindowController.viewModel.updateSessionMemoryContextStatus(sessionMemoryStatus)
        scribeNotchWindowController.viewModel.updateSessionFactsReviewSource(sessionFactsSource)
        scribePanelWindowController.viewModel.updateSessionFactsReviewSource(sessionFactsSource)
        let reviewSource = selectedTextContextStatus == nil ? nil : scribeCoordinator.selectedTextReviewSource
        scribeNotchWindowController.viewModel.updateSelectedTextReviewSource(reviewSource)
        scribePanelWindowController.viewModel.updateSelectedTextReviewSource(reviewSource)
        scribeNotchWindowController.viewModel.unsentRecovery = scribeCoordinator.unsentRecovery
        scribePanelWindowController.viewModel.unsentRecovery = scribeCoordinator.unsentRecovery
        updateComposeCursorAvailability()
        let insertionOutcomeUncertain = scribeCoordinator.insertionOutcomeUncertain
        scribeNotchWindowController.viewModel.updateInsertionOutcomeUncertain(insertionOutcomeUncertain)
        scribePanelWindowController.viewModel.updateInsertionOutcomeUncertain(insertionOutcomeUncertain)
        let canUseScreenContext: Bool
        if #available(macOS 15.2, *) {
            canUseScreenContext = featureFlags.composeContextEnabled
                && scribeCoordinator.screenContextReviewCandidate != nil
        } else {
            canUseScreenContext = false
        }
        scribeNotchWindowController.viewModel.updateScreenDraftAvailability(
            canUseScreenContext, revision: scribeCoordinator.presentationRevision
        )
        let reviewNotice: String?
        if case .reviewing = state {
            reviewNotice = reviewSource?.isExcluded == true ? reviewSource?.exclusionMessage
                : (resolvedFailureMessage ?? scribeCoordinator.projectStyleNotice)
        } else {
            reviewNotice = nil
        }
        updateScribeComparison()
        let navigation = scribeCoordinator.revisionNavigation
        scribeNotchWindowController.viewModel.revisionNavigation = navigation
        scribePanelWindowController.viewModel.revisionNavigation = navigation
        let refinementRetryID = scribeCoordinator.refinementRetryID
        if case .reviewing = state, case .provider = scribeCoordinator.failure,
           reviewNotice != nil, refinementRetryID == nil, scribeCoordinator.canRetryGeneration {
            scribeNotchWindowController.viewModel.providerRetryRevision = scribeCoordinator.presentationRevision
        } else {
            scribeNotchWindowController.viewModel.providerRetryRevision = nil
        }
        let preview = scribeCoordinator.cloudRefinementPreview
        let reviewRequired = scribeCoordinator.requiresCloudRefinementReview
        scribeNotchWindowController.viewModel.cloudRefinementPreview = preview
        scribePanelWindowController.viewModel.cloudRefinementPreview = preview
        scribeNotchWindowController.viewModel.requiresCloudRefinementReview = reviewRequired
        scribePanelWindowController.viewModel.requiresCloudRefinementReview = reviewRequired
        scribeNotchWindowController.viewModel.refinementRetryID = refinementRetryID
        scribePanelWindowController.viewModel.refinementRetryID = refinementRetryID
        scribeNotchWindowController.viewModel.updateEditableDraft(scribeCoordinator.editableDraft)
        scribeNotchWindowController.viewModel.updateRefinement(
            canRefineReviewedDraft: scribeCoordinator.canRefineReviewedDraft,
            canUndoRefinement: scribeCoordinator.canUndoRefinement,
            unavailableReason: scribeCoordinator.refinementUnavailableReason,
            isRefining: scribeCoordinator.isRefining,
            reviewNotice: reviewNotice,
            lastInstruction: scribeCoordinator.lastRefinementInstruction
        )
        scribePanelWindowController.viewModel.updateRefinement(
            canRefineReviewedDraft: scribeCoordinator.canRefineReviewedDraft,
            canUndoRefinement: scribeCoordinator.canUndoRefinement,
            unavailableReason: scribeCoordinator.refinementUnavailableReason,
            isRefining: scribeCoordinator.isRefining,
            lastInstruction: scribeCoordinator.lastRefinementInstruction
        )
        let presentationTranscript: String?
        if case .failed = state {
            presentationTranscript = scribeCoordinator.literalRecoveryTranscript
        } else {
            presentationTranscript = scribeCoordinator.isRefining
                ? scribeCoordinator.lastRefinementInstruction : scribeCoordinator.literalTranscript
        }
        var recovery = ScribeNotchFailureRecovery.providerRecovery(for: scribeCoordinator.providerFailure)
        if recovery == .retryGeneration && !scribeCoordinator.canRetryGeneration {
            recovery = ScribeNotchFailureRecovery.none
        }
        var presentation = ScribeNotchPresentation.project(
            state: state,
            literalTranscript: presentationTranscript,
            failureMessage: resolvedFailureMessage,
            canRetryGeneration: scribeCoordinator.canRetryGeneration,
            failureRecovery: failureRecoveryOverride ?? recovery,
            transcriptOnly: scribeCoordinator.isTranscriptOnly,
            literalFailureGeneration: scribeCoordinator.literalFailureGeneration,
            literalReviewAttemptID: scribeCoordinator.literalReviewAttemptID
        )
        presentation.draftLabel = scribeCoordinator.reviewLabel
        scribePanelWindowController.viewModel.draftLabel = presentation.draftLabel
        scribePanelWindowController.viewModel.literalReviewAttemptID = presentation.literalReviewAttemptID
        scribeNotchWindowController.viewModel.updateExactLiterals(scribeCoordinator.exactLiterals)

        #if DEBUG
        if ScribeLaunchFixtures.current != nil,
           !ScribeLaunchFixtures.usesNotchPresentation {
            scribeNotchWindowController.close()
            scribePanelWindowController.update(
                state: state,
                failureMessage: failureMessageOverride ?? scribeFailureMessage,
                literalTranscript: scribeCoordinator.literalRecoveryTranscript,
                environmentCue: scribeCoordinator.resolvedEnvironment?.cue,
                targetDisplayName: scribeCoordinator.targetDisplayName,
                exactLiterals: scribeCoordinator.exactLiterals,
                canRetryGeneration: scribeCoordinator.canRetryGeneration
            )
        } else {
            scribePanelWindowController.close()
            scribeNotchWindowController.update(presentation)
        }
        #else
        scribePanelWindowController.close()
        scribeNotchWindowController.update(presentation)
        #endif

        updateScribeHUD(for: state, failureMessage: resolvedFailureMessage)
    }

    private func updateScribeHUD(
        for state: ScribeSessionState,
        failureMessage: String? = nil,
        envelope: HUDWaveformEnvelope? = nil
    ) {
        guard interruptedScribeRefinement == nil, coordinator.canYieldPresentation else { return }
        // The approval card owns this decision. Do not show a second
        // “Composed” or “Transcribing” indicator while waiting for consent.
        if scribeCoordinator.cloudRefinementPreview != nil {
            hudController.update(with: .idle)
            return
        }
        let visualState = ScribeHUDProjection.visualState(
            for: state,
            replacementCompleted: scribeReplacementCompleted,
            failureMessage: failureMessage
        )

        guard visualState != .idle else {
            if case .succeeded = state {
                if scribeCoordinator.completedDelivery == .eventsPosted {
                    coordinator.presentComposeDeliveryNotice()
                } else {
                    hudController.update(with: .idle)
                }
            } else {
                let discardedComposedDraft: Bool
                if case .cancelled = state {
                    discardedComposedDraft = hidesHUDForComposedDraftDiscard
                } else {
                    discardedComposedDraft = false
                }
                restoreIdleHUDAfterScribe(
                    discardedComposedDraft: discardedComposedDraft
                )
            }
            return
        }

        guard coordinator.claimPresentationForCompose() else { return }
        let localLabel = scribeCoordinator.isRefining && visualState == .scribeRecording ? "Recording revision"
            : scribeCoordinator.isRecordingMemoryCommand ? "Saved memory only"
            : (scribeCoordinator.isTranscriptOnly ? "Words only · On this Mac"
                : (scribeCoordinator.usesProjectStyle ? "Project style · One recording" : ""))
        var hud = HUDState(
            visualState: visualState,
            subtitle: localLabel,
            level: scribeAudioLevel,
            waveformLevels: scribeWaveformLevels,
            isVisible: true,
            showsSubtitle: !localLabel.isEmpty,
            recordingIndicator: visualState == .scribeRecording ? recordingIndicator : nil
        )
        hud.waveformEnvelope = envelope
        switch visualState {
        case .scribeRecording, .scribeTranscribing:
            if !scribeCoordinator.isTranscriptOnly && !scribeCoordinator.isRecordingMemoryCommand {
                hud.writingCue = .composing
            }
        case .scribed:
            if scribeCoordinator.reviewLabel == .polished { hud.writingCue = .polished }
        default:
            break
        }
        if case .listening(let id) = state, !scribeCoordinator.isRefining,
           scribeWaveformLevels.contains(where: { $0 > 0 }) {
            hud.waveformDrawing = scribePerformanceRecorder.drawing(for: id)
        }
        hudController.update(with: hud)
    }

    private func updateScribeAudioLevel(_ level: Double, envelope: HUDWaveformEnvelope?) {
        guard case let .listening(id) = scribeState, level.isFinite else { return }
        let normalized = max(0, min(1, level))
        // Skip a redraw only once the entire visible waveform is unchanged.
        // Never impose a fixed frame rate on a high-refresh display.
        guard normalized != scribeAudioLevel || (envelope?.liveLevel ?? 0) > 0
                || scribeWaveformLevels.contains(where: { $0 != normalized }) else { return }
        scribeAudioLevel = normalized
        if !scribeWaveformLevels.isEmpty {
            scribeWaveformLevels.removeFirst()
        }
        scribeWaveformLevels.append(normalized)
        updateScribeHUD(for: scribeState, envelope: envelope)
        if awaitingScribeWaveform {
            awaitingScribeWaveform = false
            scribePerformanceRecorder.mark(.firstWaveformUpdate, actionID: id)
        }
    }

    private func restoreIdleHUDAfterScribe(
        discardedComposedDraft: Bool = false
    ) {
        scribeAudioLevel = 0
        scribeWaveformLevels = Array(repeating: 0, count: 16)
        switch ScribeHUDRestorationAction.resolve(
            requiredPermissionsGranted: permissions.allRequiredGranted,
            isDictationIdle: isDictationIdle,
            discardedComposedDraft: discardedComposedDraft
        ) {
        case .hide:
            hudController.update(with: .idle)
        case .leaveCurrentHUD:
            return
        case .showIdle:
            hudController.update(with: .idle)
        case .showReadyLogo:
            coordinator.presentLogoIdle()
        }
    }

    private func bindScribeCoordinator() {
        scribeScreenDraftReviewController.onPhaseChange = { [weak self] phase in
            guard let self else { return }
            self.scribeNotchWindowController.viewModel.updateScreenDraftPhase(
                phase, phaseID: self.scribeScreenDraftReviewController.phaseID
            )
        }
        coordinator.onScribeRequested = { [weak self] in
            self?.handleScribeShortcutPress()
        }
        coordinator.onScribeReleased = { [weak self] in
            self?.handleScribeShortcutRelease()
        }
        coordinator.onScribeDoublePressed = { [weak self] in
            self?.handleScribeShortcutDoublePress()
        }
        scribePersistentMemoryRuntime?.onMaintenanceUnavailable = { [weak self] in
            self?.scribePersistentMemoryStatus = "Saved memory stopped because Cadence could not maintain the local store. Retry opening saved memory."
        }
        scribePersistentMemoryRuntime?.onPausedDraftChange = { [weak self] in self?.pausedDraftHandle = $0 }
        scribeCoordinator.onProviderRetryAvailable = { [weak self] in
            guard let self, self.scribeState == self.scribeCoordinator.state,
                  let message = self.scribeFailureMessage else { return }
            self.scribeNotchWindowController.viewModel.enableProviderRetry(
                message: message, revision: self.scribeCoordinator.presentationRevision
            )
            self.scribePanelWindowController.viewModel.enableProviderRetry(for: self.scribeState, message: message)
        }
        scribeCoordinator.onInsertedHistoryDraft = { [weak self] draft, evidence in
            self?.appendComposeDraftToHistory(draft, delivery: evidence)
        }
        scribeCoordinator.onStateChange = { [weak self] state in
            guard let self else { return }
            if self.scribeScreenDraftReviewController.phase != .idle,
               self.scribeCoordinator.screenContextReviewCandidate == nil ||
                self.scribeNotchWindowController.viewModel.reviewRevision != self.scribeCoordinator.presentationRevision {
                self.scribeScreenDraftReviewController.cancel()
            }
            // Cancellation and capture interruption may leave listening
            // without a shortcut release. Retire only that recording's trigger.
            if case .listening = self.scribeState, self.scribeState != state {
                self.activeScribeTriggerMode = nil
                self.scribeShortcutReleasePending = false
            }
            if case .listening = state, self.scribeState != state {
                self.awaitingScribeWaveform = !self.scribeCoordinator.isRefining
                self.scribeAudioLevel = 0
                self.scribeWaveformLevels = Array(repeating: 0, count: 16)
            }
            let previousState = self.scribeState
            self.scribeState = state
            if case .transcribing = state,
               self.interruptedScribeRefinement == nil {
                self.playScribeProcessingFeedback()
            }
            self.updateScribePresentation(state)
            // Freeze the content-free event before another action changes
            // the provider, failure, profile or attempt. Never enqueue a draft.
            let provider = self.scribeCoordinator.activeProviderKind.map(Self.diagnosticProviderForKind) ?? .none
            guard let event = self.scribeDiagnosticEvent(state, previous: previousState, provider: provider) else { return }
            let revision = self.diagnosticsClearRevision
            Task { @MainActor [weak self] in
                guard let self, self.diagnosticsClearRevision == revision else { return }
                await self.scribeDiagnosticsService.record(event)
            }
        }
        scribeCoordinator.onAudioLevel = { [weak self] level, envelope in
            self?.updateScribeAudioLevel(level, envelope: envelope)
        }

        let viewModel = scribePanelWindowController.viewModel
        viewModel.readingSize = composeReadingSize
        viewModel.onStop = { [weak self] in self?.stopScribeRecording() }
        viewModel.onCancel = { [weak self] in
            self?.cancelScribe(discardsReviewedDraft: true)
        }
        viewModel.onRetry = { [weak self] in self?.retryScribe() }
        viewModel.onRecordAgainAfterFailure = { [weak self] in
            guard let self, case .failed = self.scribeState,
                  self.scribeStartup == nil, self.activeScribeTriggerMode == nil,
                  !self.scribeCoordinator.canRetryGeneration else { return }
            self.showScribe()
        }
        viewModel.onReRecord = { [weak self] in self?.reRecordScribe() }
        viewModel.onRetryRefinement = { [weak self] id in
            Task { @MainActor [weak self] in
                await self?.scribeCoordinator.retryRefinement(id: id)
            }
        }
        viewModel.onRefine = { [weak self] in self?.refineScribeDraft() }
        viewModel.onCloudRefinementDecision = { [weak self] id, send in
            Task { @MainActor [weak self] in
                await self?.scribeCoordinator.respondToCloudRefinement(id: id, send: send)
            }
        }
        viewModel.onToggleComparison = { [weak self] in self?.toggleScribeComparison($0, $1) }
        viewModel.onRestoreRevision = { [weak self] in self?.restoreScribeRevision(from: $0, to: $1) }
        viewModel.onCancelRefinement = { [weak self] in self?.cancelScribeRefinement() }
        viewModel.onUseLiteral = { [weak self] in self?.scribeCoordinator.useLiteralTranscript() }
        viewModel.onStopDrafting = { [weak self] id in
            self?.scribeCoordinator.stopDraftingAndReviewWords(attemptID: id)
        }
        viewModel.onInsert = { [weak self] in self?.insertScribeResult() }
        viewModel.onExcludeSelectedTextSource = { [weak self] in self?.scribeCoordinator.excludeSelectedTextSource(id: $0) }
        viewModel.onInspectSelectedTextSource = { [weak self] in self?.scribeCoordinator.canInspectSelectedTextSource(id: $0) ?? false }
        viewModel.onPreviewSelectedTextSource = { [weak self] id, kind in
            await self?.scribeCoordinator.previewSelectedTextSource(id: id, kind: kind)
        }
        viewModel.onRecordWithoutSelectedSource = { [weak self] in self?.reRecordScribe(excludingSourceID: $0) }
        viewModel.onRefreshSelectedTextSource = { [weak self] in self?.refreshScribeSelectedSource(id: $0) }
        viewModel.onRegenerateExcludingFacts = { [weak self] in self?.regenerateScribeExcludingFacts($0) }
        viewModel.onSavePersistentMemory = { [weak self] in
            _ = self?.scribeCoordinator.confirmPersistentMemoryProposal(id: $0)
        }
        viewModel.onReviewPausedDraft = { [weak self] id in
            Task { @MainActor [weak self] in
                guard let self, self.featureFlags.scribeEnabled, self.scribePersistentMemoryAvailable,
                      self.activeScribeTriggerMode == nil, self.isDictationIdle else { return }
                await self.scribeCoordinator.reviewPausedDraft(requestID: id)
            }
        }
        viewModel.onDiscardPausedDraft = { [weak self] in self?.scribeCoordinator.discardPausedDraft(requestID: $0) }
        viewModel.onConfirmPersistentMemoryForget = { [weak self] in
            _ = self?.scribeCoordinator.confirmPersistentMemoryForgetProposal(id: $0)
        }
        viewModel.onInsertUnpolished = { [weak self] in self?.insertScribeResult(unpolished: true) }
        viewModel.onCopyUnsent = { [weak self] id in
            guard let self, let text = self.scribeCoordinator.unsentTextForCopy(id: id) else { return }
            self.commitScribeCopy(text, historyDraft: nil, unsentOnly: true, authorized: {
                self.scribeCoordinator.unsentTextForCopy(id: id)?.utf8.elementsEqual(text.utf8) == true
            })
        }
        viewModel.onCopyPolished = { [weak self] in self?.copyPolishedScribeResult() }
        viewModel.onCopyUnpolished = { [weak self] in self?.copyUnpolishedScribeResult() }
        viewModel.onClose = { [weak self] in
            Task { @MainActor [weak self] in
                guard let self else { return }
                await self.scribeCoordinator.dismissPanel()
                self.scribePanelWindowController.close()
                self.scribeNotchWindowController.close()
                self.restoreIdleHUDAfterScribe()
            }
        }

        let notchViewModel = scribeNotchWindowController.viewModel
        notchViewModel.readingSize = composeReadingSize
        notchViewModel.onBeginEdit = { [weak self] id in
            self?.scribeCoordinator.authorizeDraftEdit(baseVersionID: id) == true
        }
        notchViewModel.onSaveEdit = { [weak self] id, text in
            guard let self else { return false }
            do {
                try self.scribeCoordinator.editReviewedDraft(text, baseVersionID: id)
                return true
            } catch {
                return false
            }
        }
        notchViewModel.onBeginScreenDraft = { [weak self] revision in
            guard let self, self.scribeCoordinator.presentationRevision == revision,
                  self.scribeScreenDraftReviewController.phase == .idle,
                  let candidate = self.scribeCoordinator.screenContextReviewCandidate,
                  self.featureFlags.composeContextEnabled else { return }
            if !self.scribeScreenDraftReviewController.begin(candidate) {
                self.scribeNotchWindowController.showReviewFeedback("Screen context is unavailable")
            }
        }
        notchViewModel.onApproveScreenReading = { [weak self] phaseID in
            guard let self, self.scribeScreenDraftReviewController.canRequestReading(phaseID: phaseID) else { return }
            let granted = self.permissionsService.requestScreenRecordingAccess()
            // The system prompt can run a nested event loop.
            guard self.scribeScreenDraftReviewController.phaseID == phaseID else { return }
            guard granted else {
                self.scribeScreenDraftReviewController.cancel()
                self.scribeNotchWindowController.showReviewFeedback("Screen Recording access is needed")
                return
            }
            self.scribeScreenDraftReviewController.approveLocalReading()
        }
        notchViewModel.onApproveScreenProviderUse = { [weak self] phaseID in
            guard let self, self.scribeScreenDraftReviewController.phaseID == phaseID else { return }
            self.scribeScreenDraftReviewController.approveProviderUse()
        }
        notchViewModel.onCopyScreenDraft = { [weak self] phaseID in
            guard let self, self.scribeScreenDraftReviewController.phaseID == phaseID,
                  let text = self.scribeScreenDraftReviewController.copyableDraft() else { return }
            self.commitScribeCopy(text, historyDraft: nil, authorized: {
                self.scribeScreenDraftReviewController.phaseID == phaseID
                    && self.scribeScreenDraftReviewController.copyableDraft()?.utf8.elementsEqual(text.utf8) == true
            })
        }
        notchViewModel.onCancelScreenDraft = { [weak self] phaseID in
            guard let self, self.scribeScreenDraftReviewController.phaseID == phaseID else { return }
            self.scribeScreenDraftReviewController.cancel()
        }
        notchViewModel.onInsert = { [weak self] in self?.insertScribeResult() }
        notchViewModel.onExcludeSelectedTextSource = { [weak self] in self?.scribeCoordinator.excludeSelectedTextSource(id: $0) }
        notchViewModel.onInspectSelectedTextSource = { [weak self] in self?.scribeCoordinator.canInspectSelectedTextSource(id: $0) ?? false }
        notchViewModel.onPreviewSelectedTextSource = viewModel.onPreviewSelectedTextSource
        notchViewModel.onRecordWithoutSelectedSource = { [weak self] in self?.reRecordScribe(excludingSourceID: $0) }
        notchViewModel.onRefreshSelectedTextSource = { [weak self] in self?.refreshScribeSelectedSource(id: $0) }
        notchViewModel.onRegenerateExcludingFacts = { [weak self] in self?.regenerateScribeExcludingFacts($0) }
        notchViewModel.onSavePersistentMemory = { [weak self] in
            _ = self?.scribeCoordinator.confirmPersistentMemoryProposal(id: $0)
        }
        notchViewModel.onReviewPausedDraft = viewModel.onReviewPausedDraft
        notchViewModel.onDiscardPausedDraft = viewModel.onDiscardPausedDraft
        viewModel.onDismissMemoryNotice = { [weak self] requestID in
            self?.scribeCoordinator.dismissMemoryNotice(requestID: requestID)
        }
        notchViewModel.onDismissMemoryNotice = viewModel.onDismissMemoryNotice
        notchViewModel.onConfirmPersistentMemoryForget = { [weak self] in
            _ = self?.scribeCoordinator.confirmPersistentMemoryForgetProposal(id: $0)
        }
        notchViewModel.onCopy = { [weak self] in
            guard let self else { return }
            if case .failed = self.scribeState {
                self.copyUnpolishedScribeResult()
            } else {
                self.copyPolishedScribeResult()
            }
        }
        notchViewModel.onDiscard = { [weak self] in
            self?.cancelScribe(discardsReviewedDraft: true)
        }
        notchViewModel.onRetry = { [weak self] in self?.retryScribe() }
        notchViewModel.onRetryReviewedGeneration = { [weak self] revision in
            guard let self, case .reviewing = self.scribeState,
                  self.scribeCoordinator.presentationRevision == revision,
                  self.scribeNotchWindowController.viewModel.providerRetryRevision == revision,
                  !self.scribeNotchWindowController.viewModel.isInspectingContext else { return }
            self.retryScribe()
        }
        notchViewModel.onCopyUnsent = viewModel.onCopyUnsent
        notchViewModel.onRetryRefinement = viewModel.onRetryRefinement
        notchViewModel.onRefine = { [weak self] in self?.refineScribeDraft() }
        notchViewModel.onCloudRefinementDecision = viewModel.onCloudRefinementDecision
        notchViewModel.onToggleComparison = { [weak self] in self?.toggleScribeComparison($0, $1) }
        notchViewModel.onRestoreRevision = viewModel.onRestoreRevision
        notchViewModel.onCancelRefinement = { [weak self] in self?.cancelScribeRefinement() }
        notchViewModel.onStopDrafting = viewModel.onStopDrafting
        notchViewModel.onReviewTranscript = { [weak self] generation in
            guard let self, self.activeScribeTriggerMode == nil else { return }
            self.scribeCoordinator.reviewFailedRecording(generation: generation)
        }
        notchViewModel.onRetryStartup = { [weak self] id in
            guard let self, case .failed(nil, _) = self.scribeState,
                  case let .providerStartup(offer) = self.scribeNotchWindowController.viewModel.failureRecovery,
                  offer.id == id, offer.action == .retry, self.scribeStartup == nil,
                  self.activeScribeTriggerMode == nil else { return }
            self.beginScribe(triggerMode: .tapToStartStop)
        }
        notchViewModel.onLocalRecording = { [weak self] id, memoryOnly in
            guard let self, case .failed(nil, _) = self.scribeState,
                  case let .providerStartup(offer) = self.scribeNotchWindowController.viewModel.failureRecovery,
                  offer.id == id, self.activeScribeTriggerMode == nil,
                  !memoryOnly || (offer.allowsMemory && self.scribePersistentMemoryAvailable) else { return }
            self.beginScribe(triggerMode: .tapToStartStop, mode: memoryOnly ? .savedMemory : .wordsOnly)
        }
        notchViewModel.onConfigureProvider = { [weak self] in
            self?.presentScribeProviderSetup()
        }
        notchViewModel.onReturnToTargetApp = { [weak self] in
            guard let self, case .failed = self.scribeState, self.scribeStartup == nil,
                  self.scribeNotchWindowController.viewModel.failureRecovery == .returnToTargetApp else { return }
            if let original = self.scribeRecoveryApplication,
               self.focusedApplicationMonitor.activateValidatedExternal(original) {
                self.cancelScribe(dismissImmediately: true)
            } else {
                self.scribeNotchWindowController.showReviewFeedback(
                    "Open the app where you want to write, place the cursor, and try again."
                )
            }
        }
        notchViewModel.onOpenPermissions = { [weak self] in
            self?.cancelScribe(dismissImmediately: true)
            self?.showPermissionSetup()
        }
        notchViewModel.onReplacementCompleted = { [weak self] in
            guard let self,
                  case .reviewing = self.scribeState,
                  !self.scribeReplacementCompleted else { return }
            self.scribeReplacementCompleted = true
            if self.scribeCoordinator.cloudRefinementPreview == nil {
                self.playScribeCompletionFeedback()
            }
            self.updateScribeHUD(for: self.scribeState)
        }
        scribeNotchWindowController.onOutsideClickAfterCopy = { [weak self] in
            self?.cancelScribe(dismissImmediately: true)
        }
    }

    private func playScribeProcessingFeedback() {
        #if DEBUG
        guard !ScribeLaunchFixtures.usesIsolatedRuntimeStorage else { return }
        #endif
        feedbackService.playScribeProcessingSound()
    }

    private func playScribeCompletionFeedback() {
        #if DEBUG
        guard !ScribeLaunchFixtures.usesIsolatedRuntimeStorage else { return }
        #endif
        feedbackService.playScribeCompletionSound()
    }

    @discardableResult
    private func revalidateAdaptiveScribeReaders() -> Bool {
        _ = adaptiveScribeReaderMonitor.revalidate()
        let availability = adaptiveScribeReaderMonitor.state.scribeAvailability
        adaptiveScribeV2Availability = availability
        return Self.enforceAdaptiveScribeEntry(
            availability: availability,
            cancelActiveCoordinator: { [weak self] in
                guard let self else { return }
                self.scribePanelWindowController.close()
                self.scribeNotchWindowController.close()
                self.restoreIdleHUDAfterScribe()
                Task { @MainActor [weak self] in
                    await self?.scribeCoordinator.cancel()
                }
            },
            presentSetup: { [weak self] in
                self?.isScribeProviderSetupPresented = true
                self?.showMainWindow()
            }
        )
    }

    private func invalidateAdaptiveScribeRuntime() {
        #if DEBUG
        guard ScribeLaunchFixtures.current == nil else { return }
        #endif
        adaptiveScribeV2Availability = .setupRequired
        scribePanelWindowController.close()
        scribeNotchWindowController.close()
        restoreIdleHUDAfterScribe()
        scribeCoordinator.invalidateProviderWork()
        Task { @MainActor [weak self] in
            await self?.scribeCoordinator.cancel()
        }
    }

    static func enforceAdaptiveScribeEntry(
        availability: AdaptiveScribeAvailability,
        cancelActiveCoordinator: () -> Void,
        presentSetup: () -> Void
    ) -> Bool {
        guard availability == .enabled else {
            cancelActiveCoordinator()
            presentSetup()
            return false
        }
        return true
    }

    private func scribeDiagnosticEvent(
        _ state: ScribeSessionState, previous: ScribeSessionState, provider: ScribeDiagnosticProvider
    ) -> ScribeDiagnosticEvent? {
        let adapted = provider != .none && !scribeCoordinator.usesProjectStyle && scribeAppAdaptationEnabled
        let attempt = scribeCoordinator.diagnosticAttempt
        let event: ScribeDiagnosticEvent?
        switch state {
        case .listening:
            event = ScribeDiagnosticEvent(
                kind: .captureCompleted,
                phase: .capture,
                provider: provider,
                outcome: .success,
                appAdaptationEnabled: adapted
            )
        case .transcribing:
            event = ScribeDiagnosticEvent(
                kind: .transcriptionStarted,
                phase: .transcription,
                provider: provider,
                outcome: .success
            )
        case .generating:
            guard attempt != .notApplicable else { return nil }
            event = ScribeDiagnosticEvent(
                kind: .generationStarted,
                phase: .generation,
                provider: provider,
                outcome: .success,
                attempt: attempt,
                appAdaptationEnabled: adapted
            )
        case .generatingSlow:
            event = nil
        case .reviewing:
            // Editing, local commands, literal recovery and prepared notes
            // can all show review without a completed model generation.
            guard provider != .none, attempt != .notApplicable else { return nil }
            switch previous {
            case .generating, .generatingSlow: break
            default: return nil
            }
            event = ScribeDiagnosticEvent(
                kind: .generationCompleted,
                phase: .generation,
                provider: provider,
                outcome: scribeCoordinator.failure == nil ? .success : Self.diagnosticOutcome(
                    for: scribeCoordinator.providerFailure, fallback: scribeCoordinator.failure
                ),
                attempt: attempt
            )
        case .insertionRecovery:
            event = ScribeDiagnosticEvent(
                kind: .insertionVerificationCompleted,
                phase: .insertion,
                provider: provider,
                outcome: scribeCoordinator.failure == .context(.insertionUnconfirmed)
                    ? .insertionFailed : .targetChanged
            )
        case .succeeded:
            event = ScribeDiagnosticEvent(
                kind: .insertionAttemptCompleted,
                phase: .insertion,
                provider: provider,
                outcome: .insertionAttempted
            )
        case .cancelled:
            event = ScribeDiagnosticEvent(
                kind: .reviewFallbackChosen,
                phase: .review,
                provider: provider,
                outcome: .cancelled
            )
        case .failed:
            let outcome = Self.diagnosticOutcome(for: scribeCoordinator.providerFailure, fallback: scribeCoordinator.failure)
            switch previous {
            case .generating, .generatingSlow:
                event = ScribeDiagnosticEvent(kind: .generationCompleted, phase: .generation,
                                              provider: provider, outcome: outcome, attempt: attempt)
            case .transcribing:
                event = ScribeDiagnosticEvent(kind: .transcriptionCompleted, phase: .transcription,
                                              provider: .none, outcome: outcome)
            case .listening:
                event = ScribeDiagnosticEvent(kind: .captureCompleted, phase: .capture,
                                              provider: .none, outcome: outcome)
            default:
                return nil
            }
        case .idle, .inserting, .persistentMemoryProposal, .persistentMemoryForgetProposal, .memoryNotice:
            event = nil
        }
        return event
    }

    private func recordScribeDiagnostic(
        kind: ScribeDiagnosticKind,
        phase: ScribeDiagnosticPhase,
        provider: ScribeDiagnosticProvider,
        outcome: ScribeDiagnosticOutcome
    ) async {
        await scribeDiagnosticsService.record(ScribeDiagnosticEvent(
            kind: kind,
            phase: phase,
            provider: provider,
            outcome: outcome
        ))
    }

    private var diagnosticProvider: ScribeDiagnosticProvider {
        if let configuredScribeProviderKind { return Self.diagnosticProviderForKind(configuredScribeProviderKind) }
        if case .ready(.legacyLocal) = scribeProviderReadiness { return .legacyLocal }
        return .none
    }

    private static func diagnosticProviderForKind(_ kind: ScribeProviderKind) -> ScribeDiagnosticProvider {
        switch kind {
        case .openAIDirect, .openRouter: return .none
        case .deepSeek: return .deepSeek
        case .advanced: return .advanced
        case .legacyLocal: return .legacyLocal
        }
    }

    private static func diagnosticOutcome(for error: Error) -> ScribeDiagnosticOutcome {
        if let failure = error as? ScribeProviderFailure {
            return diagnosticOutcome(for: failure, fallback: nil)
        }
        if error is CancellationError { return .cancelled }
        if error is ScribeProviderConfigurationError { return .configurationInvalid }
        return .otherSafeCategory
    }

    private static func diagnosticOutcome(
        for failure: ScribeProviderFailure?,
        fallback: ScribeSessionFailure?
    ) -> ScribeDiagnosticOutcome {
        if let failure {
            switch failure.category {
            case .setupRequired: return .setupRequired
            case .configurationInvalid: return .configurationInvalid
            case .credentialRejected: return .credentialRejected
            case .balanceRequired: return .balanceRequired
            case .rateLimited: return .rateLimited
            case .transportUnavailable, .unsafeConnection: return .transportUnavailable
            case .timedOut: return .timedOut
            case .providerUnavailable: return .providerUnavailable
            case .providerRejected, .incompatibleRequest, .endpointNotFound: return .providerRejected
            case .invalidResponse: return .invalidResponse
            case .cancelled: return .cancelled
            }
        }
        switch fallback {
        case .transcriptionEmpty: return .transcriptionEmpty
        case .transcription, .captureInterrupted, .noMicrophoneSignal: return .transcriptionFailed
        case .context(.targetChanged): return .targetChanged
        case .context: return .insertionFailed
        case .provider(.offline): return .transportUnavailable
        case .provider(.timedOut): return .timedOut
        case .provider(.cancelled): return .cancelled
        case .provider: return .providerUnavailable
        case .voiceSessionBusy, .memoryUnavailable, .memoryAmbiguous, .persistentMemoryUnavailable, .literalRepair, .missingSource, .missingConversationSource, .capability, .recipientRestriction, .refinementUnchanged, .refinementFactsChanged, .comparisonUnavailable, .revisionUnavailable, .figuresUnavailable, .correctionUnavailable, .spokenCorrectionMismatch, .selectedTextUnchanged, nil: return .otherSafeCategory
        }
    }

    private static func diagnosticReadiness(
        _ readiness: ScribeProviderReadiness
    ) -> ScribeDiagnosticReadiness {
        switch readiness {
        case .disabled: return .disabled
        case .setupRequired: return .setupRequired
        case .validating: return .validating
        case .ready: return .ready
        case .temporarilyUnavailable: return .temporarilyUnavailable
        case .configurationInvalid: return .configurationInvalid
        case .needsAttention: return .needsAttention
        case .deprecated: return .deprecated
        case .removed: return .removed
        }
    }

    #if DEBUG
    private func presentScribeLaunchFixtureIfNeeded() {
        guard let fixture = ScribeLaunchFixtures.current else { return }
        if fixture == .settings, ProcessInfo.processInfo.arguments.contains("--hud-fixture-preparing") {
            hudMotionPreviewTask = Task { @MainActor [weak self] in
                try? await Task.sleep(for: .milliseconds(500))
                guard !Task.isCancelled, let self else { return }
                hudController.update(with: HUDState(
                    visualState: .preparingModel,
                    subtitle: "The first setup can take a moment.",
                    level: 0,
                    waveformLevels: Array(repeating: 0, count: 16),
                    isVisible: true,
                    showsSubtitle: true
                ))
            }
            return
        }
        let result = ScribeResult(
            requestID: UUID(),
            text: "Update `parseID` after reviewing this synthetic fixture draft."
        )
        if let example = ScribeLaunchFixtures.reviewExample(id: result.requestID) {
            scribeState = example.state
            if ScribeLaunchFixtures.usesNotchPresentation {
                scribePanelWindowController.close()
                scribeNotchWindowController.update(.project(
                    state: example.state, literalTranscript: nil, failureMessage: nil
                ))
                scribeNotchWindowController.viewModel.updateSessionFactsReviewSource(example.facts)
                if let source = example.selection { scribeNotchWindowController.viewModel.installFixtureSelection(source) }
                updateScribeHUD(for: example.state)
                Task { @MainActor [weak self] in
                    try? await Task.sleep(for: .milliseconds(120))
                    self?.mainWindowController.window?.orderOut(nil)
                }
            } else {
                scribePanelWindowController.update(
                    state: example.state, failureMessage: nil, literalTranscript: nil
                )
                scribePanelWindowController.viewModel.updateSessionFactsReviewSource(example.facts)
                if let source = example.selection { scribePanelWindowController.viewModel.installFixtureSelection(source) }
            }
            return
        }
        if ScribeLaunchFixtures.usesNotchPresentation {
            presentScribeNotchLaunchFixture(fixture, result: result)
            return
        }
        let width = ScribeLaunchFixtures.panelWidth
        switch fixture {
        case .directReady:
            scribeState = .idle
            scribePanelWindowController.presentFixture(
                state: .idle,
                fixtureIdentifier: "scribe-fixture-direct-ready",
                width: width
            )
        case .listening:
            scribeState = .listening(requestID: result.requestID)
            scribePanelWindowController.presentFixture(
                state: scribeState,
                targetDisplayName: "Slack",
                fixtureIdentifier: "scribe-fixture-listening",
                width: width
            )
        case .transcribing:
            scribeState = .transcribing(requestID: result.requestID)
            scribePanelWindowController.presentFixture(
                state: scribeState,
                fixtureIdentifier: "scribe-fixture-transcribing",
                width: width
            )
        case .generating:
            scribeState = .generating(requestID: result.requestID)
            scribePanelWindowController.presentFixture(
                state: scribeState,
                fixtureIdentifier: "scribe-fixture-generating",
                width: width
            )
        case .generatingSlow:
            scribeState = .generatingSlow(requestID: result.requestID)
            scribePanelWindowController.presentFixture(
                state: scribeState,
                fixtureIdentifier: "scribe-fixture-generating-slow",
                width: width
            )
        case .slackReview:
            scribeState = .reviewing(result)
            scribePanelWindowController.presentFixture(
                state: .reviewing(result),
                literalTranscript: "Synthetic spoken request",
                environmentCue: "Slack · Neutral",
                targetDisplayName: "Slack",
                exactLiterals: [ScribeExactLiteral(
                    id: 1,
                    value: "parseID",
                    source: .explicitGrammar
                )],
                canRetryGeneration: true,
                fixtureIdentifier: "scribe-fixture-slack-review",
                width: width
            )
        case .claudeReview:
            scribeState = .reviewing(result)
            scribePanelWindowController.presentFixture(
                state: .reviewing(result),
                environmentCue: "Claude · Coding",
                targetDisplayName: "Claude",
                exactLiterals: [ScribeExactLiteral(
                    id: 1,
                    value: "parseID",
                    source: .explicitGrammar
                )],
                canRetryGeneration: true,
                fixtureIdentifier: "scribe-fixture-claude-review",
                width: width
            )
        case .insertionRecovery:
            scribeState = .insertionRecovery(result)
            scribePanelWindowController.presentFixture(
                state: .insertionRecovery(result),
                failureMessage: "Return to the original app and insertion point. Your draft is still here.",
                literalTranscript: "Synthetic spoken request",
                environmentCue: "Claude · Coding",
                targetDisplayName: "Claude",
                exactLiterals: [ScribeExactLiteral(
                    id: 1,
                    value: "parseID",
                    source: .explicitGrammar
                )],
                canRetryGeneration: true,
                fixtureIdentifier: "scribe-fixture-insertion-recovery",
                width: width
            )
        case .literalFailure:
            scribeState = .failed(requestID: result.requestID, error: .invalidResult)
            scribePanelWindowController.presentFixture(
                state: scribeState,
                failureMessage: "Cadence could not resolve the exact literal `parseID`.",
                literalTranscript: "Update parse I D",
                exactLiterals: [ScribeExactLiteral(
                    id: 1,
                    value: "parseID",
                    source: .explicitGrammar
                )],
                fixtureIdentifier: "scribe-fixture-literal-failure",
                width: width
            )
        case .retryableFailure:
            scribeState = .failed(requestID: result.requestID, error: .offline)
            scribePanelWindowController.presentFixture(
                state: scribeState,
                failureMessage: "The provider is temporarily offline.",
                literalTranscript: "Synthetic spoken request",
                canRetryGeneration: true,
                fixtureIdentifier: "scribe-fixture-retryable-failure",
                width: width
            )
        case .nonRetryableFailure:
            scribeState = .failed(requestID: result.requestID, error: .invalidResult)
            scribePanelWindowController.presentFixture(
                state: scribeState,
                failureMessage: "This request cannot be retried safely.",
                literalTranscript: "Synthetic spoken request",
                canRetryGeneration: false,
                fixtureIdentifier: "scribe-fixture-nonretryable-failure",
                width: width
            )
        case .success:
            scribeState = .succeeded(requestID: result.requestID)
            scribePanelWindowController.presentFixture(
                state: scribeState,
                fixtureIdentifier: "scribe-fixture-success",
                width: width
            )
        case .controlSemantics, .factsReview:
            scribeState = .idle
            scribePanelWindowController.presentFixture(
                state: .idle,
                fixtureIdentifier: "scribe-fixture-" + fixture.rawValue,
                width: width
            )
        case .history:
            // Fixture edits must never replace the real archive.
            historyArchive = TranscriptHistoryArchive(items: ScribeLaunchFixtures.transcriptHistory, unreadable: true)
        case .setup, .settings:
            break
        }
    }

    private func presentScribeNotchLaunchFixture(
        _ fixture: ScribeLaunchFixture,
        result: ScribeResult
    ) {
        let literal = "Update parse I D after reviewing this synthetic fixture draft."
        let presentation: ScribeNotchPresentation

        switch fixture {
        case .listening:
            scribeState = .listening(requestID: result.requestID)
            presentation = .project(
                state: scribeState,
                literalTranscript: nil,
                failureMessage: nil
            )
        case .transcribing:
            scribeState = .transcribing(requestID: result.requestID)
            presentation = .project(
                state: scribeState,
                literalTranscript: nil,
                failureMessage: nil
            )
        case .generating, .generatingSlow:
            scribeState = fixture == .generating
                ? .generating(requestID: result.requestID)
                : .generatingSlow(requestID: result.requestID)
            presentation = .project(
                state: scribeState,
                literalTranscript: literal,
                failureMessage: nil
            )
        case .slackReview, .claudeReview, .insertionRecovery:
            scribeState = fixture == .insertionRecovery
                ? .insertionRecovery(result)
                : .reviewing(result)
            presentation = .project(
                state: scribeState,
                literalTranscript: literal,
                failureMessage: nil
            )
        case .literalFailure, .retryableFailure, .nonRetryableFailure:
            scribeState = .failed(requestID: result.requestID, error: .invalidResult)
            presentation = .project(
                state: scribeState,
                literalTranscript: literal,
                failureMessage: "Compose could not finish this draft. Your spoken words are still available."
            )
        case .directReady, .success, .controlSemantics, .factsReview, .setup, .settings, .history:
            return
        }

        scribePanelWindowController.close()
        scribeNotchWindowController.update(presentation)
        updateScribeHUD(for: scribeState)
        Task { @MainActor [weak self] in
            try? await Task.sleep(for: .milliseconds(120))
            self?.mainWindowController.window?.orderOut(nil)
        }
    }
    #endif

    private func releaseMeetingVoiceSessionLease() {
        guard let meetingVoiceSessionLease else { return }
        voiceSessionArbiter.release(meetingVoiceSessionLease)
        self.meetingVoiceSessionLease = nil
    }

    var originalDictationID: UUID? {
        guard let id = transcriptHistory.first?.id, originalWords(for: id) != nil else { return nil }
        return id
    }

    func originalWords(for id: UUID) -> String? {
        guard transcriptHistory.first?.id == id else { return nil }
        return dictationOriginal?.read(for: id)
    }

    func prepareDictationComparison(for id: UUID) {
        guard let item = transcriptHistory.first, item.id == id else { return }
        dictationOriginal?.prepareComparison(for: item)
    }

    func dictationComparison(for id: UUID) -> ScribeDraftComparison? {
        guard let item = transcriptHistory.first, item.id == id else { return nil }
        return dictationOriginal?.comparison(for: item)
    }

    func copySpellingPreview(_ preview: HistorySpellingPreview) -> Bool {
        guard !preview.selected.isEmpty, historyArchive.containsCurrent(preview.item) else { return false }
        return TranscriptCopyCommit.copyCurrent(preview.text, authorized: { [self] in
            historyArchive.containsCurrent(preview.item)
        })
    }

    func copyRestoredDictation(for id: UUID, selection: Set<Int>) -> Bool {
        guard let item = transcriptHistory.first, item.id == id,
              let words = dictationOriginal?.restoredText(for: item, selection: selection) else { return false }
        return TranscriptCopyCommit.copyCurrent(words, authorized: { [self] in
            historyArchive.containsCurrent(item) &&
                dictationOriginal?.restoredText(for: item, selection: selection)?.utf8.elementsEqual(words.utf8) == true
        })
    }

    func copyOriginalWords(for id: UUID) -> Bool {
        guard let words = originalWords(for: id) else { return false }
        return TranscriptCopyCommit.copyCurrent(words, authorized: { [self] in
            originalWords(for: id)?.utf8.elementsEqual(words.utf8) == true
        })
    }

    func forgetOriginalWords(for id: UUID) {
        guard dictationOriginal?.itemID == id else { return }
        originalExpiry?.cancel()
        originalExpiry = nil
        dictationOriginal = nil
    }

    private func replaceOriginalWords(with original: DictationOriginal?) {
        originalExpiry?.cancel()
        originalExpiry = nil
        dictationOriginal = original
        guard let original else { return }
        let id = original.itemID
        let deadline = original.deadline
        originalExpiry = Task { [weak self] in
            do { try await ContinuousClock().sleep(until: deadline) } catch { return }
            self?.forgetOriginalWords(for: id)
        }
    }

    private func appendTranscriptToHistory(
        _ transcript: String, sessionID: String?, recognized: String?, notice: DictationDeliveryNotice?
    ) {
        let cleaned = transcript.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !cleaned.isEmpty else { return }
        let permit = dictationPermit?.session == sessionID ? dictationPermit?.permit : nil
        guard shouldArchive(cleaned, permit: permit, dictationSession: sessionID, notice: notice) else { return }
        let wordCount = Self.wordCount(in: cleaned)
        var item = TranscriptHistoryItem(text: cleaned, analyticsSessionID: sessionID)
        item.deliveryNotice = notice
        analytics.track(
            "transcript_created",
            properties: [
                "sessionID": .string(sessionID ?? "unknown"),
                "charactersBucket": .string(Self.countBucket(cleaned.count)),
                "characterCount": .int(cleaned.count),
                "wordsBucket": .string(Self.countBucket(wordCount)),
                "wordCount": .int(wordCount)
            ]
        )
        trackFirstSuccessfulDictationIfNeeded(item: item, wordCount: wordCount)
        historyArchive.prepend(item)
        replaceOriginalWords(with: DictationOriginal(recognized: recognized, item: item))
        lastTrackedCorrectionTranscriptID = nil
        lastTrackedCorrectionSessionID = nil
        persistTranscriptHistory(changed: item.id)
        refreshHUDCanCopyLast()
    }

    private func appendComposeDraftToHistory(
        _ draft: ComposeHistoryDraft, delivery: ScribeCoordinator.DeliveryEvidence? = nil
    ) {
        guard var item = TranscriptHistoryPolicy.historyItem(
            for: draft,
            existing: transcriptHistory
        ) else { return }
        // A posted event is weaker evidence than observed cursor progress.
        // Do not retain target content or imply that the editor was read.
        // An uncertain recovery already carries the only supported unsent
        // boundary. Preserve it even if its draft is subsequently copied.
        if item.deliveryNotice == nil, let delivery {
            item.deliveryNotice = delivery == .eventsPosted ? .eventsPosted : .cursorAdvanced
        }
        guard !historyArchive.wasRemoved(item.id),
              shouldArchive(item.text, permit: draft.historyPermit, sourceID: item.id,
                            notice: item.deliveryNotice, stoppedAfterUTF16: item.stoppedAfterUTF16) else { return }
        historyArchive.upsert(item)
        if transcriptHistory.first?.id != dictationOriginal?.itemID { replaceOriginalWords(with: nil) }
        persistTranscriptHistory(changed: item.id)
        refreshHUDCanCopyLast()
    }

    private static let meetingSaveFailure = "The meeting note could not be saved. Keep Cadence open and copy any unsaved edits."

    func retryUnsavedMeetingNotes() {
        // Save current edits, never a snapshot captured by a failed operation.
        for note in meetingNotes where unsavedMeetingNoteIDs.contains(note.id) {
            persistMeetingNote(note)
        }
    }

    @discardableResult
    private func persistMeetingNote(_ note: MeetingNote) -> Bool {
        do {
            try meetingStore.save(note)
            unsavedMeetingNoteIDs.remove(note.id)
            if lastError == Self.meetingSaveFailure { lastError = nil }
            return true
        } catch {
            lastError = Self.meetingSaveFailure
            // Never retry a proposed recording ledger or a failed new note.
            if meetingNotes.contains(where: { $0 == note }) {
                unsavedMeetingNoteIDs.insert(note.id)
            }
            return false
        }
    }

    private func updateMeetingTranscriptState(
        noteID: UUID,
        state: MeetingTranscriptState,
        message: String?
    ) {
        guard let index = meetingNotes.firstIndex(where: { $0.id == noteID }) else { return }
        meetingNotes[index].transcriptState = state
        meetingNotes[index].transcriptStatusMessage = message
        meetingNotes[index].updatedAt = Date()
        let updatedNote = meetingNotes[index]
        meetingNotes.remove(at: index)
        meetingNotes.insert(updatedNote, at: 0)
        persistMeetingNote(updatedNote)
    }

    private func appendMeetingAudioRecording(_ recording: MeetingAudioRecordingMetadata, noteID: UUID) {
        guard let index = meetingNotes.firstIndex(where: { $0.id == noteID }) else { return }
        var recordings = meetingNotes[index].effectiveAudioRecordings
        if let existingIndex = recordings.firstIndex(where: { $0.id == recording.id }) {
            recordings[existingIndex] = recording
        } else {
            recordings.append(recording)
        }
        meetingNotes[index].audioRecordings = recordings
        meetingNotes[index].updatedAt = Date()
        let updatedNote = meetingNotes[index]
        meetingNotes.remove(at: index)
        meetingNotes.insert(updatedNote, at: 0)
        persistMeetingNote(updatedNote)
    }

    private func removeEmptyMeetingRecordingLedger(recordingID: UUID, noteID: UUID) {
        guard let index = meetingNotes.firstIndex(where: { $0.id == noteID }) else { return }
        meetingNotes[index].audioRecordings?.removeAll { $0.id == recordingID }
        let currentRecordingSegments = meetingNotes[index].transcriptSegments.filter { $0.recordingID == recordingID }
        if currentRecordingSegments.isEmpty {
            if meetingNotes[index].transcriptSegments.isEmpty {
                meetingNotes[index].transcriptState = .empty
            } else if meetingNotes[index].transcriptSegments.allSatisfy({ $0.effectiveOrigin == .final }) {
                meetingNotes[index].transcriptState = .final
            } else {
                meetingNotes[index].transcriptState = .liveDraft
            }
        } else {
            meetingNotes[index].transcriptState = .liveDraft
        }
        meetingNotes[index].transcriptStatusMessage = "Recording could not start, and no audio was captured."
        meetingNotes[index].updatedAt = Date()
        let updatedNote = meetingNotes[index]
        meetingNotes.remove(at: index)
        meetingNotes.insert(updatedNote, at: 0)
        persistMeetingNote(updatedNote)
    }

    private func setMeetingRecordingState(
        _ state: MeetingRecordingState,
        recordingID: UUID,
        noteID: UUID
    ) {
        guard let index = meetingNotes.firstIndex(where: { $0.id == noteID }) else { return }
        var recordings = meetingNotes[index].effectiveAudioRecordings
        guard let recordingIndex = recordings.firstIndex(where: { $0.id == recordingID }) else { return }
        guard recordings[recordingIndex].state != state else { return }
        recordings[recordingIndex].state = state
        meetingNotes[index].audioRecordings = recordings
        meetingNotes[index].updatedAt = Date()
        let updatedNote = meetingNotes[index]
        meetingNotes.remove(at: index)
        meetingNotes.insert(updatedNote, at: 0)
        persistMeetingNote(updatedNote)
    }

    private func runFinalTranscriptionPass(
        noteID: UUID,
        recording: MeetingAudioRecordingMetadata,
        reusing drainedEngine: WhisperKitTranscriptionEngine? = nil
    ) async {
        func stillOwnsRecording() -> Bool {
            guard let note = meetingNotes.first(where: { $0.id == noteID }) else { return false }
            let matches = note.effectiveAudioRecordings.filter { $0.id == recording.id }
            guard matches.count == 1, let current = matches.first else { return false }
            var expected = recording
            expected.state = .finalizing
            return current == expected
        }
        // The caller has already reserved this recording. Never reacquire
        // ownership here after a queued retry or an asynchronous live drain.
        guard stillOwnsRecording() else { return }
        do {
            try Task.checkCancellation()
            guard recording.hasAudioWriteGap != true else { throw MeetingAudioStoreError.incompleteRecording }
            if let descriptor = MeetingAudioStore.parseRecordingFileName(recording.fileName),
               descriptor.noteID != noteID || descriptor.recordingID != recording.id {
                throw MeetingAudioStoreError.unsupportedAudioFormat
            }
            let finalSegments = try await meetingFinalTranscriptionService.transcribe(
                recording: recording,
                configuration: Self.meetingCaptureTranscriptionConfiguration(from: transcriptionConfiguration),
                reusing: drainedEngine
            )
            try Task.checkCancellation()
            guard stillOwnsRecording() else { return }
            guard applyFinalTranscriptSegments(finalSegments, noteID: noteID, recordingID: recording.id) else {
                throw WhisperEngineError.noTranscript
            }
            generateSummary(for: noteID, preserveSelection: true)
            analytics.track("meeting_final_transcription_completed")
        } catch {
            guard stillOwnsRecording() else { return }
            setMeetingRecordingState(.finalizationFailed, recordingID: recording.id, noteID: noteID)
            updateMeetingTranscriptState(
                noteID: noteID,
                state: .finalizationFailed,
                message: error.localizedDescription
            )
            lastError = error.localizedDescription
            analytics.track("meeting_final_transcription_failed")
        }
    }

    private func applyFinalTranscriptSegments(
        _ segments: [TranscriptSegment],
        noteID: UUID,
        recordingID: UUID
    ) -> Bool {
        guard let index = meetingNotes.firstIndex(where: { $0.id == noteID }),
              meetingNotes[index].effectiveAudioRecordings.contains(where: { $0.id == recordingID }),
              meetingNotes[index].applyFinalSegments(segments, forRecording: recordingID) else { return false }
        if var recordings = meetingNotes[index].audioRecordings,
           let recordingIndex = recordings.firstIndex(where: { $0.id == recordingID }) {
            recordings[recordingIndex].state = .final
            recordings[recordingIndex].keptLiveDraft = nil
            meetingNotes[index].audioRecordings = recordings
        }
        if meetingNotes[index].usesDefaultTitle, let suggestedTitle = meetingNotes[index].suggestedTitle {
            meetingNotes[index].title = suggestedTitle
        }
        let updatedNote = meetingNotes[index]
        meetingNotes.remove(at: index)
        meetingNotes.insert(updatedNote, at: 0)
        persistMeetingNote(updatedNote)
        return true
    }

    private func makeMeetingCaptureChunkHandler(
        noteID: UUID,
        recorder: MeetingAudioRecorder,
        recordingID: UUID,
        queue: MeetingCaptureChunkQueue
    ) -> @Sendable (AudioChunk, Double) -> Void {
        { [weak self, recorder, queue] chunk, level in
            let admission = queue.enqueue(sampleCount: chunk.samples.count, onOverflow: { [recorder] in
                await recorder.markWriteInterrupted()
            }) { [weak self, recorder, weak queue] in
                guard let queue else { return }
                do {
                    _ = try await queue.writeAndOffer(chunk, level: level, recorder: recorder)
                } catch {
                    await self?.handleMeetingAudioRecordingError(error, noteID: noteID, recordingID: recordingID)
                }
            }
            // Stop capture without waiting for stalled file I/O. Only the
            // first rejected chunk owns this notification.
            if case .overflow = admission {
                Task { @MainActor [weak self] in
                    self?.handleMeetingAudioRecordingError(
                        MeetingAudioStoreError.incompleteRecording, noteID: noteID, recordingID: recordingID
                    )
                }
            }
        }
    }

    // Audio arrives much more often than the meter needs to redraw. A
    // blocked main actor must not delay the next durable file write.
    private func startMeetingMeter(queue: MeetingCaptureChunkQueue, noteID: UUID, recordingID: UUID) {
        meetingMeterTask?.cancel()
        meetingMeterTask = Task { @MainActor [weak self, weak queue] in
            while !Task.isCancelled {
                do { try await Task.sleep(for: .milliseconds(67)) } catch { return }
                guard let self, let queue, self.activeMeetingCaptureChunkQueue === queue,
                      self.activeMeetingCaptureNoteID == noteID, self.activeMeetingRecordingID == recordingID else { return }
                self.publishMeetingProgress(queue: queue, noteID: noteID)
            }
        }
    }

    private func publishMeetingProgress(queue: MeetingCaptureChunkQueue, noteID: UUID) {
        guard let progress = queue.takeProgress() else { return }
        if progress.overflow {
            updateMeetingTranscriptState(noteID: noteID, state: .liveDraft,
                message: "Live transcription fell behind. Recording continues. The final pass will use the saved audio.")
        }
        if systemAudioCaptureState == .capturing {
            let level = max(systemAudioCaptureLevel * 0.72, progress.peak)
            if systemAudioCaptureLevel != level { systemAudioCaptureLevel = level }
        }
        systemAudioCapturedFrameCount = progress.writtenFrames
    }

    private func finishMeetingMeter(queue: MeetingCaptureChunkQueue) {
        guard activeMeetingCaptureChunkQueue === queue else { return }
        meetingMeterTask?.cancel()
        meetingMeterTask = nil
        if let noteID = activeMeetingCaptureNoteID { publishMeetingProgress(queue: queue, noteID: noteID) }
        if systemAudioCaptureLevel != 0 { systemAudioCaptureLevel = 0 }
    }

    private func appendMeetingTranscriptSegments(
        _ segments: [TranscriptSegment],
        noteID: UUID,
        source: MeetingCaptureSource,
        origin: TranscriptSegmentOrigin,
        recordingID: UUID?
    ) {
        guard !segments.isEmpty, !Task.isCancelled,
              let recordingID, let note = meetingNotes.first(where: { $0.id == noteID }),
              let current = note.effectiveAudioRecordings.first(where: { $0.id == recordingID }),
              current.effectiveState != .final else { return }
        for segment in segments {
            appendTranscriptSegment(
                labeledMeetingSegment(segment, source: source)
                    .attributed(origin: origin, recordingID: recordingID),
                noteID: noteID
            )
        }
    }

    private func handleMeetingAudioRecordingError(_ error: Error, noteID: UUID, recordingID: UUID) {
        guard activeMeetingCaptureNoteID == noteID, activeMeetingRecordingID == recordingID else { return }
        stopMeetingCapture()
        updateMeetingTranscriptState(
            noteID: noteID,
            state: .finalizationFailed,
            message: "Recording was interrupted. Check the saved audio and live draft before using them."
        )
        lastError = "Recording stopped because Cadence could not capture continuous audio."
    }

    private func handleMeetingTranscriptionError(_ error: Error) {
        guard !Self.isBenignMeetingTranscriptionError(error) else { return }
        // A decoder error does not stop the recorder. Keep Stop reachable.
        lastError = "Live transcription was interrupted. Check the saved audio after recording."
    }

    private func finalizeMeetingTranscription(
        for noteID: UUID?, liveWorker: Task<Void, Never>?,
        source: MeetingCaptureSource,
        service: MeetingRollingTranscriptionService,
        recordingID: UUID?,
        origin: TranscriptSegmentOrigin
    ) async -> Bool {
        switch await MeetingTranscriptionFinalizer.finish(
            service: service,
            timeout: MeetingTranscriptionTuning.finalizationTimeout, liveWorker: liveWorker
        ) {
        case .completed(let segments):
            guard let noteID, let recordingID else { return false }
            appendMeetingTranscriptSegments(segments, noteID: noteID, source: source,
                                            origin: origin, recordingID: recordingID)
            return true
        case .failed(let message):
            lastError = message
            reportMeetingTranscriptionProblem(message, noteID: noteID, recordingID: recordingID)
            return false
        case .timedOut:
            let message = "Meeting transcription took too long, so Cadence reset recording. Any completed transcript segments were kept."
            lastError = message
            reportMeetingTranscriptionProblem(message, noteID: noteID, recordingID: recordingID)
            if meetingTranscriptionService === service {
                meetingTranscriptionService = Self.makeMeetingTranscriptionService()
            }
            Task {
                await service.cancel()
            }
            analytics.track("meeting_transcription_timed_out")
            return false
        }
    }

    private func reportMeetingTranscriptionProblem(_ message: String, noteID: UUID?, recordingID: UUID?) {
        // A decoder error is status, never speech. Keep it out of summaries,
        // exports and cited passages, and leave the user's selection alone.
        guard let noteID, let recordingID,
              let note = meetingNotes.first(where: { $0.id == noteID }),
              let current = note.effectiveAudioRecordings.first(where: { $0.id == recordingID }),
              current.effectiveState == .finalizing else { return }
        updateMeetingTranscriptState(noteID: noteID, state: .finalizing, message: message)
    }

    private func labeledMeetingSegment(_ segment: TranscriptSegment) -> TranscriptSegment {
        labeledMeetingSegment(segment, source: meetingCaptureSource)
    }

    private func labeledMeetingSegment(_ segment: TranscriptSegment, source: MeetingCaptureSource) -> TranscriptSegment {
        segment.labeled(speaker: transcriptSpeaker(for: source), captureSource: source)
    }

    private func transcriptSpeaker(for source: MeetingCaptureSource) -> TranscriptSpeaker {
        switch source {
        case .systemAudio:
            return .systemAudio
        case .microphone:
            return .user
        case .microphoneAndSystemAudio:
            return .mixedAudio
        }
    }

    private func meetingCapturePhase(for state: SystemAudioCaptureState) -> MeetingCapturePhase? {
        switch state {
        case .starting:
            return .starting
        case .capturing:
            return .recording
        case .stopping:
            return .finalizing
        case .idle, .failed:
            return nil
        }
    }

    private func appendTranscriptSegment(_ segment: TranscriptSegment, noteID explicitNoteID: UUID? = nil) {
        guard let noteID = explicitNoteID ?? activeMeetingCaptureNoteID ?? selectedMeetingNoteID,
              let index = meetingNotes.firstIndex(where: { $0.id == noteID }) else {
            return
        }

        if let lastSegmentIndex = meetingNotes[index].transcriptSegments.indices.last,
           meetingNotes[index].transcriptSegments[lastSegmentIndex].canExtend(with: segment) {
            meetingNotes[index].transcriptSegments[lastSegmentIndex].endTime = max(
                meetingNotes[index].transcriptSegments[lastSegmentIndex].endTime,
                segment.endTime
            )
        } else {
            meetingNotes[index].transcriptSegments.append(segment)
        }
        if meetingNotes[index].usesDefaultTitle, let suggestedTitle = meetingNotes[index].suggestedTitle {
            meetingNotes[index].title = suggestedTitle
        }
        meetingNotes[index].updatedAt = Date()
        let updatedNote = meetingNotes[index]
        meetingNotes.remove(at: index)
        meetingNotes.insert(updatedNote, at: 0)
        if explicitNoteID == nil {
            selectedMeetingNoteID = updatedNote.id
        }
        persistMeetingNote(updatedNote)
    }

    private func generateSummary(for noteID: UUID, preserveSelection: Bool = false) {
        guard let index = meetingNotes.firstIndex(where: { $0.id == noteID }) else { return }
        meetingNotes[index].summary = meetingSummaryService.generateSummary(for: meetingNotes[index])
        meetingNotes[index].updatedAt = Date()
        let updatedNote = meetingNotes[index]
        meetingNotes.remove(at: index)
        meetingNotes.insert(updatedNote, at: 0)
        if !preserveSelection {
            selectedMeetingNoteID = updatedNote.id
        }
        persistMeetingNote(updatedNote)
        analytics.track("meeting_summary_generated")
    }

    private func stopActiveMeetingCaptureServices() async -> AudioCaptureSessionMetrics {
        var metrics = [AudioCaptureSessionMetrics]()

        if meetingMicrophoneCaptureActive {
            metrics.append(meetingMicrophoneCaptureService.stopCapture())
            meetingMicrophoneCaptureActive = false
        }

        if meetingSystemAudioCaptureActive {
            meetingSystemAudioCaptureActive = false
            metrics.append(await systemAudioCaptureService.stopCapture())
        }

        guard !metrics.isEmpty else {
            return AudioCaptureSessionMetrics(
                duration: 0,
                frameCount: systemAudioCapturedFrameCount,
                sampleRate: 16_000,
                speechDetected: systemAudioCapturedFrameCount > 0,
                speechFrameCount: systemAudioCapturedFrameCount,
                peakLevel: systemAudioCaptureLevel
            )
        }

        return AudioCaptureSessionMetrics(
            duration: metrics.map(\.duration).max() ?? 0,
            frameCount: metrics.map(\.frameCount).reduce(0, +),
            sampleRate: 16_000,
            speechDetected: metrics.contains { $0.speechDetected },
            speechFrameCount: metrics.map(\.speechFrameCount).reduce(0, +),
            peakLevel: metrics.map(\.peakLevel).max() ?? 0
        )
    }

    private func stopActiveMeetingCaptureServicesWithTimeout() async -> AudioCaptureSessionMetrics {
        let owner = activeMeetingRecordingID
        let result = await withCheckedContinuation { continuation in
            let gate = MeetingAudioStopGate()

            Task { @MainActor [weak self] in
                guard let self, let owner, self.activeMeetingRecordingID == owner else {
                    gate.resume(continuation, with: .timedOut)
                    return
                }
                let metrics = await self.stopActiveMeetingCaptureServices()
                gate.resume(continuation, with: .completed(metrics))
            }

            Task {
                try? await Task.sleep(for: MeetingTranscriptionTuning.audioStopTimeout)
                gate.resume(continuation, with: .timedOut)
            }
        }

        switch result {
        case .completed(let metrics):
            return metrics
        case .timedOut:
            guard activeMeetingRecordingID == owner else { return fallbackMeetingCaptureMetrics() }
            meetingMicrophoneCaptureActive = false
            meetingSystemAudioCaptureActive = false
            analytics.track("meeting_capture_stop_timed_out")
            return fallbackMeetingCaptureMetrics()
        }
    }

    private func fallbackMeetingCaptureMetrics() -> AudioCaptureSessionMetrics {
        AudioCaptureSessionMetrics(
            duration: activeMeetingCaptureStartedAt.map { Date().timeIntervalSince($0) } ?? 0,
            frameCount: systemAudioCapturedFrameCount,
            sampleRate: 16_000,
            speechDetected: systemAudioCapturedFrameCount > 0,
            speechFrameCount: systemAudioCapturedFrameCount,
            peakLevel: systemAudioCaptureLevel
        )
    }

    private func clearTransientCaptureErrorIfNeeded() {
        guard let lastError, Self.isTransientCaptureError(lastError) else { return }
        self.lastError = nil
    }

    private func sanitizedHotkeyBindings() -> [HotkeyBinding] {
        var sanitized = currentHotkeyBindings
        var acceptedShortcuts: [HotkeyConfiguration] = []
        for index in sanitized.indices where sanitized[index].isEnabled {
            if acceptedShortcuts.contains(where: { $0.conflicts(with: sanitized[index].shortcut) }) {
                sanitized[index].isEnabled = false
            } else {
                acceptedShortcuts.append(sanitized[index].shortcut)
            }
        }
        return sanitized
    }

    private func updateTranscriptionConfiguration(_ mutate: (inout TranscriptionConfiguration) -> Void) {
        let previous = transcriptionConfiguration
        var next = previous
        mutate(&next)
        guard next != previous || !next.vocabularyText.utf8.elementsEqual(previous.vocabularyText.utf8) else { return }

        let shouldPrewarm = next.model != transcriptionConfiguration.model
        if shouldPrewarm {
            backendDescription = "Loading transcription backend"
            if lastError == SpeechModelSetupError(model: previous.model).localizedDescription { lastError = nil }
        }
        coordinator.updateReturnCommand(next)
        transcriptionConfiguration = next
        scribeCoordinator.updateLocalTextConfiguration(next)
        Self.persist(configuration: next, replacing: previous, defaults: defaults)

        transcriptionConfigurationTask?.cancel()
        transcriptionConfigurationTask = Task { @MainActor [weak self] in
            await self?.applyTranscriptionConfiguration(prewarm: shouldPrewarm)
        }
    }

    private func applyTranscriptionConfiguration(prewarm: Bool) async {
        guard !Task.isCancelled else { return }
        let requested = transcriptionConfiguration
        do {
            let summary = try await coordinator.updateTranscriptionConfiguration(requested)
            guard !Task.isCancelled, requested == transcriptionConfiguration else { return }
            backendDescription = summary
            if prewarm {
                await warmBackend()
            }
        } catch {
            guard !Task.isCancelled, requested == transcriptionConfiguration,
                  !Self.isBenignModelLoadCancellation(error) else {
                preferencesLogger.info("Ignored canceled transcription configuration apply")
                return
            }
            lastError = error.localizedDescription
            backendDescription = "Transcription backend unavailable"
        }
    }

    private func handleObservedKeyEvent(_ event: ObservedKeyEvent) {
        guard historyRetention.usesArchive, event.isDeleteOrUndo else { return }
        guard let latestTranscript = transcriptHistory.first else { return }
        guard latestTranscript.id != lastTrackedCorrectionTranscriptID else { return }
        guard latestTranscript.analyticsSessionID != lastTrackedCorrectionSessionID else { return }

        let secondsSinceTranscript = Date().timeIntervalSince(latestTranscript.createdAt)
        guard secondsSinceTranscript <= AnalyticsTuning.followUpWindow else { return }

        lastTrackedCorrectionTranscriptID = latestTranscript.id
        lastTrackedCorrectionSessionID = latestTranscript.analyticsSessionID
        let wordCount = Self.wordCount(in: latestTranscript.text)
        analytics.track(
            "backspace_or_replace_soon_after_insert",
            properties: [
                "sessionID": .string(latestTranscript.analyticsSessionID ?? "history-only"),
                "signal": .string(event.keyCode == 6 ? "undo" : "delete"),
                "secondsSinceTranscript": .double(Self.analyticsSeconds(secondsSinceTranscript)),
                "characterCount": .int(latestTranscript.text.count),
                "wordCount": .int(wordCount)
            ]
        )
    }

    private func trackFirstSuccessfulDictationIfNeeded(item: TranscriptHistoryItem, wordCount: Int) {
        guard !defaults.bool(forKey: PreferenceKey.firstSuccessfulDictationTracked) else { return }
        defaults.set(true, forKey: PreferenceKey.firstSuccessfulDictationTracked)
        analytics.track(
            "first_successful_dictation",
            properties: [
                "sessionID": .string(item.analyticsSessionID ?? "unknown"),
                "characterCount": .int(item.text.count),
                "wordCount": .int(wordCount)
            ]
        )
    }

    private func backendAnalyticsProperties() -> [String: AnalyticsValue] {
        [
            "backend": .string("whisperkit"),
            "model": .string(transcriptionConfiguration.model.rawValue),
            "decoding": .string(transcriptionConfiguration.decodingMode.rawValue),
            "preset": .string(transcriptionConfiguration.decodingMode.qualityEventValue)
        ]
    }

    private static func isBenignModelLoadCancellation(_ error: Error) -> Bool {
        if error is CancellationError {
            return true
        }

        let nsError = error as NSError
        if nsError.domain == NSURLErrorDomain && nsError.code == NSURLErrorCancelled {
            return true
        }

        let message = [
            nsError.localizedDescription,
            String(describing: error),
            nsError.userInfo.description
        ]
        .joined(separator: " ")
        .lowercased()

        return message.contains("nsurlerrordomain") &&
            message.contains("code=-999") &&
            message.contains("cancel")
    }

    private static func meetingQuarantineMessage(count: Int) -> String {
        if count == 1 {
            return "Cadence found one unreadable meeting note and moved it to Quarantine."
        }
        return "Cadence found \(count) unreadable meeting notes and moved them to Quarantine."
    }

    private static func loadMeetingCaptureSource(defaults: UserDefaults) -> MeetingCaptureSource {
        if let rawValue = defaults.string(forKey: PreferenceKey.meetingCaptureSource),
           let source = MeetingCaptureSource(rawValue: rawValue) {
            return source
        }
        return .systemAudio
    }

    private static func loadAppearancePreference(defaults: UserDefaults) -> AppearancePreference {
        #if DEBUG
        if let requested = ScribeLaunchFixtures.appearance { return requested }
        #endif
        if let rawValue = defaults.string(forKey: PreferenceKey.appearancePreference),
           let preference = AppearancePreference(rawValue: rawValue) {
            return preference
        }
        return .system
    }

    private func applyAppearancePreference() {
        NSApp.appearance = appearancePreference.nsAppearance
    }

    private func reloadGoogleCalendarConfiguration() {
        retireCalendarRequests()
        clearCalendarPresentation()
        googleCalendarConfiguration = Self.makeGoogleCalendarConfiguration(
            clientID: googleOAuthClientID,
            clientSecret: googleOAuthClientSecret,
            redirectScheme: googleOAuthRedirectScheme
        )
        googleCalendarConnectionState = googleCalendarService.connectionState(configuration: googleCalendarConfiguration)
        if !googleCalendarConnectionState.isConnected {
            try? calendarEventCacheStore.delete()
            upcomingCalendarMeetings = []
            detectedCalendarMeeting = nil
        }
    }

    private static func loadGoogleOAuthClientID(defaults: UserDefaults) -> String {
        let environment = ProcessInfo.processInfo.environment
        return environment["GOOGLE_OAUTH_CLIENT_ID"]?.trimmingCharacters(in: .whitespacesAndNewlines).nilIfEmpty
            ?? bundledInfoString("CadenceGoogleOAuthClientID")
            ?? defaults.string(forKey: PreferenceKey.googleOAuthClientID)?.trimmingCharacters(in: .whitespacesAndNewlines).nilIfEmpty
            ?? ""
    }

    private static func loadGoogleOAuthClientSecret(defaults: UserDefaults) -> String {
        let environment = ProcessInfo.processInfo.environment
        return environment["GOOGLE_OAUTH_CLIENT_SECRET"]?.trimmingCharacters(in: .whitespacesAndNewlines).nilIfEmpty
            ?? bundledInfoString("CadenceGoogleOAuthClientSecret")
            ?? defaults.string(forKey: PreferenceKey.googleOAuthClientSecret)?.trimmingCharacters(in: .whitespacesAndNewlines).nilIfEmpty
            ?? ""
    }

    private static func loadGoogleOAuthRedirectScheme(defaults: UserDefaults) -> String {
        let environment = ProcessInfo.processInfo.environment
        return environment["GOOGLE_OAUTH_REDIRECT_SCHEME"]?.trimmingCharacters(in: .whitespacesAndNewlines).nilIfEmpty
            ?? bundledInfoString("CadenceGoogleOAuthRedirectScheme")
            ?? defaults.string(forKey: PreferenceKey.googleOAuthRedirectScheme)?.trimmingCharacters(in: .whitespacesAndNewlines).nilIfEmpty
            ?? defaultGoogleOAuthRedirectScheme()
    }

    private static func makeGoogleCalendarConfiguration(clientID: String, clientSecret: String, redirectScheme: String) -> GoogleCalendarOAuthConfiguration? {
        let trimmedClientID = clientID.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedClientID.isEmpty else {
            return nil
        }
        return GoogleCalendarOAuthConfiguration(
            clientID: trimmedClientID,
            clientSecret: clientSecret.trimmingCharacters(in: .whitespacesAndNewlines).nilIfEmpty,
            redirectScheme: redirectScheme.trimmingCharacters(in: .whitespacesAndNewlines).nilIfEmpty ?? defaultGoogleOAuthRedirectScheme()
        )
    }

    private static func defaultGoogleOAuthRedirectScheme() -> String {
        bundledInfoString("CadenceGoogleOAuthRedirectScheme")
            ?? Bundle.main.bundleIdentifier
            ?? "com.darshshah.Cadence"
    }

    private static func bundledInfoString(_ key: String) -> String? {
        guard let value = Bundle.main.object(forInfoDictionaryKey: key) as? String else {
            return nil
        }
        let trimmedValue = value.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedValue.isEmpty, !trimmedValue.hasPrefix("$(") else {
            return nil
        }
        return trimmedValue
    }

    private static func makeMeetingTranscriptionService() -> MeetingRollingTranscriptionService {
        #if DEBUG
        if ScribeLaunchFixtures.recordingJourneyID != nil, JourneyMeetingLoad.current == nil {
            return MeetingRollingTranscriptionService(
                engine: JourneySpeech(), windowDuration: MeetingTranscriptionTuning.rollingWindowDuration
            )
        }
        #endif
        return MeetingRollingTranscriptionService(
            engine: WhisperKitTranscriptionEngine(startup: .liveMeeting),
            windowDuration: MeetingTranscriptionTuning.rollingWindowDuration
        )
    }

    static func meetingCaptureTranscriptionConfiguration(from configuration: TranscriptionConfiguration) -> TranscriptionConfiguration {
        var meetingConfiguration = configuration
        meetingConfiguration.model = .baseEnglish
        meetingConfiguration.prepareLargeSpeechDuringPauses = false
        meetingConfiguration.decodingMode = .greedy
        meetingConfiguration.keepContext = false
        meetingConfiguration.currentVocabularyEnabled = false
        // A meeting is a source of speech, never an authorization to act in
        // the foreground editor. Do not carry the user's custom command.
        meetingConfiguration.pressEnterCommandEnabled = false
        meetingConfiguration.pressEnterCommandPhrase = DictationCommandPhrase.defaultValue
        meetingConfiguration.tapStopsOnNextKeyPress = false
        meetingConfiguration.trimSilence = true
        meetingConfiguration.normalizeAudio = true
        return meetingConfiguration
    }

    // Preserve unknown values written by a newer version and avoid rewriting
    // the full vocabulary when an unrelated switch changes.
    static func persist(configuration: TranscriptionConfiguration, replacing previous: TranscriptionConfiguration,
                        defaults: UserDefaults) {
        if configuration.model != previous.model {
            defaults.set(configuration.model.rawValue, forKey: PreferenceKey.whisperModel)
        }
        if configuration.decodingMode != previous.decodingMode {
            defaults.set(configuration.decodingMode.rawValue, forKey: PreferenceKey.decodingMode)
        }
        if configuration.fillerWordPolicy != previous.fillerWordPolicy {
            defaults.set(configuration.fillerWordPolicy.rawValue, forKey: PreferenceKey.fillerWordPolicy)
        }
        if configuration.keepContext != previous.keepContext {
            defaults.set(configuration.keepContext, forKey: PreferenceKey.keepContext)
        }
        if configuration.trimSilence != previous.trimSilence {
            defaults.set(configuration.trimSilence, forKey: PreferenceKey.trimSilence)
        }
        if configuration.normalizeAudio != previous.normalizeAudio {
            defaults.set(configuration.normalizeAudio, forKey: PreferenceKey.normalizeAudio)
        }
        if configuration.prepareLargeSpeechDuringPauses != previous.prepareLargeSpeechDuringPauses {
            defaults.set(configuration.prepareLargeSpeechDuringPauses, forKey: PreferenceKey.prepareLargeSpeechDuringPauses)
        }
        if configuration.livePreviewEnabled != previous.livePreviewEnabled {
            defaults.set(configuration.livePreviewEnabled, forKey: PreferenceKey.livePreviewEnabled)
        }
        if configuration.tapStopsOnNextKeyPress != previous.tapStopsOnNextKeyPress {
            defaults.set(configuration.tapStopsOnNextKeyPress, forKey: PreferenceKey.tapStopsOnNextKeyPress)
        }
        if configuration.appAwarePolishingEnabled != previous.appAwarePolishingEnabled {
            defaults.set(configuration.appAwarePolishingEnabled, forKey: PreferenceKey.appAwarePolishingEnabled)
        }
        if configuration.resolveSpokenCorrections != previous.resolveSpokenCorrections {
            defaults.set(configuration.resolveSpokenCorrections, forKey: PreferenceKey.resolveSpokenCorrections)
        }
        if configuration.pressEnterCommandEnabled != previous.pressEnterCommandEnabled {
            defaults.set(configuration.pressEnterCommandEnabled, forKey: PreferenceKey.pressEnterCommandEnabled)
        }
        if configuration.pressEnterCommandPhrase != previous.pressEnterCommandPhrase {
            defaults.set(configuration.pressEnterCommandPhrase, forKey: PreferenceKey.pressEnterCommandPhrase)
        }
        if configuration.currentVocabularyEnabled != previous.currentVocabularyEnabled {
            defaults.set(configuration.currentVocabularyEnabled, forKey: PreferenceKey.currentVocabularyEnabled)
        }
        if !configuration.vocabularyText.utf8.elementsEqual(previous.vocabularyText.utf8) {
            defaults.set(configuration.vocabularyText, forKey: PreferenceKey.vocabularyText)
        }
    }

    private func persist(binding: HotkeyBinding) {
        let keys = Self.preferenceKeys(for: binding.action)
        defaults.set(binding.isEnabled, forKey: keys.enabled)
        defaults.set(binding.shortcut.keyCode, forKey: keys.keyCode)
        defaults.set(binding.shortcut.carbonModifiers, forKey: keys.modifiers)
        defaults.set(binding.shortcut.keyDisplay, forKey: keys.keyDisplay)
        defaults.set(
            HotkeyConfiguration.encodedSidedModifierKeyCodes(binding.shortcut.sidedModifierKeyCodes),
            forKey: keys.sidedModifierKeyCodes
        )
    }

    var canRetryHistorySave: Bool {
        savesTranscriptHistory && !historyArchive.unreadable && !unsavedHistoryIDs.isEmpty
    }

    // No new recording or deletion should be required to retry a failed save.
    // Persist only the current archive under the original storage guard.
    func retryHistorySave(revision: UUID, unsaved: Set<UUID>) -> Bool {
        guard canRetryHistorySave, revision == transcriptHistoryRevision,
              unsaved == unsavedHistoryIDs else { return false }
        guard let data = historyArchive.data ?? (try? JSONEncoder().encode(historyArchive.items)) else {
            historyWriteWarning = "History could not be encoded. Export the entries you need before quitting."
            return false
        }
        return writeTranscriptHistory(data)
    }

    private func persistTranscriptHistory(changed id: UUID) {
        guard !historyArchive.unreadable else {
            unsavedHistoryIDs.insert(id)
            return
        }
        guard let data = historyArchive.data else {
            unsavedHistoryIDs.insert(id)
            historyWriteWarning = "History could not be encoded. Export the entries you need before quitting."
            return
        }
        if !writeTranscriptHistory(data) { unsavedHistoryIDs.insert(id) }
    }

    private func writeTranscriptHistory(_ data: Data) -> Bool {
        let key = PreferenceKey.transcriptHistory
        let result = TranscriptHistoryCommit.save(
            data, replacing: historyStorageBaseline,
            read: { defaults.object(forKey: key) },
            write: { defaults.set($0, forKey: key) }
        )
        switch result {
        case .saved:
            historyStorageBaseline = data
            if !unsavedHistoryIDs.isEmpty { unsavedHistoryIDs.removeAll() }
            if historyWriteWarning != nil { historyWriteWarning = nil }
            return true
        case .conflict:
            historyWriteWarning = "Saved history changed outside this session. Saving is paused to protect those changes. Export new entries before reopening Cadence."
        case .busy:
            historyWriteWarning = "Cadence couldn’t lock history for writing. Retry saving or export your unsaved entries before quitting."
        case .unconfirmed:
            historyWriteWarning = "Cadence couldn’t confirm the history update. Export new entries before quitting."
        }
        return false
    }

    static func loadConfiguration(defaults: UserDefaults) -> TranscriptionConfiguration {
        var configuration = TranscriptionConfiguration()

        if let rawValue = defaults.string(forKey: PreferenceKey.whisperModel),
           let model = WhisperModelOption(rawValue: rawValue) {
            configuration.model = model
        }

        if let rawValue = defaults.string(forKey: PreferenceKey.decodingMode),
           let decodingMode = WhisperDecodingMode(rawValue: rawValue) {
            configuration.decodingMode = decodingMode
        }

        if let rawValue = defaults.string(forKey: PreferenceKey.fillerWordPolicy),
           let fillerWordPolicy = FillerWordPolicy(rawValue: rawValue) {
            configuration.fillerWordPolicy = fillerWordPolicy
        }

        if defaults.object(forKey: PreferenceKey.keepContext) != nil {
            configuration.keepContext = defaults.bool(forKey: PreferenceKey.keepContext)
        }

        if defaults.object(forKey: PreferenceKey.trimSilence) != nil {
            configuration.trimSilence = defaults.bool(forKey: PreferenceKey.trimSilence)
        }

        if defaults.object(forKey: PreferenceKey.normalizeAudio) != nil {
            configuration.normalizeAudio = defaults.bool(forKey: PreferenceKey.normalizeAudio)
        }

        configuration.prepareLargeSpeechDuringPauses = defaults.bool(forKey: PreferenceKey.prepareLargeSpeechDuringPauses)
        if defaults.object(forKey: PreferenceKey.livePreviewEnabled) != nil {
            configuration.livePreviewEnabled = defaults.bool(forKey: PreferenceKey.livePreviewEnabled)
        }

        if defaults.object(forKey: PreferenceKey.tapStopsOnNextKeyPress) != nil {
            configuration.tapStopsOnNextKeyPress = defaults.bool(forKey: PreferenceKey.tapStopsOnNextKeyPress)
        }

        if defaults.object(forKey: PreferenceKey.appAwarePolishingEnabled) != nil {
            configuration.appAwarePolishingEnabled = defaults.bool(forKey: PreferenceKey.appAwarePolishingEnabled)
        }

        configuration.resolveSpokenCorrections = defaults.bool(forKey: PreferenceKey.resolveSpokenCorrections)
        if defaults.object(forKey: PreferenceKey.pressEnterCommandEnabled) != nil {
            configuration.pressEnterCommandEnabled = defaults.bool(forKey: PreferenceKey.pressEnterCommandEnabled)
        }

        if let pressEnterCommandPhrase = defaults.string(
            forKey: PreferenceKey.pressEnterCommandPhrase
        ) {
            configuration.pressEnterCommandPhrase = DictationCommandPhrase.sanitizedForStorage(
                pressEnterCommandPhrase
            )
        }

        if defaults.object(forKey: PreferenceKey.currentVocabularyEnabled) != nil {
            configuration.currentVocabularyEnabled = defaults.bool(forKey: PreferenceKey.currentVocabularyEnabled)
        }
        if let vocabularyText = defaults.string(forKey: PreferenceKey.vocabularyText) {
            configuration.vocabularyText = vocabularyText
        }

        // Missing migration flags also occur when preferences are restored
        // selectively. Let the initializer supply defaults only for absent
        // values. Never override a stored choice or rewrite unknown values.
        if !defaults.bool(forKey: PreferenceKey.didMigrateToFastDefaults) {
            defaults.set(true, forKey: PreferenceKey.didMigrateToFastDefaults)
        }
        if !defaults.bool(forKey: PreferenceKey.didUndoLivePreviewDefault) {
            defaults.set(true, forKey: PreferenceKey.didUndoLivePreviewDefault)
        }

        return configuration
    }

    private static func loadWaveformSensitivity(defaults: UserDefaults) -> Double {
        guard defaults.object(forKey: PreferenceKey.waveformSensitivity) != nil else {
            return WaveformSensitivityTuning.defaultValue
        }
        return sanitizedWaveformSensitivity(defaults.double(forKey: PreferenceKey.waveformSensitivity))
    }

    private static func loadHUDMotionTuning(defaults: UserDefaults) -> HUDMotionTuning {
        let fallback = HUDMotionTuning.default
        return sanitizedHUDMotionTuning(HUDMotionTuning(
            pillResponse: defaults.object(forKey: PreferenceKey.hudPillResponse) == nil
                ? fallback.pillResponse
                : defaults.double(forKey: PreferenceKey.hudPillResponse),
            micFadeOutDuration: defaults.object(forKey: PreferenceKey.hudMicFadeOutDuration) == nil
                ? fallback.micFadeOutDuration
                : defaults.double(forKey: PreferenceKey.hudMicFadeOutDuration),
            appCueFadeInDuration: defaults.object(forKey: PreferenceKey.hudAppCueFadeInDuration) == nil
                ? fallback.appCueFadeInDuration
                : defaults.double(forKey: PreferenceKey.hudAppCueFadeInDuration),
            waveformFadeInDuration: defaults.object(forKey: PreferenceKey.hudWaveformFadeInDuration) == nil
                ? fallback.waveformFadeInDuration
                : defaults.double(forKey: PreferenceKey.hudWaveformFadeInDuration)
        ))
    }

    private static func sanitizedHUDMotionTuning(_ tuning: HUDMotionTuning) -> HUDMotionTuning {
        HUDMotionTuning(
            pillResponse: min(0.60, max(0.18, tuning.pillResponse)),
            micFadeOutDuration: min(0.30, max(0.04, tuning.micFadeOutDuration)),
            appCueFadeInDuration: min(0.40, max(0.04, tuning.appCueFadeInDuration)),
            waveformFadeInDuration: min(0.50, max(0.06, tuning.waveformFadeInDuration))
        )
    }

    private static func sanitizedWaveformSensitivity(_ sensitivity: Double) -> Double {
        min(
            WaveformSensitivityTuning.closedRange.upperBound,
            max(WaveformSensitivityTuning.closedRange.lowerBound, sensitivity)
        )
    }

    static func loadBinding(defaults: UserDefaults, action: HotkeyAction) -> HotkeyBinding {
        var binding: HotkeyBinding
        switch action {
        case .holdToTalk:
            binding = .defaultHoldToTalk
        case .tapToStartStop:
            binding = .defaultTapToStartStop
        case .scribe:
            binding = .defaultScribe
        }

        let keys = Self.preferenceKeys(for: action)
        if defaults.object(forKey: keys.enabled) != nil {
            binding.isEnabled = defaults.bool(forKey: keys.enabled)
        }

        if defaults.object(forKey: keys.keyCode) != nil {
            binding.shortcut.keyCode = UInt32(defaults.integer(forKey: keys.keyCode))
        }

        if defaults.object(forKey: keys.modifiers) != nil {
            binding.shortcut.carbonModifiers = UInt32(defaults.integer(forKey: keys.modifiers))
        }

        if let keyDisplay = defaults.string(forKey: keys.keyDisplay), !keyDisplay.isEmpty {
            binding.shortcut.keyDisplay = keyDisplay
        }

        if let sidedModifierKeyCodes = defaults.string(forKey: keys.sidedModifierKeyCodes) {
            binding.shortcut.sidedModifierKeyCodes = HotkeyConfiguration.sidedModifierKeyCodes(
                from: sidedModifierKeyCodes
            )
        }

        return binding
    }

    private static func currentHotkeyBindings(
        hold: HotkeyBinding,
        tap: HotkeyBinding,
        scribe: HotkeyBinding
    ) -> [HotkeyBinding] {
        [hold, tap, scribe]
    }

    private static func countBucket(_ count: Int) -> String {
        switch count {
        case 0..<50:
            return "0-49"
        case 50..<200:
            return "50-199"
        case 200..<800:
            return "200-799"
        default:
            return "800+"
        }
    }

    private static func wordCount(in text: String) -> Int {
        text.split { $0.isWhitespace || $0.isNewline }.count
    }

    private static func sanitizedFilename(_ raw: String) -> String {
        let invalidCharacters = CharacterSet(charactersIn: "/\\?%*|\"<>:")
        let sanitized = raw.components(separatedBy: invalidCharacters)
            .joined(separator: "-")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        return sanitized.isEmpty ? "Meeting Note" : sanitized
    }

    private static func calendarMeetingNoteTemplate(for event: GoogleCalendarEvent) -> String {
        var lines = [
            "Calendar event: \(event.title)",
            "Starts: \(event.startDate.formatted(date: .abbreviated, time: .shortened))"
        ]
        if let meetingURL = event.meetingURL {
            lines.append("Meeting URL: \(meetingURL.absoluteString)")
        }
        if !event.attendeeEmails.isEmpty {
            lines.append("Attendees: \(event.attendeeEmails.joined(separator: ", "))")
        }
        return lines.joined(separator: "\n")
    }

    private static func analyticsMilliseconds(_ seconds: TimeInterval) -> Int {
        Int((max(seconds, 0) * 1000).rounded())
    }

    private static func analyticsSeconds(_ seconds: TimeInterval) -> Double {
        (max(seconds, 0) * 100).rounded() / 100
    }

    private static func analyticsErrorReason(for error: Error) -> String {
        switch error {
        case WhisperEngineError.contextInitializationFailed:
            return "contextInitializationFailed"
        case WhisperEngineError.emptyAudio:
            return "emptyAudio"
        case WhisperEngineError.noTranscript:
            return "noTranscript"
        case SystemAudioCaptureError.screenRecordingPermissionRequired:
            return "screenRecordingPermissionRequired"
        case SystemAudioCaptureError.noDisplayAvailable:
            return "noDisplayAvailable"
        case SystemAudioCaptureError.audioOutputUnavailable:
            return "audioOutputUnavailable"
        default:
            return "other"
        }
    }

    private var missingPermissionNames: [String] {
        var missing = [String]()
        if !permissions.microphoneGranted {
            missing.append("Microphone")
        }
        if !permissions.accessibilityGranted {
            missing.append("Accessibility")
        }
        if !permissions.inputMonitoringGranted {
            missing.append("Input Monitoring")
        }
        return missing
    }

    private static func isTransientCaptureError(_ raw: String) -> Bool {
        let lowercased = raw.lowercased()
        return lowercased.contains("no speech audio was captured") ||
            lowercased.contains("whisper did not return any transcript text")
    }

    private static func isBenignMeetingTranscriptionError(_ error: Error) -> Bool {
        switch error {
        case WhisperEngineError.emptyAudio, WhisperEngineError.noTranscript:
            return true
        default:
            return isTransientCaptureError(error.localizedDescription)
        }
    }

    static func humanizedErrorMessage(_ raw: String) -> String {
        if raw.contains("No speech audio was captured.") {
            return "Nothing was picked up. Try speaking a little louder or closer to the mic."
        }
        if raw.contains("Whisper did not return any transcript text") {
            return "Nothing was picked up. Try speaking a little louder or closer to the mic."
        }
        if raw.contains("Press To Start/Stop shortcut rejected") {
            return "Toggle Recording needs 2 or more keys. Try Control + Option."
        }
        if raw.contains("Hold To Talk shortcut rejected") {
            return "Hold To Talk works best with 1 or 2 modifier keys."
        }

        let lowercased = raw.lowercased()
        if lowercased.contains("nsurlerrordomain") && lowercased.contains("code=-999") {
            return "Model download was interrupted. Try the quality mode again in a moment."
        }
        if lowercased.contains("model not found") || lowercased.contains("repo name") {
            return "Cadence could not find that model yet. Try again while connected to the internet."
        }
        if lowercased.contains("internet") || lowercased.contains("offline") || lowercased.contains("timed out") {
            return "Cadence needs internet once to finish downloading this model."
        }

        return raw
    }

    private static func preferenceKeys(
        for action: HotkeyAction
    ) -> (enabled: String, keyCode: String, modifiers: String, keyDisplay: String, sidedModifierKeyCodes: String) {
        switch action {
        case .holdToTalk:
            return (
                enabled: PreferenceKey.holdEnabled,
                keyCode: PreferenceKey.holdKeyCode,
                modifiers: PreferenceKey.holdModifiers,
                keyDisplay: PreferenceKey.holdKeyDisplay,
                sidedModifierKeyCodes: PreferenceKey.holdSidedModifierKeyCodes
            )
        case .tapToStartStop:
            return (
                enabled: PreferenceKey.tapEnabled,
                keyCode: PreferenceKey.tapKeyCode,
                modifiers: PreferenceKey.tapModifiers,
                keyDisplay: PreferenceKey.tapKeyDisplay,
                sidedModifierKeyCodes: PreferenceKey.tapSidedModifierKeyCodes
            )
        case .scribe:
            return (
                enabled: PreferenceKey.scribeEnabled,
                keyCode: PreferenceKey.scribeKeyCode,
                modifiers: PreferenceKey.scribeModifiers,
                keyDisplay: PreferenceKey.scribeKeyDisplay,
                sidedModifierKeyCodes: PreferenceKey.scribeSidedModifierKeyCodes
            )
        }
    }

    private static var scribePrivacyMode: ScribePrivacyMode {
        return .approvedProvider
    }

    private static func makeScribeProvider() -> any ScribeProvider {
        #if DEBUG
        if ScribeLaunchFixtures.usesIsolatedRuntimeStorage {
            return MockScribeProvider(responses: [
                .success("This is a local preview draft from Cadence. Review it before inserting.")
            ])
        }
        #endif
        #if canImport(FoundationModels)
        if #available(macOS 26.0, *) {
            return FoundationModelsScribeProvider()
        }
        #endif
        return UnavailableScribeProvider()
    }
}

private enum MeetingAudioStopResult: Sendable {
    case completed(AudioCaptureSessionMetrics)
    case timedOut
}

private final class MeetingAudioStopGate: @unchecked Sendable {
    private let lock = NSLock()
    private var didResume = false

    func resume(
        _ continuation: CheckedContinuation<MeetingAudioStopResult, Never>,
        with result: MeetingAudioStopResult
    ) {
        lock.lock()
        defer { lock.unlock() }
        guard !didResume else { return }
        didResume = true
        continuation.resume(returning: result)
    }
}

#if DEBUG
extension AppModel {
    // Exercise the production voice guide with the isolated journey's own
    // permission snapshot. No speech model, microphone or provider is opened.
    func stageVoiceGuideReview(permissionGranted: Bool, needsModel: Bool = false) async {
        precondition(ScribeLaunchFixtures.offscreenReview && hotkeyService.isIsolatedFromDesktop)
        guard let recordingJourney, recordingJourney.meetingReview else { preconditionFailure() }
        recordingJourney.setAccess(permissionGranted)
        await refreshPermissions()
        backendDescription = needsModel
            ? "Speech model unavailable · Set up Base English in Settings"
            : "WhisperKit Base English loaded"
        scribeProviderReadiness = .ready(.legacyLocal)
    }

    // Direct, in-memory presentation inputs. No sync, save, application
    // lookup, provider request or recording is needed for the layout pass.
    func stageInterfaceReview(history: [TranscriptHistoryItem], meetings: [MeetingNote],
                              events: [GoogleCalendarEvent], shortcuts: [PersonalShortcut],
                              warning: String? = nil, loading: Bool = false) {
        precondition(ScribeLaunchFixtures.offscreenReview && hotkeyService.isIsolatedFromDesktop)
        historyArchive = TranscriptHistoryArchive(items: history)
        historyWriteWarning = warning
        meetingNotes = meetings
        selectedMeetingNoteID = meetings.first?.id
        meetingStorageNotice = warning
        personalizationLibrary = PersonalizationLibrary(shortcuts: shortcuts, styleProfiles: shortcuts.isEmpty ? [] : [
            WritingStyleProfile(name: "Project notes", appBundleIdentifier: "com.apple.TextEdit"),
            WritingStyleProfile(name: "Weekly email", appBundleIdentifier: "com.apple.mail")
        ])
        transcriptionConfiguration.vocabularyText = shortcuts.isEmpty ? "" : (1...18).map {
            "RefactorProject\($0) = refactor project \($0)"
        }.joined(separator: "\n")
        googleCalendarConnectionState = .init(isConfigured: true, isConnected: !events.isEmpty,
                                              accountEmail: nil, errorMessage: warning)
        upcomingCalendarMeetings = events
        isRefreshingCalendar = loading
        lastError = warning
    }
}
#endif
