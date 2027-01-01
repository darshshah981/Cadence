import AppKit
import Combine
import Foundation
import OSLog

private let dictationLogger = Logger(
    subsystem: Bundle.main.bundleIdentifier ?? "Cadence",
    category: "Dictation"
)

enum CadenceError: LocalizedError {
    case missingRequiredPermissions
    case audioInputUnavailable
    case accessibilityPermissionMissing
    case eventSourceUnavailable
    case dictationAlreadyRunning
    case clipboardWriteFailed
    case clipboardChanged
    case secureDictationTarget
    case fieldVerificationFailed
    case returnSkipped
    case insertionInterrupted
    case partialDictation
    case selectionMoved

    var errorDescription: String? {
        switch self {
        case .missingRequiredPermissions:
            return "Microphone and Accessibility permissions are required before dictation can start."
        case .audioInputUnavailable:
            return "No microphone input was available."
        case .accessibilityPermissionMissing:
            return "Accessibility permission is required for direct text insertion."
        case .eventSourceUnavailable:
            return "Cadence could not post keyboard events."
        case .dictationAlreadyRunning:
            return "A dictation session is already in progress."
        case .clipboardChanged:
            return "Clipboard changed — use Copy Last"
        case .selectionMoved:
            return "Not inserted. The editor reported a different cursor or selection. Open the Cadence menu to copy your dictation."
        case .partialDictation:
            return "Recording interrupted — use Copy Last to review"
        case .insertionInterrupted:
            return "Some text may be missing — check before pasting"
        case .returnSkipped:
            return "Return skipped — check the original field"
        case .fieldVerificationFailed:
            return "Couldn’t verify the field — check it before pasting"
        case .secureDictationTarget:
            return "Dictation stopped at a secure field"
        case .clipboardWriteFailed:
            return "Cadence could not copy the dictation."
        }
    }
}

@MainActor
protocol DictationHUDPresenting: AnyObject {
    func update(with state: HUDState)
    func showDragTooltipIfEligible(successfulDictationCount: Int)
}

extension HUDWindowController: DictationHUDPresenting {}

@MainActor
final class DictationCoordinator {
    private enum PreviewTuning {
        static let pauseInterval: Duration = .milliseconds(120)
        static let pauseThreshold: TimeInterval = 0.32
        static let activeSpeechThreshold = 0.045
        static let holdHintCutoff = 3
    }

    let timingBuffer = DictationTimingBuffer()
    let destinations = DictationDestinationChooser()
    private var waitingDestination: (session: String, words: String, purpose: DictationDestinationPrompt.Purpose)?
    private var leftStartingApp = false
    var onStartupChange: ((String?) -> Void)?
    var onStateChange: ((DictationSessionState) -> Void)?
    var onHUDChange: ((HUDState) -> Void)?
    var onTranscript: ((String, String?, String?, DictationDeliveryNotice?) -> Void)?
    var onDeliveryNotice: ((String, DictationDeliveryNotice, Int?) -> Void)?
    var onPreviewTranscript: ((PreviewTranscript) -> Void)?
    var onError: ((String) -> Void)?

    /// Fired when a dictation attempt is blocked because required macOS
    /// permissions are missing. Lets the app surface recovery inline instead
    /// of leaving the user with only an error string.
    var onPermissionsBlocked: (() -> Void)?
    var onBackendStatus: ((String) -> Void)?
    var onScribeRequested: (() -> Void)?
    var onScribeReleased: (() -> Void)?
    var onScribeDoublePressed: (() -> Void)?
    var onTargetPin: ((ApplicationTargetCapture, String?) -> Void)?
    var onTargetClear: ((UUID) -> Void)?

    private let hotkeyService: any HotkeyServing
    private let permissionsService: any DictationPermissionsServing
    private let audioCaptureService: AudioCaptureServing
    private let transcriptionEngine: TranscriptionEngine
    private let textInsertionService: TextInsertionServing
    private let hudController: any DictationHUDPresenting
    private let hintDefaults: UserDefaults
    private let analytics: AnalyticsService
    private let activationFeedbackGate: DictationActivationFeedbackGate
    private let feedbackService: FeedbackServing
    private let pasteboardWriter: DictationPasteboardWriting
    private let targetCapability: any DictationTargetCapabilityServing
    private let sessionArbiter: VoiceSessionArbiter
    private let personalizationStore: PersonalizationStore
    private let targetAuthority: any ApplicationTargetAuthorizing
    private var transcriptionConfiguration = TranscriptionConfiguration()
    private var configurationRevision: UInt64 = 0
    var currentSpeechModel: WhisperModelOption { transcriptionConfiguration.model }
    private var activeTriggerMode: DictationTriggerMode?
    private var stopTapDictationOnNextKeyPress = false
    private var startingMode: DictationTriggerMode?
    private var startingSessionID: String? {
        didSet { onStartupChange?(startingSessionID) }
    }
    private var stoppedDuringStartup = false

    private func stopPendingStart() {
        guard startingMode != nil, !stoppedDuringStartup else { return }
        stoppedDuringStartup = true
        startingSessionID = nil
    }
    private var audioStream: SpeechAudioStream?
    private var finalizingIngestion: Task<Bool, Never>?

    var cancellableSessionID: String? {
        if let startingSessionID { return startingSessionID }
        return state == .listening || state == .finalizing ? activeSessionID : nil
    }
    private var previewTask: Task<Void, Never>?
    private var latestPreview = PreviewTranscript(confirmedText: "", unconfirmedText: "")
    private struct ShortcutReceipt {
        let recognition: UInt64
        let callback: UInt64

        init?(_ delay: UInt64?) {
            guard let delay else { return nil }
            recognition = delay
            callback = DispatchTime.now().uptimeNanoseconds
        }

        func timing(at accepted: UInt64) -> DictationStopTiming.Shortcut? {
            guard accepted >= callback else { return nil }
            return .init(recognition: recognition, dispatch: accepted - callback)
        }
    }

    private struct RecordingStartup {
        let accepted: UInt64
        let started: UInt64
        let shortcut: DictationStopTiming.Shortcut?
        let drawing = LiveWaveformDrawing()
        var recordingRequest: UInt64?
        var meter: UInt64?
    }
    private var startup: RecordingStartup?
    private var latestAudioLevel = 0.0
    private var latestWaveformLevels = Array(repeating: 0.0, count: 16)
    private var waveformSensitivity: Double
    private var lastSpeechTimestamp = ContinuousClock.now
    private var lastPreviewTimestamp: ContinuousClock.Instant?
    private var sessionStartedAt: Date?
    private var activeSessionID: String? {
        didSet {
            if oldValue != activeSessionID {
                discardVocabulary()
                startup = nil
                shortcutPreparation = nil
            }
        }
    }
    private var shortcutPreparation: PersonalizationStore.ShortcutPreparation?
    private var vocabularyTask: Task<VocabularyPostProcessor.Editor?, Never>?
    private var activeTargetApplication: DictationTargetApplication?
    private var activeTargetCapture: ApplicationTargetCapture?
    private var pinnedFieldIsCurrent: (@MainActor () -> Bool)?
    private var selectionPin: DictationSelectionPin?
    private var caretRecovery: DictationCaretRecovery?
    private var returnPhraseAtStart: String?
    private var clipboardGenerationAtStart: Int?
    private var isClipboardOnlySession = false
    private var firstPreviewTracked = false
    private var lastSuccessfulCompletionAt: Date?
    private var terminalHUDTask: Task<Void, Never>?
    private var hudPresentationGeneration = 0
    private var voiceSessionLease: VoiceSessionLease?
    private var holdQuickTapGesture = DictationQuickTapGesture()

    private var state: DictationSessionState = .idle {
        didSet { onStateChange?(state) }
    }

    init(
        hotkeyService: any HotkeyServing,
        permissionsService: any DictationPermissionsServing,
        audioCaptureService: AudioCaptureServing,
        transcriptionEngine: TranscriptionEngine,
        textInsertionService: TextInsertionServing,
        hudController: any DictationHUDPresenting,
        analytics: AnalyticsService,
        feedbackService: FeedbackServing,
        sessionArbiter: VoiceSessionArbiter,
        targetAuthority: any ApplicationTargetAuthorizing,
        personalizationStore: PersonalizationStore = PersonalizationStore(),
        pasteboardWriter: DictationPasteboardWriting? = nil,
        targetCapability: (any DictationTargetCapabilityServing)? = nil,
        hintDefaults: UserDefaults = .standard,
        waveformSensitivity: Double = 1.0
    ) {
        self.hotkeyService = hotkeyService
        self.permissionsService = permissionsService
        self.audioCaptureService = audioCaptureService
        self.transcriptionEngine = transcriptionEngine
        self.textInsertionService = textInsertionService
        self.hudController = hudController
        self.hintDefaults = hintDefaults
        self.analytics = analytics
        self.activationFeedbackGate = DictationActivationFeedbackGate(service: feedbackService)
        self.feedbackService = feedbackService
        self.pasteboardWriter = pasteboardWriter ?? SystemTextPasteboardWriter()
        self.targetCapability = targetCapability
            ?? SystemDictationTargetCapabilityService()
        self.sessionArbiter = sessionArbiter
        self.targetAuthority = targetAuthority
        self.personalizationStore = personalizationStore
        self.waveformSensitivity = Self.sanitizedWaveformSensitivity(waveformSensitivity)

        self.hotkeyService.onPress = { [weak self] action in
            let receipt = ShortcutReceipt(self?.hotkeyService.currentRecognitionDelay)
            Task { await self?.handleHotkeyPress(action, receipt: receipt) }
        }

        self.hotkeyService.onRelease = { [weak self] action in
            let receipt = ShortcutReceipt(self?.hotkeyService.currentRecognitionDelay)
            Task { await self?.handleHotkeyRelease(action, receipt: receipt) }
        }

        self.hotkeyService.onQuickTap = { [weak self] action in
            Task { await self?.handleHotkeyQuickTap(action) }
        }

        self.hotkeyService.onDoublePress = { [weak self] action in
            Task { await self?.handleHotkeyDoublePress(action) }
        }

        self.hotkeyService.onAnyKeyPress = { [weak self] in
            self?.handleAnyKeyPress()
        }
    }

    func makeEndingRecorder(isCurrent: @escaping @MainActor () -> Bool) -> DictationEndingRecorder {
        DictationEndingRecorder(capture: audioCaptureService, engine: transcriptionEngine,
                                arbiter: sessionArbiter, permissions: permissionsService, isCurrent: isCurrent)
    }

    func startDictation(triggerMode: DictationTriggerMode = .tapToStartStop) async {
        await beginDictationIfPossible(triggerMode: triggerMode)
    }

    func finishDictation() async {
        await finishDictationIfNeeded()
    }

    // Revoke before the asynchronous configuration task can be coalesced.
    // Switching back to the same phrase must not rearm an existing recording.
    func updateReturnCommand(_ configuration: TranscriptionConfiguration) {
        if transcriptionConfiguration.pressEnterCommandEnabled != configuration.pressEnterCommandEnabled ||
            !transcriptionConfiguration.pressEnterCommandPhrase.utf8.elementsEqual(configuration.pressEnterCommandPhrase.utf8) {
            returnPhraseAtStart = nil
        }
        transcriptionConfiguration.pressEnterCommandEnabled = configuration.pressEnterCommandEnabled
        transcriptionConfiguration.pressEnterCommandPhrase = configuration.pressEnterCommandPhrase
    }

    func updateTranscriptionConfiguration(_ configuration: TranscriptionConfiguration) async throws -> String {
        try Task.checkCancellation()
        updateReturnCommand(configuration)
        configurationRevision &+= 1
        let revision = configurationRevision
        let editorChanged = transcriptionConfiguration.currentVocabularyEnabled != configuration.currentVocabularyEnabled ||
            transcriptionConfiguration.fillerWordPolicy != configuration.fillerWordPolicy ||
            !transcriptionConfiguration.vocabularyText.utf8.elementsEqual(configuration.vocabularyText.utf8)
        if editorChanged {
            // Avoid compiling every keystroke in the dictionary editor. The
            // next preview or final result will request the latest settings.
            discardVocabulary()
        }
        let correctionsChanged = transcriptionConfiguration.resolveSpokenCorrections != configuration.resolveSpokenCorrections
        let previewChanged = transcriptionConfiguration.livePreviewEnabled != configuration.livePreviewEnabled
        transcriptionConfiguration = configuration
        // Remove revoked spellings immediately. Restart only a visible
        // caption so typing into the dictionary cannot start extra previews
        // when there is no caption to refresh.
        let refreshCaption = (editorChanged || correctionsChanged) && !latestPreview.composedText.isEmpty
        if state == .listening, previewChanged || refreshCaption {
            stopPreviewLoop(resetWaveform: false)
            let mode = activeTriggerMode ?? .holdToTalk
            publishHUD(visualState: .recording(triggerMode: mode, showsHint: shouldShowHoldHint(for: mode)),
                       subtitle: "", level: latestAudioLevel, waveformLevels: latestWaveformLevels,
                       showsSubtitle: false)
            if configuration.livePreviewEnabled { schedulePreviews() }
        }
        stopTapDictationOnNextKeyPress = configuration.tapStopsOnNextKeyPress
        try await transcriptionEngine.updateConfiguration(configuration)
        try Task.checkCancellation()
        guard revision == configurationRevision else { throw CancellationError() }
        let summary = await transcriptionEngine.statusSummary()
        try Task.checkCancellation()
        guard revision == configurationRevision else { throw CancellationError() }
        onBackendStatus?(summary)
        return summary
    }

    func prewarmBackend() async throws -> String {
        try Task.checkCancellation()
        let model = currentSpeechModel
        try await transcriptionEngine.prepare()
        try Task.checkCancellation()
        let summary = await transcriptionEngine.statusSummary()
        guard !Task.isCancelled, model == currentSpeechModel else { throw CancellationError() }
        onBackendStatus?(summary)
        return summary
    }

    func updateHotkeyBindings(_ bindings: [HotkeyBinding]) {
        hotkeyService.updateBindings(bindings)
    }

    func setHotkeysPaused(_ paused: Bool) {
        hotkeyService.setPaused(paused)
    }

    func updateWaveformSensitivity(_ sensitivity: Double) {
        waveformSensitivity = Self.sanitizedWaveformSensitivity(sensitivity)
    }

    private func handleHotkeyPress(_ action: HotkeyAction, receipt: ShortcutReceipt?) async {
        keepPendingDictation()
        if let startingMode, action != .scribe {
            if startingMode == .tapToStartStop {
                stopPendingStart()
            } else if action == .tapToStartStop {
                self.startingMode = .tapToStartStop
            }
            return
        }
        switch action {
        case .holdToTalk:
            holdQuickTapGesture.reset()
            if state == .idle || isErrorState {
                await beginDictationIfPossible(triggerMode: .holdToTalk, receipt: receipt)
            } else if state == .listening, activeTriggerMode == .tapToStartStop {
                await finishDictationIfNeeded(receipt: receipt)
            }
        case .tapToStartStop:
            switch state {
            case .idle, .error:
                await beginDictationIfPossible(triggerMode: .tapToStartStop, receipt: receipt)
            case .listening where activeTriggerMode == .holdToTalk:
                activeTriggerMode = .tapToStartStop
                publishHUD(
                    visualState: .recording(triggerMode: .tapToStartStop, showsHint: false),
                    subtitle: latestPreview.composedText,
                    level: max(latestAudioLevel, 0.2),
                    waveformLevels: latestWaveformLevels,
                    showsSubtitle: !latestPreview.composedText.isEmpty
                )
            case .listening where activeTriggerMode == .tapToStartStop:
                await finishDictationIfNeeded(receipt: receipt)
            case .listening, .finalizing, .inserting:
                break
            }
        case .scribe:
            onScribeRequested?()
        }
    }

    private func handleHotkeyRelease(_ action: HotkeyAction, receipt: ShortcutReceipt?) async {
        if action == .scribe {
            onScribeReleased?()
            return
        }
        guard action == .holdToTalk, (startingMode ?? activeTriggerMode) == .holdToTalk else { return }
        await finishDictationIfNeeded(receipt: receipt)
    }

    private func handleHotkeyQuickTap(_ action: HotkeyAction) async {
        guard action == .holdToTalk else { return }
        switch holdQuickTapGesture.register(
            state: state,
            activeTriggerMode: activeTriggerMode,
            at: ProcessInfo.processInfo.systemUptime
        ) {
        case .none:
            break
        case .startToggleRecording:
            await beginDictationIfPossible(triggerMode: .tapToStartStop)
        case .stopToggleRecording:
            await finishDictationIfNeeded()
        }
    }

    private func handleHotkeyDoublePress(_ action: HotkeyAction) async {
        keepPendingDictation()
        if action == .scribe {
            onScribeDoublePressed?()
            return
        }
        guard action == .holdToTalk else { return }
        holdQuickTapGesture.reset()
        if startingMode == .holdToTalk {
            startingMode = .tapToStartStop
            return
        }
        switch state {
        case .idle, .error:
            await beginDictationIfPossible(triggerMode: .tapToStartStop)
        case .listening where activeTriggerMode == .holdToTalk:
            activeTriggerMode = .tapToStartStop
            publishHUD(
                visualState: .recording(triggerMode: .tapToStartStop, showsHint: false),
                subtitle: latestPreview.composedText,
                level: max(latestAudioLevel, 0.2),
                waveformLevels: latestWaveformLevels,
                showsSubtitle: !latestPreview.composedText.isEmpty
            )
        case .listening where activeTriggerMode == .tapToStartStop:
            await finishDictationIfNeeded()
        case .listening, .finalizing, .inserting:
            break
        }
    }

    private func handleAnyKeyPress() {
        guard stopTapDictationOnNextKeyPress else { return }
        if startingMode == .tapToStartStop {
            stopPendingStart()
            return
        }
        guard activeTriggerMode == .tapToStartStop, state == .listening,
              let sessionID = activeSessionID else { return }
        Task { [weak self] in
            guard let self, self.activeSessionID == sessionID else { return }
            await self.finishDictationIfNeeded()
        }
    }

    private func beginDictationIfPossible(
        triggerMode: DictationTriggerMode, receipt: ShortcutReceipt? = nil
    ) async {
        keepPendingDictation()
        if state != .idle {
            guard case .error = state else {
                return
            }
        }

        guard startingMode == nil, !Task.isCancelled else { return }
        let accepted = DispatchTime.now().uptimeNanoseconds
        startingMode = triggerMode
        stoppedDuringStartup = false
        let sessionID = Self.makeAnalyticsSessionID()
        startingSessionID = sessionID
        defer {
            if startingSessionID != nil { startingSessionID = nil }
            startingMode = nil
            if stoppedDuringStartup {
                releaseVoiceSessionLease()
                activeSessionID = nil
                activeTriggerMode = nil
                activeTargetApplication = nil
                isClipboardOnlySession = false
                state = .idle
                transitionToLogoIdle()
            }
            stoppedDuringStartup = false
        }
        do {
            invalidateTerminalHUD()
            clearActiveTargetCapture()
            clipboardGenerationAtStart = pasteboardWriter.changeCount
            returnPhraseAtStart = transcriptionConfiguration.pressEnterCommandEnabled
                ? transcriptionConfiguration.pressEnterCommandPhrase : nil
            isClipboardOnlySession = false
            var permissions = permissionsService.snapshot()
            if !permissions.microphoneGranted {
                _ = await permissionsService.requestMicrophoneAccess()
                permissions = permissionsService.snapshot()
            }

            try Task.checkCancellation()
            guard !stoppedDuringStartup else { return }
            guard permissions.allRequiredGranted else {
                analytics.track("dictation_blocked", properties: ["reason": "permissions"])
                onPermissionsBlocked?()
                throw CadenceError.missingRequiredPermissions
            }

            voiceSessionLease = try sessionArbiter.acquire(for: .dictation)

            do {
                let targetCapture = try await targetAuthority.capture(source: .dictation)
                try Task.checkCancellation()
                guard !stoppedDuringStartup else { return }
                switch targetCapability.inspectField(for: targetCapture) {
                case .secure: throw CadenceError.secureDictationTarget
                case .verificationFailed: throw CadenceError.fieldVerificationFailed
                case let .pinned(check, readRange):
                    pinnedFieldIsCurrent = check
                    do {
                        selectionPin = try DictationSelectionPin.capture(readRange)
                        if selectionPin == nil { caretRecovery = DictationCaretRecovery(readRange: readRange) }
                    } catch DictationCursorReadError.timedOut {
                        // Preserve the recording, but require a real position
                        // before any typing if the editor failed to answer.
                        caretRecovery = DictationCaretRecovery(readRange: readRange, requiresRange: true)
                    }
                case .unavailable: break
                }
                activeTargetCapture = targetCapture
                activeTargetApplication = DictationTargetApplication(
                    bundleIdentifier: targetCapture.process.bundleIdentifier,
                    displayName: targetCapture.displayName ?? "Application"
                )
                onTargetPin?(targetCapture, targetCapture.displayName)
            } catch ApplicationTargetAuthorityError.noExternalTarget {
                // Dictating while Cadence itself is frontmost has no safe
                // external insertion target. Keep the full transcription flow,
                // then copy the result instead of presenting a technical error.
                activeTargetCapture = nil
                activeTargetApplication = nil
                isClipboardOnlySession = true
            }

            try Task.checkCancellation()
            guard !stoppedDuringStartup else { return }
            activeTriggerMode = triggerMode
            activeSessionID = sessionID
            try await transcriptionEngine.startSession()
            do {
                // Model startup can span a focus change or a shortcut release.
                // Do not redirect capture or silently change to clipboard mode.
                try Task.checkCancellation()
                guard !stoppedDuringStartup else { throw CancellationError() }
                if let capture = activeTargetCapture {
                    guard targetAuthority.matchesCurrent(capture.process) else {
                        throw ApplicationTargetAuthorityError.targetChanged
                    }
                    switch targetCapability.inspectField(for: capture) {
                    case .secure: throw CadenceError.secureDictationTarget
                    case .verificationFailed: throw CadenceError.fieldVerificationFailed
                    case let .pinned(check, readRange) where pinnedFieldIsCurrent == nil:
                        // The app had no focused field at shortcut-down but a
                        // field is available before recording. Lock it now.
                        pinnedFieldIsCurrent = check
                        caretRecovery = DictationCaretRecovery(readRange: readRange)
                    case .pinned, .unavailable: break
                    }
                    guard pinnedFieldIsCurrent?() != false, targetAuthority.matchesCurrent(capture.process) else {
                        throw ApplicationTargetAuthorityError.targetChanged
                    }
                }
                try Task.checkCancellation()
                guard !stoppedDuringStartup, activeSessionID == sessionID else { throw CancellationError() }
                // The initial grant predates target lookup and model loading.
                // A revoked permission must not start even a short audio stream.
                guard permissionsService.recordingPermissions().allRequiredGranted else {
                    analytics.track("dictation_blocked", properties: ["reason": "permissions"])
                    onPermissionsBlocked?()
                    throw CadenceError.missingRequiredPermissions
                }
            } catch {
                await transcriptionEngine.cancelSession()
                throw error
            }
            let recordingMode = startingMode ?? triggerMode
            activeTriggerMode = recordingMode
            let audio = SpeechAudioStream(engine: transcriptionEngine, onIngestedLevel: { [weak self] level in
                guard let self, self.state == .listening, self.activeSessionID == sessionID,
                      level >= PreviewTuning.activeSpeechThreshold else { return }
                self.lastSpeechTimestamp = ContinuousClock.now
            }) { [weak self] chunk, level in
                guard let self, self.state == .listening, self.activeSessionID == sessionID else { return }
                self.latestAudioLevel = level
                self.latestWaveformLevels = Self.updatedWaveformLevels(
                    previous: self.latestWaveformLevels,
                    samples: chunk.samples,
                    sensitivity: self.waveformSensitivity
                )
                if level >= PreviewTuning.activeSpeechThreshold { self.lastSpeechTimestamp = ContinuousClock.now }
                let mode = self.activeTriggerMode ?? triggerMode
                if self.startup?.meter == nil {
                    self.startup?.meter = DispatchTime.now().uptimeNanoseconds
                    // The first live meter update follows the speech gate.
                    // A key tap alone must never start loading the decoder or
                    // post a late “Transcribing” status during cancellation.
                    self.warmBackendForCurrentSession()
                }
                self.publishHUD(
                    visualState: .recording(triggerMode: mode, showsHint: self.shouldShowHoldHint(for: mode)),
                    subtitle: self.latestPreview.composedText,
                    level: level,
                    waveformLevels: self.latestWaveformLevels,
                    showsSubtitle: !self.latestPreview.composedText.isEmpty,
                    envelope: HUDWaveformEnvelope(chunk: chunk, level: self.latestWaveformLevels.last ?? 0)
                )
            }
            audioStream = audio
            do {
                try audio.start(audioCaptureService) { [weak self] stream in
                    guard let self, self.audioStream === stream else { return }
                    await self.finishDictationIfNeeded()
                }
            } catch {
                _ = await audio.close(cancel: true).value
                audioStream = nil
                analytics.track(
                    "audio_capture_failed",
                    properties: [
                        "sessionID": .string(sessionID),
                        "trigger": .string(triggerMode.rawValue),
                        "reason": .string(Self.analyticsErrorReason(for: error))
                    ]
                )
                await transcriptionEngine.cancelSession()
                activeSessionID = nil
                throw error
            }

            startup = RecordingStartup(
                accepted: accepted, started: DispatchTime.now().uptimeNanoseconds,
                shortcut: receipt?.timing(at: accepted)
            )
            sessionStartedAt = Date()
            firstPreviewTracked = false
            startingSessionID = nil
            startingMode = nil
            state = .listening
            startPreviewLoop()
            publishHUD(
                visualState: .recording(
                    triggerMode: recordingMode,
                    showsHint: shouldShowHoldHint(for: recordingMode)
                ),
                subtitle: "",
                level: 0.1,
                waveformLevels: latestWaveformLevels,
                showsSubtitle: false
            )
            activationFeedbackGate.handle(.listeningStarted)
            // Never hold up the microphone to retry a missing range. Use the
            // original reader, still bound to the same element and window.
            if caretRecovery != nil, pinnedFieldIsCurrent?() == true {
                caretRecovery?.observeWhenListening()
            }
            let repeatedWithinTenSeconds = lastSuccessfulCompletionAt.map {
                Date().timeIntervalSince($0) <= 10
            } ?? false
            if repeatedWithinTenSeconds, let lastSuccessfulCompletionAt {
                analytics.track(
                    "repeat_dictation_within_10s",
                    properties: [
                        "sessionID": .string(sessionID),
                        "secondsSincePrevious": .double(Date().timeIntervalSince(lastSuccessfulCompletionAt)),
                        "trigger": .string(triggerMode.rawValue)
                    ]
                )
            }
            analytics.track("shortcut_used", properties: ["sessionID": .string(sessionID), "mode": .string(triggerMode.rawValue)])
            analytics.track("dictation_started", properties: sessionAnalyticsProperties(triggerMode: recordingMode))

            prepareVocabularyIfNeeded()
            shortcutPreparation = personalizationStore.prepareShortcuts(for: activeTargetApplication?.bundleIdentifier)
        } catch {
            if Task.isCancelled || error is CancellationError {
                stopPendingStart()
                return
            }
            guard !stoppedDuringStartup else { return }
            releaseVoiceSessionLease()
            clearActiveTargetCapture()
            activeSessionID = nil
            activeTriggerMode = nil
            activeTargetApplication = nil
            isClipboardOnlySession = false
            publishError(error.localizedDescription)
        }
    }

    private func warmBackendForCurrentSession() {
        guard let owner = activeSessionID else { return }
        Task { [weak self] in
            guard let self, self.activeSessionID == owner else { return }

            do {
                _ = try await self.prewarmBackend()
                guard self.activeSessionID == owner, self.state == .finalizing else { return }
                self.publishHUD(visualState: .transcribing, subtitle: "", level: 0.35,
                                waveformLevels: self.latestWaveformLevels, showsSubtitle: false)
            } catch {
                dictationLogger.error(
                    "Cadence timing backgroundPrepare failed reason=\(Self.analyticsErrorReason(for: error), privacy: .public)"
                )
            }
        }
    }

    func observedForeground(_ identity: FocusedApplicationIdentity?) {
        destinations.foregroundChanged(to: identity?.process)
        guard state == .listening || state == .finalizing || state == .inserting,
              let original = activeTargetCapture else { return }
        if identity?.process != original.process { leftStartingApp = true }
    }

    private func needsDestination(_ original: ApplicationTargetCapture, finishedElsewhere: Bool) -> Bool {
        if finishedElsewhere || !targetAuthority.isFrontmostAtStop(original.process) { return true }
        // No extra Accessibility round trip for uninterrupted dictation.
        guard leftStartingApp else { return false }
        guard pinnedFieldIsCurrent?() == true else { return true }
        if let selectionPin { return !selectionPin.isUnchanged }
        return caretRecovery?.matchesAfterAppSwitch != true
    }

    /// A pending choice owns no microphone. Superseding it preserves this
    /// recording exactly once using its original history/privacy permit.
    func keepPendingDictation() {
        finishPendingDestination(copy: false)
    }

    /// Forgetting a saved or temporary recording also revokes its open
    /// insertion and copy actions. Deleting an unrelated entry changes nothing.
    func dismissRecovery(for session: String?) {
        guard let session, let waiting = waitingDestination,
              waiting.purpose == .cursorRecovery, waiting.session == session else { return }
        keepPendingDictation()
    }

    private func finishPendingDestination(copy: Bool) {
        guard let waiting = waitingDestination, waiting.session == activeSessionID else { return }
        waitingDestination = nil
        destinations.cancel()
        let copied = copy && pasteboardWriter.replaceContents(
            with: waiting.words, ifUnchangedSince: pasteboardWriter.changeCount,
            authorized: { [self] in activeSessionID == waiting.session && !Task.isCancelled }
        ) == .copied
        // Cursor recovery has already saved the formatted transcript. Never
        // append it twice or resurrect an entry deleted during the choice.
        if waiting.purpose == .cursorRecovery {
            if copied { onDeliveryNotice?(waiting.session, .clipboardOnly, nil) }
        } else {
            onTranscript?(waiting.words, waiting.session, nil, copied ? .clipboardOnly : .notInserted)
        }
        activeSessionID = nil
        activeTriggerMode = nil
        activeTargetApplication = nil
        isClipboardOnlySession = false
        sessionStartedAt = nil
        state = .idle
        if copied { publishTerminalHUD(.copied) }
        else if copy { publishError(CadenceError.clipboardWriteFailed.localizedDescription) }
        else { transitionToLogoIdle() }
    }

    private func chooseDestination(
        _ original: ApplicationTargetCapture, sessionID: String, words: String,
        purpose: DictationDestinationPrompt.Purpose = .appSwitch
    ) async -> Bool {
        let pin = pinnedFieldIsCurrent.map {
            DictationInsertionTarget(capture: original, fieldIsCurrent: $0, selection: selectionPin)
        }
        waitingDestination = (sessionID, words, purpose)
        releaseVoiceSessionLease()
        onHUDChange?(.idle)
        hudController.update(with: .idle)
        let result = await destinations.choose(
            original: original, pin: pin, authority: targetAuthority, capability: targetCapability, purpose: purpose
        )
        guard waitingDestination?.session == sessionID, activeSessionID == sessionID else { return false }
        switch result {
        case .keep:
            keepPendingDictation()
        case .copy:
            finishPendingDestination(copy: true)
        case let .insert(target):
            guard !Task.isCancelled, permissionsService.snapshot().allRequiredGranted,
                  targetAuthority.matchesCurrent(target.capture.process), target.unchanged,
                  let lease = try? sessionArbiter.acquire(for: .dictation) else {
                keepPendingDictation()
                return false
            }
            waitingDestination = nil
            voiceSessionLease = lease
            if target.capture.id != original.id {
                onTargetClear?(original.id)
                activeTargetCapture = target.capture
                activeTargetApplication = .init(bundleIdentifier: target.capture.process.bundleIdentifier,
                                                displayName: target.capture.displayName ?? "Application")
                onTargetPin?(target.capture, target.capture.displayName)
                discardVocabulary()
                if purpose == .appSwitch {
                    shortcutPreparation = personalizationStore.prepareShortcuts(for: target.capture.process.bundleIdentifier)
                }
            }
            pinnedFieldIsCurrent = target.fieldIsCurrent
            selectionPin = target.selection
            caretRecovery = nil
            publishHUD(visualState: .inserting, subtitle: "", level: 0, waveformLevels: [], showsSubtitle: false)
            return true
        }
        return false
    }

    /// A missing reply is not a new insertion point. Allow one more gap,
    /// then require two consecutive full checks of the immutable original
    /// cursor. No delay or extra read on a successful first check.
    private func confirmOriginalCursor(
        after firstGap: DictationCursorReadError, check: @MainActor () throws -> Void
    ) async throws {
        let end = ContinuousClock.now + .milliseconds(180)
        var lastGap = firstGap
        var confirmedOnce = false
        for delay in [16, 24, 32] {
            guard ContinuousClock.now < end else { break }
            try await Task.sleep(for: .milliseconds(delay))
            guard ContinuousClock.now < end else { break }
            guard !leftStartingApp else { throw ApplicationTargetAuthorityError.targetChanged }
            do { try check() }
            catch let gap as DictationCursorReadError where gap != .invalid {
                lastGap = gap
                confirmedOnce = false
                continue
            }
            guard !leftStartingApp else { throw ApplicationTargetAuthorityError.targetChanged }
            guard ContinuousClock.now < end else { break }
            if confirmedOnce { return }
            confirmedOnce = true
        }
        throw lastGap
    }

    private func finishDictationIfNeeded(receipt: ShortcutReceipt? = nil) async {
        if startingMode != nil {
            stopPendingStart()
            return
        }
        guard state == .listening, let sessionID = activeSessionID else { return }
        let stopped = DispatchTime.now().uptimeNanoseconds
        let finishedElsewhere = activeTargetCapture.map { !targetAuthority.isFrontmostAtStop($0.process) } ?? false
        var askedForDestination = false
        let clock = SystemScribePerformanceClock()
        var timing = DictationStopTiming()
        timing.stopShortcut = receipt?.timing(at: stopped)
        // A human decision is not speech-engine or typing latency.
        defer { if !askedForDestination { timingBuffer.record(timing) } }
        activationFeedbackGate.handle(.stopped)

        let finalizeStartedAt = Date()
        state = .finalizing
        let metrics = audioCaptureService.stopCapture()
        if let startup {
            timing.startShortcut = startup.shortcut
            timing.recordingRequest = startup.recordingRequest
            timing.recordStartup(accepted: startup.accepted, started: startup.started,
                                 meter: startup.meter, metrics: metrics, drawing: startup.drawing)
        }
        let releasePreview = latestPreview
        let speechDuration = metrics.sampleRate > 0
            ? Double(metrics.speechFrameCount) / metrics.sampleRate
            : metrics.duration
        dictationLogger.info(
            "Cadence timing finalize capture duration=\(Self.formatSeconds(metrics.duration), privacy: .public)s speech=\(Self.formatSeconds(speechDuration), privacy: .public)s frames=\(metrics.frameCount, privacy: .public) speechFrames=\(metrics.speechFrameCount, privacy: .public) peak=\(Self.formatLevel(metrics.peakLevel), privacy: .public) livePreview=\(self.transcriptionConfiguration.livePreviewEnabled, privacy: .public) cachedPreview=\(!releasePreview.composedText.isEmpty, privacy: .public)"
        )
        stopPreviewLoop()

        var pendingTranscript: (text: String, recognized: String?)?
        var failureNotice: DictationDeliveryNotice?
        var stoppedAfterUTF16: Int?
        let ingestion = audioStream?.close(cancel: false)
        let interrupted = audioStream?.wasInterrupted == true
        audioStream = nil
        let silentTap = metrics.isSilentTap(interrupted: interrupted)
        let noSignal = metrics.hasNoInputSignal(interrupted: interrupted)
        if !silentTap && !noSignal {
            publishHUD(
                visualState: .transcribing,
                subtitle: "",
                level: 0.3,
                waveformLevels: latestWaveformLevels,
                showsSubtitle: false
            )
        }
        do {
            finalizingIngestion = ingestion
            let complete = await ingestion?.value
            guard activeSessionID == sessionID else { return }
            finalizingIngestion = nil
            guard complete == true else {
                await transcriptionEngine.cancelSession()
                throw SpeechAudioStream.Failure.overflow
            }

            timing.drained = clock.nowNanoseconds()
            if noSignal {
                await transcriptionEngine.cancelSession()
                throw CadenceError.audioInputUnavailable
            }
            // A brief press with no speech is a no-op. Do not warm a model,
            // change the clipboard, or replace the last recoverable result.
            if silentTap {
                await transcriptionEngine.cancelSession()
                guard activeSessionID == sessionID else { return }
                activeTriggerMode = nil
                activeTargetApplication = nil
                isClipboardOnlySession = false
                sessionStartedAt = nil
                activeSessionID = nil
                releaseVoiceSessionLease()
                state = .idle
                transitionToLogoIdle()
                return
            }
            let transcriptReadyStartedAt = Date()
            // Preview text is provisional. Only the engine can verify that
            // its decoded audio includes every sample accepted through stop.
            let prepared = await transcriptionEngine.isPrepared()
            guard activeSessionID == sessionID else { return }
            timing.readyShortRecording = prepared && (3...10).contains(metrics.duration)
            var setupNotice: Task<Void, Never>?
            defer { setupNotice?.cancel() }
            if !prepared {
                let model = currentSpeechModel.recognitionModel.displayName
                publishHUD(
                    visualState: .preparingModel,
                    subtitle: "Loading \(model) on this Mac…",
                    level: 0.35,
                    waveformLevels: latestWaveformLevels,
                    showsSubtitle: true
                )
                // Keep the audio available while Core ML works. Never throw
                // away the recording just because a timer expired.
                setupNotice = Task { [weak self] in
                    try? await Task.sleep(for: .seconds(6))
                    guard let self, !Task.isCancelled, !(await self.transcriptionEngine.isPrepared()),
                          !Task.isCancelled, self.activeSessionID == sessionID, self.state == .finalizing else { return }
                    self.publishHUD(visualState: .preparingModel,
                                    subtitle: "Still loading \(model). Cancel dictation from the Cadence menu.",
                                    level: 0.35, waveformLevels: self.latestWaveformLevels, showsSubtitle: true)
                }
            } else {
                publishHUD(
                    visualState: .transcribing,
                    subtitle: "",
                    level: 0.35,
                    waveformLevels: latestWaveformLevels,
                    showsSubtitle: false
                )
            }
            let engineStartedAt = Date()
            timing.engineStart = clock.nowNanoseconds()
            let transcript = try await transcriptionEngine.finishSession(metrics: metrics)
            setupNotice?.cancel()
            timing.transcript = clock.nowNanoseconds()
            guard activeSessionID == sessionID else { return }
            dictationLogger.info(
                "Cadence timing finalEngine elapsed=\(Self.formatSeconds(Date().timeIntervalSince(engineStartedAt)), privacy: .public)s"
            )
            if interrupted {
                let words = transcript.cleanedText.trimmingCharacters(in: .whitespacesAndNewlines)
                guard !words.isEmpty else { throw WhisperEngineError.noTranscript }
                failureNotice = .interrupted
                pendingTranscript = (words, nil)
                throw CadenceError.partialDictation
            }
            var editProse = await preparedVocabulary(for: sessionID)
            guard activeSessionID == sessionID else { return }
            if let original = activeTargetCapture, destinations.onChange != nil,
               needsDestination(original, finishedElsewhere: finishedElsewhere) {
                let words = transcript.cleanedText.trimmingCharacters(in: .whitespacesAndNewlines)
                guard !words.isEmpty else { throw WhisperEngineError.noTranscript }
                askedForDestination = true
                guard await chooseDestination(original, sessionID: sessionID, words: words),
                      activeSessionID == sessionID else { return }
                // The chosen app owns spelling rules, snippets and spacing.
                editProse = await preparedVocabulary(for: sessionID)
                guard activeSessionID == sessionID else { return }
            }
            // Only the transcript can authorize Return. Saved macros and
            // vocabulary corrections can produce arbitrary text, never commands.
            let commandInterpretation = DictationCommandInterpreter.interpret(
                transcript.cleanedText,
                pressEnterEnabled: transcriptionConfiguration.pressEnterCommandEnabled
                    && returnPhraseAtStart == transcriptionConfiguration.pressEnterCommandPhrase,
                commandPhrase: transcriptionConfiguration.pressEnterCommandPhrase
            )
            let personalizedText = ShortcutExpansionService.expand(
                commandInterpretation.text,
                matcher: personalizationStore.shortcutMatcher(
                    for: activeTargetApplication?.bundleIdentifier, prepared: shortcutPreparation
                ),
                editProse: speechEditor(for: commandInterpretation.text, vocabulary: editProse)
            )
            shortcutPreparation = nil
            let polishResult = AppAwareTextPolisher.apply(
                to: personalizedText,
                configuration: transcriptionConfiguration,
                targetApplication: activeTargetApplication
            )
            timing.formatted = clock.nowNanoseconds()
            let finalText = polishResult.text
            timing.stablePrefixRetained = releasePreview.retainedPrefix(in: finalText)
            timing.reusedPreview = transcript.reusedPreview
            let insertionText = commandInterpretation.shouldPressReturn
                ? polishResult.text
                : polishResult.insertionText
            // A cleaned-away payload is not permission to submit whatever
            // was already in the editor. Preserve the spoken words for review.
            let commandOnly = commandInterpretation.shouldPressReturn && commandInterpretation.text.isEmpty
            if insertionText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty && !commandOnly {
                pendingTranscript = (transcript.cleanedText, nil)
                failureNotice = .notInserted
                if commandInterpretation.shouldPressReturn { throw CadenceError.returnSkipped }
                throw WhisperEngineError.noTranscript
            }
            let finalTranscriptLatency = Date().timeIntervalSince(transcriptReadyStartedAt)
            let wordCount = Self.wordCount(in: finalText)

            pendingTranscript = (finalText, transcript.cleanedText)
            failureNotice = .notInserted

            var copiesToClipboard = isClipboardOnlySession
            var targetAssessment: DictationTargetCapabilityAssessment?
            if !copiesToClipboard {
                guard let activeTargetCapture else {
                    throw ApplicationTargetAuthorityError.noExternalTarget
                }
                try await targetAuthority.verify(activeTargetCapture)
                guard activeSessionID == sessionID else { return }
                let assessment = targetCapability.assessFocusedElement(
                    for: activeTargetCapture
                )
                // A secure field must never enter the noneditable clipboard fallback.
                guard assessment.reason != .secureTextRole else { throw CadenceError.secureDictationTarget }
                guard assessment.reason != .fieldVerificationFailed else { throw CadenceError.fieldVerificationFailed }
                guard assessment.reason != .accessibilityUnavailable else {
                    throw CadenceError.accessibilityPermissionMissing
                }
                // A chosen field becoming read-only is not permission to
                // replace the clipboard or to fall through to another field.
                if askedForDestination && !assessment.allowsChosenInsertion {
                    throw ApplicationTargetAuthorityError.targetChanged
                }
                targetAssessment = assessment
                copiesToClipboard = assessment.isDefinitelyNotEditable
                dictationLogger.info(
                    "Cadence insertion target assessment=\(assessment.reason.rawValue, privacy: .public)"
                )
            }
            if commandOnly {
                if askedForDestination {
                    pendingTranscript = (transcript.cleanedText, nil)
                    throw CadenceError.returnSkipped
                }
                // An empty clipboard backup is destructive, and an unpinned
                // command cannot be delivered to a known, unchanged cursor.
                guard !copiesToClipboard, targetAssessment?.supportsCommandReturn == true,
                      let selectionPin, selectionPin.original.length == 0,
                      pinnedFieldIsCurrent != nil, insertionText.isEmpty else {
                    throw CadenceError.returnSkipped
                }
            }
            state = .inserting
            pendingTranscript = nil
            // The first snapshot can outlive the process or a cancelled post.
            // Until the terminal observation arrives, assume an editor write
            // could be partial. A clipboard-only operation never types.
            let initialNotice: DictationDeliveryNotice = copiesToClipboard ? .notInserted : .checkEditor
            onTranscript?(finalText, sessionID, transcript.cleanedText, initialNotice)
            // Text insertion is normally shorter than a HUD content
            // transition. Keep the visible sequence stable—Transcribing moves
            // directly to the observed outcome without flashing an ephemeral label.

            timing.deliveryStart = clock.nowNanoseconds()
            let insertionStartedAt = Date()
            var typingPin = selectionPin
            do {
                @discardableResult
                func verifyStartingField(allowCaretRecheck: Bool = false) throws -> Bool {
                    guard activeSessionID == sessionID else { throw CancellationError() }
                    if let capture = activeTargetCapture {
                        guard targetAuthority.matchesCurrent(capture.process) else {
                            throw ApplicationTargetAuthorityError.targetChanged
                        }
                        let current = targetCapability.assessFocusedElement(for: capture)
                        guard current.reason != .secureTextRole else { throw CadenceError.secureDictationTarget }
                        guard let targetAssessment,
                              copiesToClipboard ? current == targetAssessment : current.permitsContinuation(from: targetAssessment) else {
                            throw ApplicationTargetAuthorityError.targetChanged
                        }
                    } else if !isClipboardOnlySession {
                        throw ApplicationTargetAuthorityError.noExternalTarget
                    }
                    let position = typingPin?.startingPosition() ?? .unchanged
                    if pinnedFieldIsCurrent?() == false { throw ApplicationTargetAuthorityError.targetChanged }
                    try Task.checkCancellation()
                    switch position {
                    case .unchanged: return true
                    case .unreadable(let error): throw error
                    case .differentCaret where allowCaretRecheck: return false
                    case .differentCaret, .differentSelection:
                        throw commandOnly ? CadenceError.returnSkipped : CadenceError.selectionMoved
                    }
                }
                // Resolve uncertainty only before the first effect. After a
                // clipboard write or any keyboard event, never replay text.
                let ordinary = !askedForDestination && !leftStartingApp && !finishedElsewhere
                    && !commandInterpretation.shouldPressReturn && !copiesToClipboard
                let canRecover = ordinary && targetAssessment?.needsClipboardBackup == false
                    && targetAssessment?.allowsChosenInsertion == true && (selectionPin?.original.length ?? 0) == 0
                do {
                    // A missing initial cursor never grants new authority. An
                    // early observation can only constrain ordinary typing.
                    if typingPin == nil, let caretRecovery, !copiesToClipboard,
                       !askedForDestination, !commandOnly {
                        guard pinnedFieldIsCurrent?() == true else { throw ApplicationTargetAuthorityError.targetChanged }
                        if leftStartingApp || finishedElsewhere {
                            guard caretRecovery.matchesAfterAppSwitch else { throw CadenceError.fieldVerificationFailed }
                        }
                        typingPin = try caretRecovery.pinForTyping()
                    }
                    let mayRecheck = ordinary && selectionPin?.original.length == 0
                        && (targetAssessment?.needsClipboardBackup == false || targetAssessment == .unknown(.unrecognizedRole))
                    let unchanged: Bool
                    do { unchanged = try verifyStartingField(allowCaretRecheck: mayRecheck) }
                    catch let gap as DictationCursorReadError where gap != .invalid && canRecover && typingPin?.original.length == 0 {
                        dictationLogger.info("Cadence cursor preflight gap=\(gap.rawValue, privacy: .public)")
                        try await confirmOriginalCursor(after: gap) { try verifyStartingField() }
                        dictationLogger.info("Cadence cursor preflight restored")
                        unchanged = true
                    }
                    if !unchanged {
                        // A different empty caret has its own stricter rule.
                        // Neither subsequent read may be missing or different.
                        for _ in 0..<2 {
                            try await Task.sleep(for: .milliseconds(16))
                            guard !leftStartingApp else { throw ApplicationTargetAuthorityError.targetChanged }
                            try verifyStartingField()
                        }
                    }
                } catch let gap as DictationCursorReadError {
                    dictationLogger.info("Cadence cursor preflight stopped=\(gap.rawValue, privacy: .public)")
                    guard gap != .invalid, canRecover, !leftStartingApp, !Task.isCancelled,
                          destinations.onChange != nil, let original = activeTargetCapture,
                          activeSessionID == sessionID, pinnedFieldIsCurrent?() == true,
                          targetAuthority.matchesCurrent(original.process),
                          targetCapability.assessFocusedElement(for: original).allowsChosenInsertion
                    else { throw CadenceError.fieldVerificationFailed }

                    askedForDestination = true
                    onDeliveryNotice?(sessionID, .notInserted, nil)
                    state = .finalizing
                    guard await chooseDestination(original, sessionID: sessionID, words: finalText, purpose: .cursorRecovery),
                          activeSessionID == sessionID else { return }
                    guard let chosen = activeTargetCapture, chosen.process == original.process,
                          let selectionPin, selectionPin.original.length == 0 else {
                        throw CadenceError.fieldVerificationFailed
                    }
                    let assessment = targetCapability.assessFocusedElement(for: chosen)
                    guard assessment.allowsChosenInsertion else { throw CadenceError.fieldVerificationFailed }
                    targetAssessment = assessment
                    typingPin = selectionPin
                    state = .inserting
                    onDeliveryNotice?(sessionID, .checkEditor, nil)
                    try verifyStartingField()
                }
                if !insertionText.isEmpty && (copiesToClipboard ||
                    (!askedForDestination && targetAssessment?.needsClipboardBackup == true)) {
                    // No suspension between checking ownership and requesting the write.
                    // Explicit Copy Last remains available from transcript history.
                    guard let clipboardGenerationAtStart else { throw CadenceError.clipboardChanged }
                    let outcome = pasteboardWriter.replaceContents(
                        with: insertionText, ifUnchangedSince: clipboardGenerationAtStart,
                        authorized: { (try? verifyStartingField()) == true }
                    )
                    switch outcome {
                    case .copied: break
                    case .ownershipChanged: throw CadenceError.clipboardChanged
                    case .failed: throw CadenceError.clipboardWriteFailed
                    }
                    // A synchronous pasteboard transaction can outlive the
                    // original focus. Never carry its earlier check into typing.
                    if !copiesToClipboard { try verifyStartingField() }
                }
                if !copiesToClipboard {
                    var acknowledged = 0
                    if !insertionText.isEmpty {
                        guard let capture = activeTargetCapture, let targetAssessment else {
                            throw ApplicationTargetAuthorityError.noExternalTarget
                        }
                        // From this point even a thrown error may follow a partial write.
                        failureNotice = .checkEditor
                        try await textInsertionService.insert(
                            insertionText, into: capture,
                            mode: targetAssessment.dictationMode(
                                for: capture, selection: commandInterpretation.shouldPressReturn ? nil : selectionPin?.original
                            )
                        ) { [self] posted in
                            // Keep the offset only when this check itself throws.
                            // A later poster failure has an unknown boundary.
                            stoppedAfterUTF16 = posted
                            try await targetAuthority.verify(capture)
                            guard activeSessionID == sessionID, activeTargetCapture?.id == capture.id else {
                                throw ApplicationTargetAuthorityError.targetChanged
                            }
                            if let typingPin {
                                guard let pinnedFieldIsCurrent,
                                      await typingPin.awaitProgress(
                                        postedUTF16Count: posted, acknowledged: acknowledged,
                                        fieldIsCurrent: pinnedFieldIsCurrent
                                      ) else { throw CadenceError.insertionInterrupted }
                                acknowledged = posted
                            }
                            guard activeSessionID == sessionID, activeTargetCapture?.id == capture.id,
                                  !Task.isCancelled else { throw CancellationError() }
                            // Waiting for cursor progress can suspend. Sample capability
                            // afterwards, immediately before releasing the next batch.
                            guard targetCapability.assessFocusedElement(for: capture).permitsContinuation(from: targetAssessment),
                                  typingPin?.matchesProgress(postedUTF16Count: posted) != false,
                                  pinnedFieldIsCurrent?() != false, targetAuthority.matchesCurrent(capture.process) else {
                                throw ApplicationTargetAuthorityError.targetChanged
                            }
                            stoppedAfterUTF16 = nil
                        }
                        timing.postingFinished = clock.nowNanoseconds()
                        // A short post never reaches a between-batch check.
                        // Without a range we can still detect lost ownership,
                        // but cannot promote the result to confirmed delivery.
                        if typingPin == nil {
                            try await targetAuthority.verify(capture)
                            guard activeSessionID == sessionID, activeTargetCapture?.id == capture.id,
                                  targetCapability.assessFocusedElement(for: capture).permitsContinuation(from: targetAssessment),
                                  pinnedFieldIsCurrent?() != false, targetAuthority.matchesCurrent(capture.process) else {
                                throw CadenceError.insertionInterrupted
                            }
                        }
                    }
                    let wantsReturn = !askedForDestination && commandInterpretation.shouldPressReturn
                        && targetAssessment?.supportsCommandReturn == true
                    if let typingPin, !insertionText.isEmpty {
                        guard let pinnedFieldIsCurrent,
                              await typingPin.awaitProgress(
                                postedUTF16Count: insertionText.utf16.count, acknowledged: acknowledged,
                                fieldIsCurrent: pinnedFieldIsCurrent
                              )
                        else {
                            throw wantsReturn ? CadenceError.returnSkipped : CadenceError.insertionInterrupted
                        }
                    }
                    if typingPin != nil, !insertionText.isEmpty {
                        timing.cursorObserved = clock.nowNanoseconds()
                    }
                    if !wantsReturn, typingPin != nil, !insertionText.isEmpty {
                        guard let capture = activeTargetCapture, let targetAssessment,
                              targetCapability.assessFocusedElement(for: capture).permitsContinuation(from: targetAssessment),
                              typingPin?.matchesInsertion(of: insertionText) == true,
                              pinnedFieldIsCurrent?() == true, targetAuthority.matchesCurrent(capture.process) else {
                            throw CadenceError.insertionInterrupted
                        }
                    }
                    if wantsReturn {
                        // Insertion can suspend or move focus. Never redirect Return,
                        // even to another editable control in the very same window.
                        // A field can stay focused while dropping queued text.
                        // Without an initial cursor there is no progress evidence.
                        guard let capture = activeTargetCapture, let selectionPin,
                              let pinnedFieldIsCurrent else { throw CadenceError.returnSkipped }
                        do { try await targetAuthority.verify(capture) }
                        catch { throw CadenceError.returnSkipped }
                        func returnStillAuthorized() -> Bool {
                            guard activeSessionID == sessionID, activeTargetCapture?.id == capture.id,
                                  !Task.isCancelled, transcriptionConfiguration.pressEnterCommandEnabled,
                                  returnPhraseAtStart == transcriptionConfiguration.pressEnterCommandPhrase,
                                  targetCapability.assessFocusedElement(for: capture).supportsCommandReturn,
                                  selectionPin.matchesInsertion(of: insertionText), pinnedFieldIsCurrent(),
                                  targetAuthority.matchesCurrent(capture.process) else { return false }
                            return activeSessionID == sessionID && activeTargetCapture?.id == capture.id && !Task.isCancelled
                        }
                        guard returnStillAuthorized() else { throw CadenceError.returnSkipped }
                        failureNotice = .checkEditor
                        try await textInsertionService.pressReturn(into: capture, whileCurrent: returnStillAuthorized)
                    }
                }
                guard activeSessionID == sessionID else { return }
                try Task.checkCancellation()
                timing.delivered = clock.nowNanoseconds()
                if copiesToClipboard { timing.outcome = .clipboard }
                else if insertionText.isEmpty { timing.outcome = .command }
                else { timing.outcome = typingPin == nil ? .unverified : .cursorConfirmed }
                feedbackService.playCompletionSound()
            } catch {
                guard activeSessionID == sessionID else { return }
                // The poster may detect permission loss after the coordinator
                // returned from a checkpoint but before posting another scalar.
                if case let GuardedTextInsertionError.stoppedBetweenBatches(offset) = error {
                    stoppedAfterUTF16 = offset
                }
                if stoppedAfterUTF16 != nil {
                    let archived = finalText.trimmingCharacters(in: .whitespacesAndNewlines)
                    if !insertionText.utf8.starts(with: archived.utf8)
                        || DictationUnsentText(text: archived, postedUTF16: stoppedAfterUTF16) == nil {
                        stoppedAfterUTF16 = nil
                    }
                }
                analytics.track(
                    "text_insertion_failed",
                    properties: [
                        "sessionID": .string(activeSessionID ?? "unknown"),
                        "trigger": .string(activeTriggerMode?.rawValue ?? "unknown"),
                        "reason": .string(Self.analyticsErrorReason(for: error))
                    ]
                )
                if error is DictationCursorReadError { throw CadenceError.fieldVerificationFailed }
                throw error
            }
            let delivery: HUDVisualState
            if copiesToClipboard {
                delivery = .copied
                onDeliveryNotice?(sessionID, .clipboardOnly, nil)
            } else if insertionText.isEmpty {
                // A Return event alone says nothing about a cursor or a submission.
                delivery = .returnSent
            } else {
                delivery = typingPin == nil ? .keysSent : .success
                onDeliveryNotice?(sessionID, typingPin == nil ? .eventsPosted : .cursorAdvanced, nil)
            }
            incrementSuccessfulRecordingCount()
            checkAndShowDragTooltip()
            if !askedForDestination {
                let insertionElapsed = Date().timeIntervalSince(insertionStartedAt)
                let totalElapsed = Date().timeIntervalSince(finalizeStartedAt)
                let sessionElapsed = sessionStartedAt.map { Date().timeIntervalSince($0) } ?? metrics.duration
                dictationLogger.info(
                    "Cadence timing finalize complete total=\(Self.formatSeconds(totalElapsed), privacy: .public)s insert=\(Self.formatSeconds(insertionElapsed), privacy: .public)s chars=\(finalText.count, privacy: .public)"
                )
                analytics.track(
                    "dictation_completed",
                    properties: [
                        "sessionID": .string(activeSessionID ?? "unknown"),
                        "durationBucket": .string(Self.durationBucket(metrics.duration)),
                        "speechBucket": .string(Self.durationBucket(speechDuration)),
                        "durationSeconds": .double(metrics.duration),
                        "speechSeconds": .double(speechDuration),
                        "finalTranscriptLatencyMs": .int(Self.analyticsMilliseconds(finalTranscriptLatency)),
                        "insertionLatencyMs": .int(Self.analyticsMilliseconds(insertionElapsed)),
                        "deliveryEvidence": .string(copiesToClipboard ? "clipboard" : (typingPin == nil ? "events" : "caret")),
                        "totalSessionLatencyMs": .int(Self.analyticsMilliseconds(sessionElapsed)),
                        "charactersBucket": .string(Self.countBucket(finalText.count)),
                        "characterCount": .int(finalText.count),
                        "wordsBucket": .string(Self.countBucket(wordCount)),
                        "wordCount": .int(wordCount),
                        "wordsPerMinute": .double(Self.wordsPerMinute(wordCount: wordCount, speechSeconds: speechDuration)),
                        "trigger": .string(activeTriggerMode?.rawValue ?? "unknown"),
                        "model": .string(transcriptionConfiguration.model.rawValue),
                        "decoding": .string(transcriptionConfiguration.decodingMode.rawValue),
                        "preset": .string(transcriptionConfiguration.decodingMode.qualityEventValue),
                        "previewUsedAsFinal": .bool(transcript.reusedPreview),
                        "livePreviewEnabled": .bool(transcriptionConfiguration.livePreviewEnabled),
                        "appAwarePolishingEnabled": .bool(transcriptionConfiguration.appAwarePolishingEnabled),
                        "appAwarePolishProfile": .string(polishResult.profile.rawValue)
                    ]
                )
            }
            lastSuccessfulCompletionAt = Date()

            activeTriggerMode = nil
            activeTargetApplication = nil
            isClipboardOnlySession = false
            sessionStartedAt = nil
            activeSessionID = nil
            releaseVoiceSessionLease()
            state = .idle
            // Compare the payload after removing any requested Return. A
            // separator for the next insertion is not a change to the words.
            let cue = HUDWritingCue.result(spoken: commandInterpretation.text, written: finalText)
            publishTerminalHUD(delivery, writingCue: cue)
        } catch {
            guard activeSessionID == sessionID else { return }
            timing.outcome = .failed
            // A failed target check still leaves Copy Last available.
            if let pendingTranscript {
                onTranscript?(pendingTranscript.text, sessionID, pendingTranscript.recognized, failureNotice)
            } else if let failureNotice {
                let skipped = (error as? CadenceError) == .returnSkipped
                onDeliveryNotice?(sessionID, skipped ? .returnSkipped : failureNotice, stoppedAfterUTF16)
            }
            dictationLogger.error(
                "Cadence timing finalize failed total=\(Self.formatSeconds(Date().timeIntervalSince(finalizeStartedAt)), privacy: .public)s reason=\(Self.analyticsErrorReason(for: error), privacy: .public)"
            )
            analytics.track(
                "dictation_failed",
                properties: [
                    "sessionID": .string(activeSessionID ?? "unknown"),
                    "reason": .string(Self.analyticsErrorReason(for: error)),
                    "trigger": .string(activeTriggerMode?.rawValue ?? "unknown"),
                    "durationSeconds": .double(metrics.duration),
                    "speechSeconds": .double(speechDuration)
                ]
            )
            if Self.shouldTrackAbandonment(for: error) {
                analytics.track(
                    "dictation_abandoned",
                    properties: [
                        "sessionID": .string(activeSessionID ?? "unknown"),
                        "reason": .string(Self.analyticsErrorReason(for: error)),
                        "trigger": .string(activeTriggerMode?.rawValue ?? "unknown"),
                        "durationSeconds": .double(metrics.duration)
                    ]
                )
            }
            activeTriggerMode = nil
            activeTargetApplication = nil
            isClipboardOnlySession = false
            sessionStartedAt = nil
            activeSessionID = nil
            releaseVoiceSessionLease()
            if error is GuardedTextInsertionError {
                publishError(CadenceError.insertionInterrupted.localizedDescription)
            } else {
                publishError(error.localizedDescription)
            }
        }
    }

    private func publishHUD(
        visualState: HUDVisualState,
        subtitle: String,
        level: Double,
        waveformLevels: [Double],
        showsSubtitle: Bool,
        envelope: HUDWaveformEnvelope? = nil,
        writingCue: HUDWritingCue? = nil
    ) {
        var hudState = HUDState(
            visualState: visualState,
            subtitle: subtitle,
            level: level,
            waveformLevels: waveformLevels,
            isVisible: true,
            showsSubtitle: showsSubtitle
        )
        hudState.waveformEnvelope = envelope
        switch visualState {
        case .recording, .transcribing, .preparingModel:
            hudState.writingCue = .dictation(transcriptionConfiguration, hasShortcuts: shortcutPreparation != nil)
        default:
            hudState.writingCue = writingCue
        }
        if case .recording = visualState, let start = startup, start.recordingRequest == nil {
            let now = DispatchTime.now().uptimeNanoseconds
            if now >= start.accepted { startup?.recordingRequest = now - start.accepted }
        }
        if case .recording = visualState, startup?.meter != nil, waveformLevels.contains(where: { $0 > 0 }) {
            hudState.waveformDrawing = startup?.drawing
        }
        if case .recording = visualState, showsSubtitle, !latestPreview.composedText.isEmpty {
            hudState.dictationPreview = latestPreview
        }
        onHUDChange?(hudState)
        hudController.update(with: hudState)
    }

    // Permission prompts, target capture and model preparation can all suspend
    // before .listening. Cancellation drops the public token before that work
    // drains, so the starting mode is the last owner to relinquish the HUD.
    var canYieldPresentation: Bool {
        startingMode == nil && activeSessionID == nil && (state == .idle || isErrorState)
    }

    var canRefreshIdleLogo: Bool {
        canYieldPresentation && terminalHUDTask == nil && state == .idle
    }

    private func transitionToLogoIdle() {
        clearActiveTargetCapture()
        if isErrorState { state = .idle }
        onHUDChange?(HUDState.logoIdle)
        hudController.update(with: .logoIdle)
    }

    func presentLogoIdle() {
        guard state == .idle, canYieldPresentation else { return }
        invalidateTerminalHUD()
        transitionToLogoIdle()
    }

    // A Compose action can begin during the brief delivery or error notice.
    // Retire the old pin and timer without drawing a logo over the new action.
    func claimPresentationForCompose() -> Bool {
        guard canYieldPresentation else { return false }
        if terminalHUDTask != nil {
            invalidateTerminalHUD()
            clearActiveTargetCapture()
            if isErrorState { state = .idle }
            onHUDChange?(.logoIdle)
        }
        return true
    }

    func presentComposeDeliveryNotice() {
        guard claimPresentationForCompose() else { return }
        // The Compose caller reaches here only after all key events have
        // been posted. Failed and partial drafts stay in the recovery panel.
        publishTerminalHUD(.keysSent)
    }

    private func invalidateTerminalHUD() {
        hudPresentationGeneration += 1
        terminalHUDTask?.cancel()
        terminalHUDTask = nil
    }

    private func publishTerminalHUD(_ visualState: HUDVisualState, writingCue: HUDWritingCue? = nil) {
        invalidateTerminalHUD()
        let generation = hudPresentationGeneration
        publishHUD(
            visualState: visualState,
            subtitle: "",
            level: 0,
            waveformLevels: Array(repeating: 0, count: 16),
            showsSubtitle: false,
            writingCue: writingCue
        )
        let displayMilliseconds = HUDTerminalTiming.displayMilliseconds(for: visualState)
        terminalHUDTask = Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(displayMilliseconds))
            guard let self, !Task.isCancelled, self.hudPresentationGeneration == generation else { return }
            self.terminalHUDTask = nil
            self.transitionToLogoIdle()
        }
    }

    private func publishError(_ message: String) {
        activationFeedbackGate.handle(.failed)
        stopPreviewLoop()
        activeTriggerMode = nil
        let friendlyMessage = humanizedHUDMessage(for: message)
        state = .error(friendlyMessage)
        onError?(friendlyMessage)
        publishTerminalHUD(.error(message: friendlyMessage))
    }

    private var isErrorState: Bool {
        if case .error = state {
            return true
        }
        return false
    }

    private func startPreviewLoop() {
        stopPreviewLoop()
        latestAudioLevel = 0
        schedulePreviews()
    }

    private func schedulePreviews() {
        guard transcriptionConfiguration.livePreviewEnabled else { return }
        let previewSessionID = activeSessionID
        lastSpeechTimestamp = ContinuousClock.now
        lastPreviewTimestamp = nil
        previewTask = Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(for: PreviewTuning.pauseInterval)
                guard let self, !Task.isCancelled, self.state == .listening,
                      self.activeSessionID == previewSessionID,
                      self.transcriptionConfiguration.livePreviewEnabled else { return }
                let now = ContinuousClock.now
                let lastSpeech = self.lastSpeechTimestamp
                guard lastSpeech.duration(to: now) >= .seconds(PreviewTuning.pauseThreshold) else { continue }
                if let prior = self.lastPreviewTimestamp,
                   lastSpeech <= prior || prior.duration(to: now) < .seconds(1) { continue }
                self.lastPreviewTimestamp = now
                if let preview = await self.transcriptionEngine.previewTranscript(), let previewSessionID {
                    guard !Task.isCancelled, self.state == .listening,
                          self.activeSessionID == previewSessionID, self.lastSpeechTimestamp == lastSpeech,
                          self.transcriptionConfiguration.livePreviewEnabled else { continue }
                    let editor = await self.preparedVocabulary(for: previewSessionID)
                    guard !Task.isCancelled,
                          self.state == .listening,
                          self.activeSessionID == previewSessionID,
                          self.lastSpeechTimestamp == lastSpeech,
                          self.transcriptionConfiguration.livePreviewEnabled else {
                        continue
                    }
                    let text = self.captionText(preview, vocabulary: editor)
                    // A sliding excerpt has a different starting point each
                    // time, so repeated words cannot establish prefix agreement.
                    let correctedPreview = preview.isExcerpt && !text.isEmpty
                        ? PreviewTranscript(confirmedText: "", unconfirmedText: "… " + text, isExcerpt: true)
                        : self.latestPreview.updating(with: text, hypothesisID: preview.hypothesisID)
                    if !self.firstPreviewTracked, !correctedPreview.composedText.isEmpty, let sessionStartedAt = self.sessionStartedAt {
                        self.firstPreviewTracked = true
                        self.analytics.track(
                            "first_preview_latency_ms",
                            properties: [
                                "sessionID": .string(self.activeSessionID ?? "unknown"),
                                "value": .int(Self.analyticsMilliseconds(Date().timeIntervalSince(sessionStartedAt))),
                                "trigger": .string(self.activeTriggerMode?.rawValue ?? "unknown")
                            ]
                        )
                    }
                    self.latestPreview = correctedPreview
                    self.onPreviewTranscript?(correctedPreview)
                    self.publishHUD(
                        visualState: .recording(
                            triggerMode: self.activeTriggerMode ?? .holdToTalk,
                            showsHint: self.shouldShowHoldHint(for: self.activeTriggerMode ?? .holdToTalk)
                        ),
                        subtitle: correctedPreview.composedText,
                        level: max(self.latestAudioLevel, 0.45),
                        waveformLevels: self.latestWaveformLevels,
                        showsSubtitle: !correctedPreview.composedText.isEmpty
                    )
                }
            }
        }
    }

    private func stopPreviewLoop(resetWaveform: Bool = true) {
        previewTask?.cancel()
        previewTask = nil
        latestPreview = PreviewTranscript(confirmedText: "", unconfirmedText: "")
        if resetWaveform { latestWaveformLevels = Array(repeating: 0, count: 16) }
        onPreviewTranscript?(latestPreview)
    }

    private func discardVocabulary() {
        vocabularyTask?.cancel()
        vocabularyTask = nil
    }

    /// Capture first. Only an explicit destination choice can replace
    /// the application's matcher after recording has started.
    private func prepareVocabularyIfNeeded() {
        guard activeSessionID != nil, vocabularyTask == nil else { return }
        let settings = transcriptionConfiguration
        guard settings.currentVocabularyEnabled || !settings.vocabularyText.isEmpty ||
              settings.fillerWordPolicy == .remove else { return }
        let appID = activeTargetApplication?.bundleIdentifier
        vocabularyTask = Task.detached(priority: .utility) {
            guard !Task.isCancelled else { return nil }
            return VocabularyPostProcessor.proseEditor(configuration: settings, bundleIdentifier: appID)
        }
    }

    private func captionText(_ preview: PreviewTranscript, vocabulary: VocabularyPostProcessor.Editor?) -> String {
        let speech = preview.composedText
        // The start of an excerpt may have contained a comparison or other
        // reason to keep both values. Only resolve repairs on full previews.
        let editor = preview.isExcerpt ? vocabulary : speechEditor(for: speech, vocabulary: vocabulary)
        guard let editor, let matcher = personalizationStore.captionMatcher(
            for: activeTargetApplication?.bundleIdentifier, prepared: &shortcutPreparation
        ) else { return speech }
        return ShortcutExpansionService.caption(speech, matcher: matcher, editProse: editor)
    }

    private func speechEditor(
        for speech: String, vocabulary: VocabularyPostProcessor.Editor?
    ) -> VocabularyPostProcessor.Editor? {
        guard transcriptionConfiguration.resolveSpokenCorrections,
              ScribeSpokenCorrections.hasRepairCue(speech),
              let context = ScribeSpokenCorrections.Context(speech, excluding: SpokenLiteralSpans.ranges(in: speech))
        else { return vocabulary }
        return { prose in
            // Shortcut matches are fixed against the original speech.
            // Never join a repair across a protected span.
            guard let correction = ScribeSpokenCorrections(fragment: prose, context: context),
                  let resolved = try? correction.resolvedSpeech()
            else { return vocabulary?(prose) ?? prose }
            guard let edited = vocabulary?(resolved) else { return resolved }
            do {
                try correction.validate(edited)
                return edited
            } catch {
                return vocabulary?(prose) ?? prose
            }
        }
    }

    private func preparedVocabulary(for session: String) async -> VocabularyPostProcessor.Editor? {
        while activeSessionID == session {
            prepareVocabularyIfNeeded()
            guard let task = vocabularyTask else { return nil }
            let editor = await task.value
            // Edits during compilation revoke the old matcher. Recheck after
            // suspension before exposing even a provisional spelling.
            if vocabularyTask == task, activeSessionID == session { return editor }
        }
        return nil
    }

    private static func formatSeconds(_ seconds: TimeInterval) -> String {
        String(format: "%.3f", seconds)
    }

    private static func formatLevel(_ level: Double) -> String {
        String(format: "%.4f", level)
    }

    private static func durationBucket(_ seconds: TimeInterval) -> String {
        switch seconds {
        case ..<2:
            return "0-2s"
        case ..<10:
            return "2-10s"
        case ..<30:
            return "10-30s"
        default:
            return "30s+"
        }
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

    private static func analyticsSeconds(_ seconds: TimeInterval) -> Double {
        (max(seconds, 0) * 100).rounded() / 100
    }

    private static func analyticsMilliseconds(_ seconds: TimeInterval) -> Int {
        Int((max(seconds, 0) * 1000).rounded())
    }

    private static func analyticsErrorReason(for error: Error) -> String {
        switch error {
        case WhisperEngineError.emptyAudio:
            return "emptyAudio"
        case WhisperEngineError.noTranscript:
            return "noTranscript"
        case WhisperEngineError.contextInitializationFailed:
            return "contextInitializationFailed"
        case CadenceError.missingRequiredPermissions:
            return "permissions"
        case CadenceError.accessibilityPermissionMissing:
            return "accessibility"
        case CadenceError.audioInputUnavailable:
            return "audioInputUnavailable"
        case CadenceError.eventSourceUnavailable:
            return "eventSourceUnavailable"
        default:
            return "other"
        }
    }

    private func releaseVoiceSessionLease() {
        guard let voiceSessionLease else { return }
        sessionArbiter.release(voiceSessionLease)
        self.voiceSessionLease = nil
    }

    // Invalidate synchronously, before a suspended decoder can publish or type.
    // Keep the voice lease until the old audio consumer has drained.
    @discardableResult
    func cancelDictation(sessionID: String) -> Task<Void, Never>? {
        guard cancellableSessionID == sessionID else { return nil }
        if startingSessionID == sessionID {
            // Startup owns any in-flight acquisition and releases it on return.
            stopPendingStart()
            return nil
        }
        if waitingDestination != nil {
            keepPendingDictation()
            return nil
        }
        let listening = state == .listening
        activeSessionID = nil
        state = .finalizing
        if listening {
            activationFeedbackGate.handle(.cancelled)
            _ = audioCaptureService.stopCapture()
        }
        stopPreviewLoop()
        let ingestion = audioStream?.close(cancel: true) ?? finalizingIngestion
        audioStream = nil
        finalizingIngestion = nil
        ingestion?.cancel()
        analytics.track("dictation_cancelled", properties: [
            "sessionID": .string(sessionID),
            "trigger": .string(activeTriggerMode?.rawValue ?? "unknown")
        ])
        return Task {
            _ = await ingestion?.value
            await transcriptionEngine.cancelSession()
            releaseVoiceSessionLease()
            activeTriggerMode = nil
            activeTargetApplication = nil
            isClipboardOnlySession = false
            sessionStartedAt = nil
            state = .idle
            transitionToLogoIdle()
        }
    }

    private func sessionAnalyticsProperties(triggerMode: DictationTriggerMode) -> [String: AnalyticsValue] {
        [
            "sessionID": .string(activeSessionID ?? "unknown"),
            "trigger": .string(triggerMode.rawValue),
            "model": .string(transcriptionConfiguration.model.rawValue),
            "decoding": .string(transcriptionConfiguration.decodingMode.rawValue),
            "preset": .string(transcriptionConfiguration.decodingMode.qualityEventValue),
            "livePreviewEnabled": .bool(transcriptionConfiguration.livePreviewEnabled),
            "tapStopsOnNextKeyPress": .bool(transcriptionConfiguration.tapStopsOnNextKeyPress),
            "appAwarePolishingEnabled": .bool(transcriptionConfiguration.appAwarePolishingEnabled),
            "appAwarePolishProfile": .string(AppAwareTextPolisher.profile(for: activeTargetApplication).rawValue)
        ]
    }

    private func clearActiveTargetCapture() {
        leftStartingApp = false
        pinnedFieldIsCurrent = nil
        selectionPin = nil
        caretRecovery = nil
        returnPhraseAtStart = nil
        clipboardGenerationAtStart = nil
        guard let capture = activeTargetCapture else { return }
        activeTargetCapture = nil
        onTargetClear?(capture.id)
    }

    private static func shouldTrackAbandonment(for error: Error) -> Bool {
        switch error {
        case WhisperEngineError.emptyAudio, WhisperEngineError.noTranscript:
            return true
        default:
            return false
        }
    }

    private static func makeAnalyticsSessionID() -> String {
        UUID().uuidString.lowercased()
    }

    private static func wordsPerMinute(wordCount: Int, speechSeconds: TimeInterval) -> Double {
        guard wordCount > 0, speechSeconds > 0 else { return 0 }
        return (Double(wordCount) / speechSeconds) * 60
    }

    private func shouldShowHoldHint(for triggerMode: DictationTriggerMode) -> Bool {
        guard triggerMode == .holdToTalk else { return false }
        return hintDefaults.integer(forKey: "Cadence.holdHintRecordingCount") < PreviewTuning.holdHintCutoff
    }

    private func incrementSuccessfulRecordingCount() {
        let key = "Cadence.holdHintRecordingCount"
        let count = hintDefaults.integer(forKey: key)
        hintDefaults.set(count + 1, forKey: key)
    }

    private func checkAndShowDragTooltip() {
        let countKey = "Cadence.holdHintRecordingCount"
        let count = hintDefaults.integer(forKey: countKey)
        hudController.showDragTooltipIfEligible(successfulDictationCount: count)
    }

    private func humanizedHUDMessage(for raw: String) -> String {
        if raw == CadenceError.selectionMoved.localizedDescription ||
            raw == CadenceError.partialDictation.localizedDescription ||
            raw == CadenceError.audioInputUnavailable.localizedDescription ||
            raw == CadenceError.insertionInterrupted.localizedDescription ||
            raw == CadenceError.returnSkipped.localizedDescription ||
            raw == CadenceError.clipboardChanged.localizedDescription ||
            raw == CadenceError.fieldVerificationFailed.localizedDescription ||
            raw == CadenceError.secureDictationTarget.localizedDescription { return raw }
        let message = raw.lowercased()
        if message.contains("whisper did not return any transcript text") ||
            message.contains("no transcript") ||
            message.contains("no speech audio was captured") ||
            message.contains("empty audio") {
            return "No voice detected — try again"
        }
        if message.contains("transcription backend unavailable") ||
            message.contains("loading transcription backend") {
            return "Getting speech recognition ready…"
        }
        if message.contains("audio capture fell behind") {
            return "Audio was interrupted — record again"
        }
        if message.contains("microphone") {
            return "Microphone access is needed"
        }
        if message.contains("clipboard") || message.contains("copy the dictation") {
            return "Couldn’t copy that — try again"
        }
        if message.contains("applicationtargetauthorityerror") ||
            message.contains("no external target") ||
            message.contains("target changed") {
            return "The destination changed — try again"
        }
        if message.contains("permission") {
            return "Cadence needs permission to continue"
        }
        return "Couldn’t finish that — try again"
    }

    static func updatedWaveformLevels(
        previous: [Double],
        samples: [Float],
        sensitivity: Double
    ) -> [Double] {
        let barCount = 16
        var history = Array(previous.suffix(barCount))
        if history.count < barCount {
            history.insert(
                contentsOf: Array(repeating: 0, count: barCount - history.count),
                at: 0
            )
        }
        history.removeFirst()
        history.append(waveformLevel(from: samples, sensitivity: sensitivity))
        return history
    }

    static func waveformLevel(from samples: [Float], sensitivity: Double) -> Double {
        guard !samples.isEmpty else { return 0 }
        let sanitizedSensitivity = sanitizedWaveformSensitivity(sensitivity)
        var absoluteSum = 0.0
        var peak = 0.0
        for sample in samples {
            let magnitude = abs(Double(sample))
            absoluteSum += magnitude
            peak = max(peak, magnitude)
        }
        let average = absoluteSum / Double(samples.count)

        // A calm sensitivity should still communicate the cadence of speech.
        // The slider adjusts the gain above a visible floor instead of
        // multiplying the signal toward zero. A small peak contribution keeps
        // consonants and transients livelier than steady vowels.
        let envelope = sqrt(average) * 0.82 + sqrt(peak) * 0.18
        let gain = 2.2 + 1.8 * sanitizedSensitivity
        return min(1, envelope * gain)
    }

    private static func sanitizedWaveformSensitivity(_ sensitivity: Double) -> Double {
        min(1.6, max(0.1, sensitivity))
    }
}

/// A review-only continuation shares the local decoder under the voice lease.
/// It has no editor target, command interpreter, archive or provider reference.
@MainActor
final class DictationEndingRecorder: ObservableObject {
    enum Phase: Equatable {
        case idle, starting, recording, processing, cancelling
        case review(String, interrupted: Bool)
        case failed(String)
    }

    var onRecordingChanged: ((Bool) -> Void)?
    var onCaptureOwnershipChanged: ((DictationEndingRecorder, Bool) -> Void)?
    func discardIfSourceExpired() {
        if !isCurrent() { discard() }
    }
    @Published private(set) var phase: Phase = .idle {
        didSet {
            let owned = oldValue == .starting || oldValue == .recording
            let owns = phase == .starting || phase == .recording
            if owned != owns { onCaptureOwnershipChanged?(self, owns) }
            if (oldValue == .recording) != (phase == .recording) {
                onRecordingChanged?(phase == .recording)
            }
        }
    }
    private let capture: AudioCaptureServing
    private let engine: TranscriptionEngine
    private let arbiter: VoiceSessionArbiter
    private let permissions: any DictationPermissionsServing
    private let isCurrent: @MainActor () -> Bool
    private var lease: VoiceSessionLease?
    private var stream: SpeechAudioStream?
    private var preparation: Task<Void, Never>?
    // The audio lease ends before review. Keep only its ID so controls
    // from a previous review cannot consume a later, identical take.
    private(set) var takeID: UUID?

    init(capture: AudioCaptureServing, engine: TranscriptionEngine, arbiter: VoiceSessionArbiter,
         permissions: any DictationPermissionsServing, isCurrent: @escaping @MainActor () -> Bool) {
        self.capture = capture
        self.engine = engine
        self.arbiter = arbiter
        self.permissions = permissions
        self.isCurrent = isCurrent
    }

    func start() {
        guard lease == nil, takeID == nil, isCurrent() else { return }
        guard permissions.snapshot().microphoneGranted else {
            phase = .failed("Enable microphone access before recording an ending.")
            return
        }
        do { lease = try arbiter.acquire(for: .dictation) }
        catch {
            phase = .failed("Finish the active recording first.")
            return
        }
        takeID = lease?.id
        phase = .starting
        preparation = Task { [self] in
            defer { preparation = nil }
            do {
                guard phase == .starting, isCurrent() else { throw CancellationError() }
                try await engine.startSession()
                guard phase == .starting, isCurrent() else { throw CancellationError() }
                guard permissions.snapshot().microphoneGranted else {
                    await engine.cancelSession()
                    finish(.failed("Microphone access changed. Your copy is unchanged."))
                    return
                }
                let audio = SpeechAudioStream(engine: engine) { _, _ in }
                stream = audio
                try audio.start(capture) { [weak self] active in
                    guard let self, self.stream === active else { return }
                    self.stop()
                }
                phase = .recording
            } catch {
                if let stream {
                    _ = capture.stopCapture()
                    _ = await stream.close(cancel: true).value
                    self.stream = nil
                }
                await engine.cancelSession()
                finish(.failed("Couldn’t start recording. Your copy is unchanged."))
            }
        }
    }

    func stop() {
        guard phase == .recording, let stream else { return }
        guard isCurrent(), permissions.snapshot().microphoneGranted else {
            discard()
            return
        }
        phase = .processing
        self.stream = nil
        let metrics = capture.stopCapture()
        let drain = stream.close(cancel: false)
        let interrupted = stream.wasInterrupted
        Task {
            do {
                guard await drain.value, phase == .processing, isCurrent() else { throw CancellationError() }
                guard permissions.snapshot().microphoneGranted else {
                    await engine.cancelSession()
                    finish(.failed("Microphone access changed. Your copy is unchanged."))
                    return
                }
                let words = try await engine.finishSession(metrics: metrics).cleanedText
                    .trimmingCharacters(in: .whitespacesAndNewlines)
                // A completed decoder may return after access was withdrawn.
                guard permissions.snapshot().microphoneGranted else {
                    finish(.failed("Microphone access changed. Your copy is unchanged."))
                    return
                }
                guard !words.isEmpty else { throw WhisperEngineError.noTranscript }
                finish(.review(words, interrupted: interrupted))
            } catch {
                await engine.cancelSession()
                finish(.failed("Couldn’t transcribe the ending. Your copy is unchanged."))
            }
        }
    }

    func discard(takeID expected: UUID) {
        guard takeID == expected else { return }
        discard()
    }

    func discard() {
        takeID = nil
        guard lease != nil else { phase = .idle; return }
        phase = .cancelling
        preparation?.cancel()
        // Starting and processing already own cleanup. Keep the lease until
        // the outstanding operation finishes so it cannot cancel a successor.
        guard let stream else { return }
        self.stream = nil
        _ = capture.stopCapture()
        let drain = stream.close(cancel: true)
        Task {
            _ = await drain.value
            await engine.cancelSession()
            finish(.idle)
        }
    }

    /// Consume the reviewed ending before exposing its result to SwiftUI.
    /// The source transcript and command interpreter never receive a write.
    func appendReviewedEnding(takeID expected: UUID, to draft: String) -> String? {
        guard takeID == expected, case .review(let words, _) = phase else { return nil }
        guard isCurrent() else {
            discard(takeID: expected)
            return nil
        }
        let separator = draft.isEmpty || draft.last?.isWhitespace == true ? "" : " "
        let updated = draft + separator + words
        takeID = nil
        phase = .idle
        return updated
    }

    private func finish(_ result: Phase) {
        let next: Phase = phase == .cancelling || !isCurrent() ? .idle : result
        if case .review = next { takeID = lease?.id } else { takeID = nil }
        if let lease { arbiter.release(lease) }
        lease = nil
        phase = next
    }
}
