import Foundation
import OSLog

private let scribeLogger = Logger(
    subsystem: Bundle.main.bundleIdentifier ?? "Cadence",
    category: "Scribe"
)

private final class ScribeGenerationRace: @unchecked Sendable {
    private let lock = NSLock()
    private var continuation: CheckedContinuation<ScribeResult, Error>?
    private var providerTask: Task<Void, Never>?
    private var timeoutTask: Task<Void, Never>?
    private var isResolved = false
    private var terminalResult: Result<ScribeResult, Error>?

    /// Cancellation can win before the continuation or child handles exist.
    /// Do not start work for a caller that has already received its outcome.
    func install(_ continuation: CheckedContinuation<ScribeResult, Error>) -> Bool {
        let completed = lock.withLock { () -> Result<ScribeResult, Error>? in
            if let terminalResult {
                self.terminalResult = nil
                return terminalResult
            }
            self.continuation = continuation
            return nil
        }
        if let completed {
            continuation.resume(with: completed)
            return false
        }
        return true
    }

    var canDispatch: Bool { lock.withLock { !isResolved } }

    func installTasks(provider: Task<Void, Never>, timeout: Task<Void, Never>) {
        let shouldCancel = lock.withLock { () -> Bool in
            guard !isResolved else { return true }
            providerTask = provider
            timeoutTask = timeout
            return false
        }
        if shouldCancel {
            provider.cancel()
            timeout.cancel()
        }
    }

    func resolve(_ proposed: Result<ScribeResult, Error>, before deadline: ContinuousClock.Instant? = nil) {
        var result = proposed
        let state = lock.withLock { () -> (
            CheckedContinuation<ScribeResult, Error>?,
            Task<Void, Never>?,
            Task<Void, Never>?
        ) in
            guard !isResolved else { return (nil, nil, nil) }
            // Timer and provider jobs can be delayed independently. Check the
            // clock under the lock that decides which result reaches the caller.
            if let deadline, .now >= deadline { result = .failure(ScribeProviderError.timedOut) }
            isResolved = true
            if continuation == nil { terminalResult = result }
            let state = (continuation, providerTask, timeoutTask)
            continuation = nil
            providerTask = nil
            timeoutTask = nil
            return state
        }
        guard let continuation = state.0 else { return }
        state.1?.cancel()
        state.2?.cancel()
        continuation.resume(with: result)
    }

    func cancel() {
        resolve(.failure(CancellationError()))
    }
}

enum ScribeCoordinatorError: Error, Equatable, Sendable {
    case invalidState
    case insertionAlreadyCompleted
}

enum ScribeSessionFailure: Equatable, Sendable {
    case provider(ScribeProviderError)
    case context(ScribeContextError)
    case voiceSessionBusy(VoiceSessionKind)
    case transcriptionEmpty
    case noMicrophoneSignal
    case captureInterrupted
    case transcription
    case literalRepair
    case missingSource
    case missingConversationSource
    case capability(ScribeProviderCapabilityRejection)
    case recipientRestriction
    case refinementUnchanged
    case refinementFactsChanged
    case comparisonUnavailable
    case revisionUnavailable
    case figuresUnavailable
    case correctionUnavailable
    case spokenCorrectionMismatch
    case selectedTextUnchanged
    case memoryUnavailable
    case memoryAmbiguous
    case persistentMemoryUnavailable
}

/// A screen-context retry may only derive from one live, local-provider
/// review. Holding this value does not authorize capture or provider egress.
struct ScribeScreenContextReviewCandidate: Sendable {
    let request: ScribeRequest
    let capture: ScribeContextSnapshot
    let providerAction: ScribeProviderActionSnapshot
}

@MainActor
final class ScribeCoordinator {
    nonisolated static let defaultGenerationTimeout: Duration = .seconds(30)

    var onStateChange: ((ScribeSessionState) -> Void)?
    var onAudioLevel: ((Double, HUDWaveformEnvelope?) -> Void)?

    // One request can publish many review versions, including an Undo to
    // identical text. Queue UI actions against a publication, never its text.
    private(set) var presentationRevision: UInt64 = 0
    private(set) var state = ScribeSessionState.idle {
        didSet {
            presentationRevision &+= 1
            memoryDisplayExpiry?.cancel()
            memoryDisplayExpiry = nil
            displayBudget = nil
            if case let .memoryNotice(notice) = state, let lifetime = notice.lifetime {
                // Retention can last weeks. A notice exposing fact text
                // needs a much shorter, independent display lifetime.
                let deadline = notice.isPausedDraft ? lifetime.expiresAt
                    : min(lifetime.expiresAt, Date.now.addingTimeInterval(120))
                scheduleMemoryDisplayExpiry(at: deadline, requestID: notice.requestID)
            }
            if case .reviewing = state {
                scheduleFactExpiryCheck()
                if let comparison, !canCompare(comparison.versionID, source: comparison.source) {
                    self.comparison = nil
                }
            } else {
                comparison = nil
            }
            onStateChange?(state)
            finishPerformanceIfTerminal(state)
        }
    }
    private(set) var literalTranscript: String?
    enum RecordingMode { case writing, wordsOnly, savedMemory }
    private var recordingMode: RecordingMode = .writing
    var isTranscriptOnly: Bool { recordingMode == .wordsOnly }
    var isRecordingMemoryCommand: Bool { recordingMode == .savedMemory }
    private(set) var reviewedResult: ScribeResult? {
        didSet { cachedFactWarnings = nil }
    }
    private(set) var failure: ScribeSessionFailure?
    // This delay belongs only to the failed request. Expiry updates visible
    // controls without replaying the request or publishing a session event.
    var onProviderRetryAvailable: (() -> Void)?
    private var retryWake: Task<Void, Never>?
    private(set) var providerRetryDeadline: ContinuousClock.Instant?
    private func cancelProviderRetryWake() {
        retryWake?.cancel()
        retryWake = nil
        providerRetryDeadline = nil
    }

    private(set) var providerFailure: ScribeProviderFailure? {
        didSet {
            cancelProviderRetryWake()
            guard let providerFailure, providerFailure.retryDisposition == .manualAfterWait,
                  let delay = providerFailure.retryAfterSeconds, delay > 0 else { return }
            let deadline = ContinuousClock.now.advanced(by: .seconds(min(delay, 86_400)))
            providerRetryDeadline = deadline
            retryWake = Task { @MainActor [weak self] in
                do { try await Task.sleep(until: deadline, clock: .continuous) }
                catch { return }
                guard let self, !Task.isCancelled, self.providerRetryDeadline == deadline else { return }
                self.providerRetryDeadline = nil
                self.retryWake = nil
                guard case .provider = self.failure, self.canRetryGeneration else { return }
                self.onProviderRetryAvailable?()
            }
        }
    }
    var waitingForProviderRetry: Bool {
        guard let providerRetryDeadline else { return false }
        return ContinuousClock.now < providerRetryDeadline
    }
    private(set) var activeRequestID: UUID?
    private(set) var resolvedEnvironment: ResolvedWritingEnvironment?
    private(set) var resolvedGuidance: ResolvedScribeGuidance?
    private(set) var exactLiterals: [ScribeExactLiteral] = []
    var canRetryGeneration: Bool {
        guard activeProviderAction != nil else { return false }
        // Regenerating from the initial speech starts a new revision store.
        // Preserve both sides of Undo, even after returning to version one.
        if let session = draftRevisionSession {
            guard session.versions.count == 1, session.currentVersion.source == .originalGeneration else { return false }
        }
        if let providerFailure {
            switch providerFailure.retryDisposition {
            case .manualNow, .manualAfterWait:
                guard !waitingForProviderRetry, providerFailure.category != .balanceRequired else { return false }
            case .none, .reconnect, .updateCadence, .changeConfiguration:
                return false
            }
        }
        guard activeRequest != nil, !isRefining, lastRefinementInstruction == nil,
              !isSelectedTextSourceExcluded, !insertionOutcomeUncertain else { return false }
        switch failure {
        case .provider(let error) where !error.permitsUnchangedRetry:
            return false
        case .missingSource, .missingConversationSource, .memoryAmbiguous, .capability(.inputTooLarge), .capability(.unsupportedModality), .capability(.unsupportedTask):
            return false
        default:
            return true
        }
    }
    var targetDisplayName: String? { activeCapture?.applicationTarget.displayName }
    var cursorCopyReason: ScribeCursorCopyReason? {
        guard let activeCapture, !insertionOutcomeUncertain else { return nil }
        switch state {
        case .reviewing, .insertionRecovery: break
        case .failed where literalRecoveryTranscript?.isEmpty == false: break
        default: return nil
        }
        return contextService.cursorCopyReason(for: activeCapture)
    }
    var usesSelectedTextContext: Bool { activeSelectedTextSnapshot != nil }
    var sessionMemoryReviewStatus: String? {
        sessionFactsReviewSource?.status
    }
    // Keep only advisory indices and categories across presentation refreshes.
    // Rebuild permissions, provenance and version controls on every read.
    private var cachedFactWarnings: [Int: ScribeSpokenCorrections.FactReviewReason]?

    var sessionFactsReviewSource: ScribeSessionFactsReviewSource? {
        guard let reviewedResult else { return nil }
        let session = activeMemoryDraftFacts
        let saved = activePersistentDraftFacts
        let texts = (session?.texts ?? []) + (saved?.texts ?? [])
        guard !texts.isEmpty else { return nil }
        let kind: ScribeSessionFactsReviewSource.Kind
        if session != nil, saved != nil { kind = .mixed }
        else if saved != nil { kind = .saved }
        else { kind = .session }
        let warnings = cachedFactWarnings
            ?? ScribeSpokenCorrections.factReviewReasons(texts, draft: reviewedResult.text)
        cachedFactWarnings = warnings
        return .init(
            id: reviewedResult.requestID, facts: texts,
            recordIDs: (session?.recordIDs ?? []) + (saved?.recordIDs ?? []),
            kind: kind, reviewReasons: warnings, versionID: draftRevisionSession?.currentVersion.id,
            providerAvailable: activeProviderAction != nil && !insertionOutcomeUncertain,
            retainedVersionIDs: draftRevisionSession?.versions.map(\.id) ?? [],
            details: (session?.details ?? [:]).merging(saved?.details ?? [:]) { first, _ in first }
        )
    }
    var selectedTextSourceProvenance: ComposeGroundedSourceProvenance? { activeSelectedTextCompilation?.provenance }
    private(set) var isSelectedTextSourceExcluded = false
    private var isSelectedTextRewriteAction = false
    private var isRefreshingSelectedSource = false
    var selectedTextReviewSource: ScribeSelectedTextReviewSource? {
        guard reviewedResult != nil, let snapshot = activeSelectedTextSnapshot,
              let provenance = activeSelectedTextCompilation?.provenance,
              provenance.sourceSnapshotID == snapshot.id else { return nil }
        return .init(id: snapshot.id, text: snapshot.selectedText,
                     includedUTF8Bytes: provenance.includedUTF8Bytes, isExcluded: isSelectedTextSourceExcluded,
                     isUnchanged: failure == .selectedTextUnchanged)
    }
    /// In a contextual rewrite the recording is an instruction, not an
    /// alternative draft. Never promote it into replacement text on failure.
    var literalRecoveryTranscript: String? {
        isSelectedTextRewriteAction || isPersistentMemoryCommandAction ? nil : literalTranscript
    }
    var selectedTextContextStatus: String? {
        selectedTextReviewSource?.status ?? (usesSelectedTextContext ? "Selected text · This Mac" : nil)
    }

    func excludeSelectedTextSource(id: UUID) {
        guard permitsSelectedSourceManagement, let result = reviewedResult, activeSelectedTextSnapshot?.id == id,
              !isSelectedTextSourceExcluded, ensureSelectedTextAuthorization() else { return }
        cancelOutstandingGeneration()
        isSelectedTextSourceExcluded = true
        // Keep old source attribution and its draft visible. Exclusion is not
        // permission revocation; the latter still clears every derivative.
        state = .reviewing(result)
    }

    func canInspectSelectedTextSource(id: UUID) -> Bool {
        guard permitsSelectedSourceManagement, reviewedResult != nil, activeSelectedTextSnapshot?.id == id else { return false }
        return ensureSelectedTextAuthorization()
    }

    func previewSelectedTextSource(id: UUID, kind: ComposeReviewPreview.Kind) async -> ComposeReviewPreview? {
        guard let capture = activeCapture, let snapshot = activeSelectedTextSnapshot,
              snapshot.id == id, snapshot.target.source.captureID == capture.id,
              let provider = activeProviderAction, provider.destination == .legacyLocal else { return nil }
        func current() -> Bool {
            guard !Task.isCancelled, case .reviewing = state, !isSelectedTextSourceExcluded,
                  !insertionOutcomeUncertain, activeCapture == capture,
                  activeRequestID == snapshot.target.action.actionID,
                  activeProviderAction?.actionIdentity == provider.actionIdentity,
                  activeProviderAction?.destination == .legacyLocal,
                  selectedTextReviewSource?.id == id, canInspectSelectedTextSource(id: id) else { return false }
            return (try? contextService.verifyTargetAllowingComposeReviewFocus(for: capture)) == true
        }
        guard current(), let preview = await selectedTextContext?.preview(kind, for: snapshot),
              preview.kind == kind, current() else { return nil }
        return preview
    }

    private var permitsSelectedSourceManagement: Bool {
        switch state {
        case .reviewing, .insertionRecovery, .generating, .generatingSlow: return true
        default: return false
        }
    }
    var isRefining: Bool { refinementAction != nil }
    var cloudRefinementPreview: ScribeCloudRefinementPreview? { refinementAction?.pending?.preview }

    var requiresCloudRefinementReview: Bool {
        guard let action = activeProviderAction, ScribeDraftRefinementPolicy.canReviewCloudEdit(action),
              let session = draftRevisionSession, session.origin.providerActionIdentity == action.actionIdentity,
              let request = activeRequest, request.intent == .compose, request.id == session.origin.actionID,
              request.context == nil, !isTranscriptOnly, !isPersistentMemoryCommandAction,
              !isSelectedTextRewriteAction, !usesSelectedTextContext,
              activePersistentDraftFacts == nil, activeMemoryDraftFacts == nil,
              session.versions.first?.source != .originalTranscript else { return false }
        return true
    }

    var canRefineReviewedDraft: Bool {
        guard retiringRecording == nil, isReviewingDraft, !isStarting, !isRefining,
              !insertionOutcomeUncertain,
              reviewedResult != nil, activeRequest != nil, draftRevisionSession != nil,
              activeProviderAction?.destination == .legacyLocal || requiresCloudRefinementReview,
              activeSelectedTextSnapshot == nil,
              activeMemoryDraftFacts == nil else { return false }
        return true
    }
    var revisionNavigation: ScribeDraftRevisionSession.Navigation? {
        guard isReviewingDraft, !isRefining, !insertionOutcomeUncertain,
              let session = draftRevisionSession, session.versions.count > 1,
              session.origin.actionID == activeRequestID, session.origin.captureID == activeCapture?.id,
              let result = reviewedResult, result.requestID == session.origin.actionID,
              session.currentVersion.text.utf8.elementsEqual(result.text.utf8) else { return nil }
        return session.navigation
    }
    var canUndoRefinement: Bool { revisionNavigation?.previous != nil }
    private(set) var comparison: ScribeDraftComparison?
    // A recovered result may be edited like a draft. Its original recording
    // and recovery command must never become selectable versions.
    private var permitsVersionReview: Bool {
        !isPersistentMemoryCommandAction || (activeRequest?.intent == .compose
            && activeRequest?.id == reviewedResult?.requestID
            && draftRevisionSession?.originalSpokenRequest.isEmpty == true)
    }

    var comparisonOptions: ScribeDraftComparison.Options? {
        guard case .reviewing(let result) = state, !isRefining, !insertionOutcomeUncertain,
              !usesSelectedTextContext, permitsVersionReview,
              let session = draftRevisionSession, session.origin.actionID == result.requestID,
              session.origin.captureID == activeCapture?.id,
              session.currentVersion.text.utf8.elementsEqual(result.text.utf8) else { return nil }
        let hasTranscript = literalRecoveryTranscript.map {
            !$0.isEmpty && $0.utf8.elementsEqual(session.originalSpokenRequest.utf8)
                && !$0.utf8.elementsEqual(result.text.utf8)
        } ?? false
        guard canUndoRefinement || hasTranscript else { return nil }
        return .init(versionID: session.currentVersion.id, hasPrevious: canUndoRefinement,
                     hasTranscript: hasTranscript,
                     olderDrafts: session.versions.prefix(session.currentVersionIndex).dropLast().reversed().map {
                         .init(id: $0.id, number: $0.ordinal + 1, source: $0.source)
                     })
    }

    private func canCompare(_ id: UUID, source: ScribeDraftComparison.Source) -> Bool {
        guard let options = comparisonOptions else { return false }
        return options.versionID == id && options.allows(source)
    }

    func toggleComparison(versionID: UUID, source: ScribeDraftComparison.Source = .previous) {
        guard canCompare(versionID, source: source), ensureMemoryDraftAuthorization(),
              let session = draftRevisionSession else { return }
        comparison = comparison?.source == source ? nil
            : ScribeDraftComparison(session: session, versionID: versionID, source: source)
    }

    var refinementUnavailableReason: String? {
        if recordingMode == .savedMemory {
            return "Recovered locally. You can edit, copy or insert this draft without a writing model."
        }
        if usesSelectedTextContext { return "To revise selected text again, select it and start a new Compose request." }
        if activeMemoryDraftFacts != nil {
            return "Use Edit to change this draft locally. Voice refinement is unavailable for session facts."
        }
        if activeProviderAction?.destination == .legacyLocal || requiresCloudRefinementReview { return nil }
        return ScribeDraftRefinementPolicy.unavailableCloudMessage
    }
    private(set) var lastRefinementInstruction: String?
    private(set) var draftRevisionSession: ScribeDraftRevisionSession?

    private struct PendingCloudEdit {
        let request: ScribeDraftRefinementRequest
        let preview: ScribeCloudRefinementPreview
        let generation: Int
    }

    private struct RefinementAction {
        let id: UUID
        let session: ScribeDraftRevisionSession
        let providerAction: ScribeProviderActionSnapshot
        var token: ScribeDraftRevisionToken?
        var pending: PendingCloudEdit?
    }
    private var refinementAction: RefinementAction?
    private var failedRefinement: ScribeDraftRefinementRequest?

    var refinementRetryID: UUID? {
        guard case .reviewing(let result) = state, result == reviewedResult,
              canRefineReviewedDraft, let failed = failedRefinement,
              let session = draftRevisionSession, session.id == failed.token.sessionID,
              session.currentVersion.id == failed.token.baseVersionID,
              result.text.utf8.elementsEqual(failed.baseDraft.utf8) else { return nil }
        return failed.token.id
    }

    /// Replay only the failed local writing stage. The frozen request includes
    /// normalized literals and restrictions, never audio or a rejected output.
    func retryRefinement(id: UUID) async {
        guard refinementRetryID == id, let failed = failedRefinement,
              let session = draftRevisionSession, let providerAction = activeProviderAction,
              providerAction.destination == .legacyLocal,
              (try? validateRevisionOrigin(session.origin)) != nil else { return }
        guard let token = try? draftRevisionStore.beginRevision(
            sessionID: session.id, origin: session.origin, baseVersionID: session.currentVersion.id,
            revisionUtterance: failed.token.instruction.utterance
        ) else { return }
        let request = ScribeDraftRefinementRequest(
            token: token, baseDraft: failed.baseDraft, exactLiterals: failed.exactLiterals,
            recipientRestrictions: failed.recipientRestrictions, protectedText: failed.protectedText,
            writingDefaults: failed.writingDefaults
        )
        cancelOutstandingGeneration()
        let expectedGeneration = generation
        let action = RefinementAction(id: UUID(), session: session, providerAction: providerAction, token: token)
        refinementAction = action
        comparison = nil
        failure = nil
        providerFailure = nil
        noteGenerationAttempt(retry: true)
        state = .generating(requestID: session.origin.actionID)
        guard generation == expectedGeneration, refinementAction?.id == action.id else { return }
        await startRefinementGeneration(request, action: action, generation: expectedGeneration, retry: true)
    }
    private var draftRevisionStore = ScribeDraftRevisionStore()
    private var revisionLiterals: [UUID: [ScribeExactLiteral]] = [:]

    private var isReviewingDraft: Bool {
        switch state {
        case .reviewing, .insertionRecovery: return true
        default: return false
        }
    }

    private let audioCaptureService: AudioCaptureServing
    private let recordingPermissions: (any DictationPermissionsServing)?
    private let transcriptionEngine: TranscriptionEngine
    private let providerActionResolver: @MainActor () async throws -> ScribeProviderActionSnapshot
    private let contextService: ScribeContextServing
    private let selectedTextContext: (any ComposeSelectedTextContextServing)?
    private var sessionMemoryContext: (any ComposeSessionMemoryContextServing)?
    private var persistentMemoryContext: (any ComposePersistentMemoryContextServing)?
    private let sessionArbiter: VoiceSessionArbiter
    private let personalizationStore: PersonalizationStore
    private var shortcutPreparation: PersonalizationStore.ShortcutPreparation?
    private let generationTimeout: Duration
    private let generationSoftWait: Duration
    private let noSpeechFeedbackDuration: Duration
    private let environmentRecognizer: WritingEnvironmentRecognizer
    private let applicationGuidanceResolver: @MainActor (
        ApplicationTargetCapture,
        TargetRecognitionSignature?
    ) -> ResolvedScribeGuidance?
    private let writingEnvironmentPreferences: () -> WritingEnvironmentPreferenceLoadResult
    private let adaptationEnabled: () -> Bool
    private let globalWritingDefaults: () -> ComposeGlobalWritingDefaults
    private let applicationWritingDefaults: @MainActor (ApplicationTargetCapture) -> [ComposeWritingPreferenceValue]
    private var projectChoices: ComposeStyleChoices?
    var usesProjectStyle: Bool { projectChoices != nil }
    var projectStyleNotice: String? {
        guard let projectChoices else { return nil }
        return "Project style selected · " + projectChoices.summary + " · Spoken directions take priority"
    }
    private var activeWritingDefaults: [ComposeWritingPreferenceValue] = []
    private let providerDispatchAuthorization: @MainActor (ScribeProviderActionSnapshot) async -> Bool
    /// Optional diagnostics only. Retries do not extend a finished sample.
    /// Total duration through insertion includes speaking and review dwell;
    /// only suitable stage intervals can measure application overhead.
    private let performanceRecorder: ScribePerformanceRecorder?
    private var localTextConfiguration: TranscriptionConfiguration

    private var activeCapture: ScribeContextSnapshot?
    private var activeSelectedTextSnapshot: ComposeContextSnapshot?
    private var activeSelectedTextCompilation: ComposeGroundedCompilation?
    // Once a draft fails the correction check, a network failure on the
    // repair attempt must not send the next retry back to superseded terms.
    // Store only the policy choice, never the rejected model output.
    private var needsCorrectionRepair = false
    private var retryPreparation: Int?
    private var activeRequest: ScribeRequest? {
        didSet { needsCorrectionRepair = false }
    }
    private var activeProviderRequest: ScribeProviderRequest?
    private var activeProviderAction: ScribeProviderActionSnapshot?
    private var displayBudget: ComposeMemoryDeadline?
    private var factBudget: ComposeMemoryDeadline?
    private var factExpiryCheck: Task<Void, Never>?
    private var memoryDisplayExpiry: Task<Void, Never>?
    private var activeMemoryDraftFacts: ComposeSessionMemoryDraftFacts? {
        didSet { cachedFactWarnings = nil }
    }
    private var activePersistentDraftFacts: ComposeSessionMemoryDraftFacts? {
        didSet { cachedFactWarnings = nil }
    }
    private var activePersistentMemoryProposal: ScribePersistentMemorySaveProposal?
    private var activePersistentForgetProposal: ScribePersistentMemoryForgetProposal?
    private var isPersistentMemoryCommandAction = false
    private var memoryDraftSnapshotResolved = false
    private var persistentDraftSnapshotResolved = false
    private var memoryExcludedActionID: UUID?
    private var memoryExclusionBaseline: ComposeSessionMemoryDraftFacts?
    private var persistentExclusionBaseline: ComposeSessionMemoryDraftFacts?
    private var memoryExcludedRecordIDs: Set<UUID> = []
    private var voiceLease: VoiceSessionLease?
    private var generationTask: Task<Void, Never>?
    private var softWaitTask: Task<Void, Never>?
    private var generation = 0
    /// Monotonic local revisions make an action and each provider attempt
    /// unambiguous even when a transport returns an old request ID.
    private var actionRevision = 0
    private var attemptRevision = 0
    private(set) var diagnosticAttempt: ScribeDiagnosticAttempt = .notApplicable

    private func noteGenerationAttempt(retry: Bool) {
        if !retry { diagnosticAttempt = .first }
        else { diagnosticAttempt = diagnosticAttempt == .second || diagnosticAttempt == .thirdOrLater ? .thirdOrLater : .second }
    }
    private(set) var activeAttemptID: UUID?
    private var insertionCompleted = false
    private var insertionAttemptID: UUID?
    private(set) var insertionOutcomeUncertain = false
    struct UnsentRecovery: Equatable, Sendable {
        let id: UUID
        let postedUTF16: Int
        let usedOriginalWords: Bool
        let requestID: UUID
        let versionID: UUID?
    }
    private(set) var unsentRecovery: UnsentRecovery?
    private var authorizedContextPostID: UUID?
    private var audioStream: SpeechAudioStream?
    private var isStarting = false
    private(set) var isPreparingPausedReview = false
    var onTargetPin: ((ApplicationTargetCapture, String?) -> Void)?
    var onTargetClear: ((UUID) -> Void)?

    init(
        audioCaptureService: AudioCaptureServing,
        recordingPermissions: (any DictationPermissionsServing)? = nil,
        transcriptionEngine: TranscriptionEngine,
        provider: any ScribeProvider,
        providerResolver: (() throws -> any ScribeProvider)? = nil,
        providerActionResolver: (@MainActor () async throws -> ScribeProviderActionSnapshot)? = nil,
        contextService: ScribeContextServing,
        sessionArbiter: VoiceSessionArbiter,
        selectedTextContext: (any ComposeSelectedTextContextServing)? = nil,
        personalizationStore: PersonalizationStore = PersonalizationStore(),
        environmentRecognizer: WritingEnvironmentRecognizer = WritingEnvironmentRecognizer(),
        applicationGuidanceResolver: @escaping @MainActor (
            ApplicationTargetCapture,
            TargetRecognitionSignature?
        ) -> ResolvedScribeGuidance? = { _, _ in nil },
        writingEnvironmentPreferences: @escaping () -> WritingEnvironmentPreferenceLoadResult = { .absent },
        globalWritingDefaults: @escaping () -> ComposeGlobalWritingDefaults = { .init() },
        applicationWritingDefaults: @escaping @MainActor (ApplicationTargetCapture) -> [ComposeWritingPreferenceValue] = { _ in [] },
        adaptationEnabled: @escaping () -> Bool = { true },
        providerDispatchAuthorization: @escaping @MainActor (ScribeProviderActionSnapshot) async -> Bool = { _ in true },
        performanceRecorder: ScribePerformanceRecorder? = nil,
        transcriptionConfiguration: TranscriptionConfiguration = TranscriptionConfiguration(),
        generationTimeout: Duration = ScribeCoordinator.defaultGenerationTimeout,
        generationSoftWait: Duration = .seconds(8),
        noSpeechFeedbackDuration: Duration = .milliseconds(1500)
    ) {
        self.audioCaptureService = audioCaptureService
        self.recordingPermissions = recordingPermissions
        self.transcriptionEngine = transcriptionEngine
        if let providerActionResolver {
            self.providerActionResolver = providerActionResolver
        } else {
            let resolvedProvider = providerResolver ?? { provider }
            self.providerActionResolver = {
                ScribeProviderActionSnapshot(
                    provider: try resolvedProvider(),
                    destination: .legacyLocal
                )
            }
        }
        self.contextService = contextService
        self.selectedTextContext = selectedTextContext
        self.sessionArbiter = sessionArbiter
        self.personalizationStore = personalizationStore
        self.environmentRecognizer = environmentRecognizer
        self.applicationGuidanceResolver = applicationGuidanceResolver
        self.writingEnvironmentPreferences = writingEnvironmentPreferences
        self.adaptationEnabled = adaptationEnabled
        self.globalWritingDefaults = globalWritingDefaults
        self.applicationWritingDefaults = applicationWritingDefaults
        self.providerDispatchAuthorization = providerDispatchAuthorization
        self.performanceRecorder = performanceRecorder
        self.localTextConfiguration = transcriptionConfiguration
        self.generationTimeout = generationTimeout
        self.generationSoftWait = generationSoftWait
        self.noSpeechFeedbackDuration = noSpeechFeedbackDuration
        selectedTextContext?.onAccessRevoked = { [weak self] actionID in
            self?.selectedTextAccessRevoked(actionID: actionID)
        }
    }

    var permitsProviderSetup: Bool {
        guard !isStarting, !isPreparingPausedReview, retiringRecording == nil else { return false }
        switch state {
        case .idle, .cancelled, .succeeded: return true
        case .failed: return activeRequest == nil && literalRecoveryTranscript == nil && reviewedResult == nil
        default: return false
        }
    }

    var activeProviderKind: ScribeProviderKind? {
        activeProviderAction?.destination.providerKind
    }

    var activeProviderActionIdentity: ScribeProviderActionIdentity? {
        activeProviderAction?.actionIdentity
    }

    var screenContextReviewCandidate: ScribeScreenContextReviewCandidate? {
        let eligibleReviewState: Bool
        switch state {
        case let .reviewing(result):
            eligibleReviewState = reviewedResult == result
                && result.requestID == activeRequest?.id
        case let .failed(requestID, _):
            eligibleReviewState = failure == .missingConversationSource
                && requestID == activeRequest?.id
                && reviewedResult == nil
        default:
            eligibleReviewState = false
        }
        guard !usesProjectStyle, eligibleReviewState, !isStarting, !isRefining,
              !insertionCompleted, insertionAttemptID == nil,
              !insertionOutcomeUncertain,
              activeSelectedTextSnapshot == nil, !isPersistentMemoryCommandAction,
              activeMemoryDraftFacts == nil,
              activePersistentDraftFacts == nil,
              let request = activeRequest,
              let capture = activeCapture,
              let providerAction = activeProviderAction,
              request.id == activeRequestID,
              request.intent == .compose,
              providerAction.destination == .legacyLocal,
              providerAction.actionIdentity != nil,
              providerAction.provider.capabilities.contains(.semanticGeneration),
              capture.id == capture.applicationTarget.id,
              capture.target.processIdentifier == capture.applicationTarget.process.processIdentifier,
              capture.target.bundleIdentifier == capture.applicationTarget.process.bundleIdentifier,
              capture.applicationTarget.source == .scribeAccessibility else {
            return nil
        }
        return .init(request: request, capture: capture, providerAction: providerAction)
    }

    func screenContextReviewIsCurrent(_ candidate: ScribeScreenContextReviewCandidate) -> Bool {
        guard let current = screenContextReviewCandidate else { return false }
        return (try? contextService.verifyTargetAllowingComposeReviewFocus(for: candidate.capture)) == true
            && current.request == candidate.request
            && current.capture == candidate.capture
            && current.providerAction.actionIdentity == candidate.providerAction.actionIdentity
            && current.providerAction.destination == candidate.providerAction.destination
    }

    func authorizeScreenContextProviderDispatch(
        _ candidate: ScribeScreenContextReviewCandidate
    ) async -> Bool {
        guard screenContextReviewIsCurrent(candidate) else { return false }
        let authorized = await providerDispatchAuthorization(candidate.providerAction)
        return authorized && screenContextReviewIsCurrent(candidate)
    }

    /// Installed after AppModel constructs this coordinator, so memory can
    /// validate against its live action ID without an initialization cycle.
    func installSessionMemoryContext(_ context: (any ComposeSessionMemoryContextServing)?) {
        sessionMemoryContext?.clear(actionID: nil)
        sessionMemoryContext = context
    }

    func installPersistentMemoryContext(_ context: (any ComposePersistentMemoryContextServing)?) {
        persistentMemoryContext?.clear(actionID: nil)
        persistentMemoryContext = context
    }

    func prepareTarget() async throws {
        guard !isStarting else { throw ScribeCoordinatorError.invalidState }
        isStarting = true
        defer { isStarting = false }
        _ = try await prepareRecordingTarget()
    }

    private func prepareRecordingTarget() async throws -> Int {
        guard retiringRecording == nil, !isPreparingPausedReview, state == .idle || isTerminalState else {
            throw ScribeCoordinatorError.invalidState
        }
        try Task.checkCancellation()
        resetTransientState()
        generation += 1
        let owner = generation
        do {
            try await contextService.prepareTarget()
            guard generation == owner else { throw CancellationError() }
            try Task.checkCancellation()
            state = .idle
            return owner
        } catch {
            // Preparation can install a pin even after cancellation cleared
            // the previous one. No newer startup can own it until we return.
            contextService.discardPreparedTarget()
            guard generation == owner, !Task.isCancelled else { throw CancellationError() }
            if let error = error as? ScribeContextError {
                failure = .context(error)
                state = .failed(requestID: nil, error: .unavailable)
            }
            throw error
        }
    }

    /// Starts the only supported Scribe acquisition flow: target-pinned direct
    /// dictation. Optional selected-text capture has a separate local-only gate.
    private var recordingHistoryPermit: UUID?

    func beginDirectDictation(
        captureSelectedText: Bool = true, actionID: UUID = UUID(), transcriptOnly: Bool = false,
        historyPermit: UUID? = nil
    ) async throws {
        try await beginDirectDictation(captureSelectedText: captureSelectedText, actionID: actionID,
                                       mode: transcriptOnly ? .wordsOnly : .writing, historyPermit: historyPermit)
    }

    func beginDirectDictation(
        captureSelectedText: Bool = true, actionID: UUID = UUID(), mode: RecordingMode,
        historyPermit: UUID? = nil, project: ComposeStyleChoices? = nil
    ) async throws {
        guard !isStarting else { throw ScribeCoordinatorError.invalidState }
        isStarting = true
        defer { isStarting = false }
        let requestID = actionID
        performanceRecorder?.begin(actionID: requestID)
        do {
            let owner = try await prepareRecordingTarget()
            try await beginDirectDictationAfterPreparation(
                requestID: requestID, captureSelectedText: captureSelectedText, mode: mode,
                historyPermit: historyPermit, owner: owner, project: project
            )
        } catch {
            let cancelled = Task.isCancelled || error is CancellationError
            if cancelled, activeRequestID == requestID {
                contextService.discardPreparedTarget()
                clearContent()
                state = .cancelled(requestID: requestID)
            }
            performanceRecorder?.finish(actionID: requestID, outcome: cancelled ? .cancelled : .failed)
            if cancelled { throw CancellationError() }
            throw error
        }
    }

    func updateLocalTextConfiguration(_ configuration: TranscriptionConfiguration) {
        localTextConfiguration = configuration
    }

    func invalidateProviderWork() {
        // A saved account may disappear while a delayed retry is pending.
        // Nothing from that account may re-enable a control in the next one.
        cancelProviderRetryWake()
        if let actionID = activeRequestID { selectedTextAccessRevoked(actionID: actionID) }
        selectedTextContext?.clear(actionID: nil)
        sessionMemoryContext?.clear(actionID: activeRequestID)
        persistentMemoryContext?.clear(actionID: activeRequestID)
        generation += 1
        actionRevision &+= 1
        generationTask?.cancel()
        softWaitTask?.cancel()
        generationTask = nil
        softWaitTask = nil
        activeProviderRequest = nil
        activeProviderAction = nil
        activeAttemptID = nil
    }

    private func beginDirectDictationAfterPreparation(
        requestID: UUID, captureSelectedText: Bool, mode: RecordingMode, historyPermit: UUID?, owner: Int,
        project: ComposeStyleChoices?
    ) async throws {
        guard generation == owner, state == .idle, !Task.isCancelled else {
            contextService.discardPreparedTarget()
            throw CancellationError()
        }
        resetTransientState()
        generation += 1
        actionRevision &+= 1
        recordingHistoryPermit = historyPermit
        let beginGeneration = generation
        activeRequestID = requestID
        recordingMode = mode
        if mode == .savedMemory { isPersistentMemoryCommandAction = true }
        if mode == .writing {
            projectChoices = project
            activeWritingDefaults = project?.values ?? globalWritingDefaults().values
            let action = try await providerActionResolver()
            try Task.checkCancellation()
            guard generation == beginGeneration, activeRequestID == requestID else { throw CancellationError() }
            try action.validateForAcquisition()
            activeProviderAction = action
        }

        do {
            voiceLease = try sessionArbiter.acquire(for: .scribe)
        } catch let error as VoiceSessionArbiterError {
            if case let .busy(kind) = error {
                failure = .voiceSessionBusy(kind)
            }
            throw error
        }

        do {
            let capture = try contextService.capture()
            activeCapture = capture
            let applicationTarget = capture.applicationTarget
            onTargetPin?(applicationTarget, applicationTarget.displayName)
            performanceRecorder?.mark(.targetPinned, actionID: requestID)
            if mode == .writing, !usesProjectStyle {
                let recognizedEnvironmentID = environmentRecognizer.recognize(
                    target: capture.target,
                    signature: capture.recognitionSignature
                )
                resolvedEnvironment = WritingEnvironmentResolver.resolve(
                    recognizedEnvironmentID: recognizedEnvironmentID,
                    adaptationEnabled: adaptationEnabled(),
                    preferenceLoadResult: writingEnvironmentPreferences()
                )
                resolvedGuidance = applicationGuidanceResolver(
                    applicationTarget,
                    capture.recognitionSignature
                )
            }
            try await transcriptionEngine.startSession()
            try Task.checkCancellation()
            guard beginGeneration == generation else { throw CancellationError() }
            try contextService.validateRecordingTarget(capture, allowingReviewFocus: false)
            try Task.checkCancellation()
            if let message = recordingPermissions?.recordingPermissions().scribePermissionMessage {
                throw ScribeRecordingPermissionChanged(message: message)
            }
            var awaitingFirstFrame = true
            let audio = SpeechAudioStream(engine: transcriptionEngine) { [weak self] chunk, level in
                guard let self, self.activeRequestID == requestID, self.generation == beginGeneration else { return }
                if awaitingFirstFrame {
                    awaitingFirstFrame = false
                    self.performanceRecorder?.mark(.firstAudioFrame, actionID: requestID)
                }
                self.onAudioLevel?(level, HUDWaveformEnvelope(chunk: chunk, level: level))
            }
            audioStream = audio
            try audio.start(audioCaptureService) { [weak self] stream in
                guard let self, self.audioStream === stream else { return }
                await self.finishRecording()
            }
            state = .listening(requestID: requestID)
            performanceRecorder?.mark(.listening, actionID: requestID)
            guard let providerAction = activeProviderAction, mode == .writing else { return }
            shortcutPreparation = personalizationStore.prepareShortcuts(for: capture.target.bundleIdentifier)
            // A project supplies style only. Do not probe the editor for
            // optional content or bind a conversation to this recording.
            guard !usesProjectStyle else { return }
            // Style lookup happens after audio is live and is frozen for this
            // recording. A verified app choice overrides only its own fields.
            let appChoices = applicationWritingDefaults(applicationTarget)
            activeWritingDefaults = ComposePreferenceResolver.combining(
                global: activeWritingDefaults, application: appChoices
            )
            // Optional content starts only after the microphone is running.
            // The controller reads the pinned invocation, never a new target.
            if captureSelectedText {
                selectedTextContext?.beginCapture(actionID: requestID, capture: capture, destination: providerAction.destination)
            }
            // Identity metadata may require AX round trips. Schedule it after
            // the microphone is live so it cannot lengthen shortcut pickup.
            Task { [weak self] in
                guard let self, self.activeRequestID == requestID,
                      self.activeCapture == capture else { return }
                self.sessionMemoryContext?.begin(
                    actionID: requestID, capture: capture, destination: providerAction.destination
                )
            }
        } catch {
            guard beginGeneration == generation else { throw CancellationError() }
            await retireRecording()
            guard beginGeneration == generation else { throw CancellationError() }
            clearContext()
            guard beginGeneration == generation, !Task.isCancelled else { throw CancellationError() }
            if error is ScribeRecordingPermissionChanged {
                // No transcript exists. Release the request and provider snapshot
                // as well as the recording lease before presenting recovery.
                clearContent()
                state = .failed(requestID: requestID, error: .unavailable)
            } else if let error = error as? ScribeContextError {
                failure = .context(error)
                state = .failed(requestID: requestID, error: .unavailable)
            } else if let error = error as? ScribeProviderFailure {
                setProviderFailure(error, requestID: requestID)
            }
            throw error
        }
    }

    func finishRecording() async {
        guard retiringRecording == nil else { return }
        if isRefining {
            await finishRefinementRecording()
            return
        }
        guard case .listening = state,
              let capture = activeCapture,
              let requestID = activeRequestID else { return }

        let runGeneration = generation
        defer { if runGeneration == generation { shortcutPreparation = nil } }
        performanceRecorder?.mark(.stopRequested, actionID: requestID)
        let metrics = audioCaptureService.stopCapture()
        performanceRecorder?.recordCapture(metrics, actionID: requestID)
        let endingStream = audioStream
        if metrics.isSilentTap(interrupted: endingStream?.wasInterrupted == true),
           reviewedResult == nil, literalTranscript?.isEmpty != false {
            startRecordingRetirement(captureAlreadyStopped: true)
            await dismissPanel()
            return
        }
        state = .transcribing(requestID: requestID)
        let complete = await finishAudioIngestion(cancel: false)
        guard runGeneration == generation else { return }

        do {
            guard complete else {
                await transcriptionEngine.cancelSession()
                throw SpeechAudioStream.Failure.overflow
            }
            if metrics.hasNoInputSignal(interrupted: endingStream?.wasInterrupted == true) {
                await transcriptionEngine.cancelSession()
                guard generation == runGeneration, activeRequestID == requestID else { return }
                releaseVoiceLease()
                await finishEmptyRecording(requestID: requestID, expectedGeneration: runGeneration,
                                           reason: .noMicrophoneSignal)
                return
            }
            let transcript = try await transcriptionEngine.finishSession(metrics: metrics)
                .cleanedText
                .trimmingCharacters(in: .whitespacesAndNewlines)
            guard runGeneration == generation, activeRequestID == requestID else { return }
            performanceRecorder?.mark(.transcriptionFinished, actionID: requestID)
            releaseVoiceLease()
            guard !transcript.isEmpty else {
                await finishEmptyRecording(requestID: requestID, expectedGeneration: runGeneration)
                return
            }

            if endingStream?.wasInterrupted == true {
                // Drop all generation and optional context before offering local
                // recovery. Never interpret a partial recording as an action.
                let mode = recordingMode
                let recover = mode == .wordsOnly || (mode == .writing && ComposePersistentMemoryCommand.parse(transcript) == nil)
                sessionMemoryContext?.clear(actionID: requestID)
                persistentMemoryContext?.clear(actionID: requestID)
                clearContent()
                activeRequestID = requestID
                recordingMode = mode
                isPersistentMemoryCommandAction = mode == .savedMemory
                literalTranscript = recover ? transcript : nil
                failure = .captureInterrupted
                state = .failed(requestID: requestID, error: .invalidResult)
                return
            }
            // The memory-only path never publishes spoken payloads to
            // history, recovery, insertion or a writing provider.
            if recordingMode != .savedMemory { literalTranscript = transcript }
            if isTranscriptOnly {
                publishLiteralReview(transcript, requestID: requestID)
                return
            }
            if recordingMode == .writing,
               let words = ScribeWritingDirectionParser.requestedLiteralWords(in: transcript) {
                // Keep the entire utterance for Original. The reviewed text is
                // only the requested span, never a second round of commands.
                reviewOriginalLocally(transcript, requestID: requestID, requestedWords: words)
                return
            }
            // Only recognized words authorize memory operations and their payloads.
            let memoryCommand = ComposePersistentMemoryCommand.parse(transcript)
            if usesProjectStyle, memoryCommand != nil || ComposeSessionMemoryCommand.parse(transcript) != nil {
                clearContext()
                clearContent()
                state = .memoryNotice(.init(
                    requestID: requestID, title: "Project styles don’t use memory",
                    detail: "Nothing was sent or changed. Use ordinary Compose for memory commands."
                ))
                return
            }
            if recordingMode == .savedMemory, memoryCommand == nil {
                clearContext()
                clearContent()
                state = .memoryNotice(.init(
                    requestID: requestID, title: "No saved fact changed",
                    detail: "Use a saved memory command, such as “Cadence, what do you remember for this document?”"
                ))
                return
            }
            if let command = memoryCommand {
                isPersistentMemoryCommandAction = true
                do {
                    guard let memory = persistentMemoryContext,
                          memory.acceptsExplicitSaves,
                          memory.begin(actionID: requestID, capture: capture) else {
                        throw ComposePersistentMemoryRuntimeError.unavailable
                    }
                    switch command {
                    case .recoverDraft:
                        recoverInterruptedDraft(requestID: requestID, capture: capture)
                    case let .remember(fact):
                        let proposal = try memory.prepareSaveExplicitFact(
                            fact, actionID: requestID, capture: capture
                        )
                        activePersistentMemoryProposal = proposal
                        state = .persistentMemoryProposal(.init(
                            requestID: requestID, proposalID: proposal.token.id,
                            fact: proposal.record.text,
                            confirmationDeadline: proposal.confirmationDeadline
                        ))
                        scheduleMemoryDisplayExpiry(
                            at: proposal.confirmationDeadline ?? proposal.record.expiresAt, requestID: requestID
                        )
                    case let .correct(oldFact, newFact):
                        let correction = try memory.prepareCorrection(
                            oldFact: oldFact, newFact: newFact,
                            actionID: requestID, capture: capture
                        )
                        activePersistentMemoryProposal = correction.proposal
                        let deadline = min(correction.previous.expiresAt,
                                           correction.proposal.confirmationDeadline ?? correction.proposal.record.expiresAt)
                        state = .persistentMemoryProposal(.init(
                            requestID: requestID,
                            proposalID: correction.proposal.token.id,
                            fact: correction.proposal.record.text,
                            replacingFact: correction.previous.text,
                            confirmationDeadline: deadline
                        ))
                        scheduleMemoryDisplayExpiry(at: deadline, requestID: requestID)
                    case .inspectCurrentDocument:
                        let facts = try memory.inspect(actionID: requestID, capture: capture)
                        let detail = facts.isEmpty
                            ? "Nothing is saved for this document."
                            : facts.map { "• \($0.text)" }.joined(separator: "\n\n")
                        let notice = ComposeSessionMemoryNotice(
                            requestID: requestID,
                            title: "Saved facts for this document", detail: detail,
                            lifetime: facts.map(\.expiresAt).min().map { .init(source: .saved, expiresAt: $0) }
                        )
                        clearContext()
                        clearContent()
                        state = .memoryNotice(notice)
                    case .forgetCurrentDocument, .forgetFact:
                        let requested: String?
                        if case let .forgetFact(fact) = command { requested = fact } else { requested = nil }
                        let proposal = try memory.prepareForgetCurrentDocument(
                            matching: requested, actionID: requestID, capture: capture
                        )
                        guard (requested == nil) == (proposal.selectedRecord == nil) else {
                            throw ComposePersistentMemoryRuntimeError.unavailable
                        }
                        if proposal.activeFactCount == 0 {
                            clearContext()
                            clearContent()
                            state = .memoryNotice(.init(
                                requestID: requestID, title: "No saved facts",
                                detail: "Nothing is saved for this document."
                            ))
                        } else {
                            activePersistentForgetProposal = proposal
                            state = .persistentMemoryForgetProposal(.init(
                                requestID: requestID,
                                proposalID: proposal.token.id,
                                factCount: proposal.activeFactCount, selectedFact: proposal.selectedRecord?.text,
                                confirmationDeadline: proposal.confirmationDeadline
                            ))
                            if let deadline = proposal.confirmationDeadline ?? proposal.selectedRecord?.expiresAt {
                                scheduleMemoryDisplayExpiry(at: deadline, requestID: requestID)
                            }
                        }
                    }
                } catch let error as ComposePersistentMemoryRuntimeError
                    where error == .ambiguousFact || error == .factNotFound {
                    clearContext()
                    clearContent()
                    let detail: String
                    if case .forgetFact = command {
                        detail = error == .ambiguousFact
                            ? "More than one saved fact matches. Nothing was removed."
                            : "Say the complete saved fact. You can ask what’s saved for this document first."
                    } else {
                        detail = error == .ambiguousFact
                            ? "Those words occur more than once. Repeat the correction with a longer phrase."
                            : "I couldn’t find those words. Ask what’s saved for this document and try again."
                    }
                    state = .memoryNotice(.init(
                        requestID: requestID, title: "No saved fact changed", detail: detail
                    ))
                } catch {
                    failPersistentMemoryAction(requestID: requestID)
                }
                return
            }
            if let memory = sessionMemoryContext,
               memory.acceptsExplicitCommands,
               activeProviderAction?.destination == .legacyLocal,
               let command = ComposeSessionMemoryCommand.parse(transcript) {
                do {
                    let notice = try memory.perform(
                        command, actionID: requestID, capture: capture, destination: .legacyLocal
                    )
                    clearContext()
                    clearContent()
                    state = .memoryNotice(notice)
                } catch {
                    clearContext()
                    clearContent()
                    failure = .memoryUnavailable
                    state = .failed(requestID: requestID, error: .unavailable)
                }
                return
            }
            let environment = resolvedEnvironment ?? WritingEnvironmentResolver.resolve(
                recognizedEnvironmentID: .global,
                adaptationEnabled: true,
                preferenceLoadResult: .absent
            )
            let normalized = ScribeLiteralNormalizer.normalize(
                transcript,
                environmentID: environment.environmentID
            )
            guard normalized.parseStatus == .clean else {
                failure = .literalRepair
                state = .failed(requestID: requestID, error: .invalidResult)
                return
            }
            exactLiterals = normalized.exactLiterals
            let expandedTranscript = ShortcutExpansionService.expand(
                normalized.text,
                matcher: personalizationStore.shortcutMatcher(
                    for: capture.target.bundleIdentifier, prepared: shortcutPreparation
                ),
                protectedValues: normalized.exactLiterals.map(\.value),
                editProse: VocabularyPostProcessor.proseEditor(configuration: localTextConfiguration)
            )
            shortcutPreparation = nil
            let protectedValues = normalized.exactLiterals.map(\.value)
            let writing: ScribeWritingDirectionParser.Result
            let authorizedTranscript: String
            if expandedTranscript == transcript {
                authorizedTranscript = transcript
                writing = ScribeWritingDirectionParser.parse(transcript, protectedValues: protectedValues)
            } else {
                // Capture may already be in flight under the local preview opt-in.
                // Only speech can authorize using that source or requesting a reply.
                let spoken = ScribeWritingDirectionParser.parse(transcript)
                if !spoken.unresolvedReferences.isEmpty {
                    // Preserve the original operation, even when an alias would
                    // erase it, reverse its direction or change its source.
                    guard normalized.text == transcript else {
                        reviewOriginalLocally(transcript, requestID: requestID)
                        return
                    }
                    authorizedTranscript = transcript
                    writing = spoken
                } else {
                    let edited = ScribeWritingDirectionParser.parse(expandedTranscript, protectedValues: protectedValues)
                    guard edited.unresolvedReferences.isEmpty,
                          ScribeWritingDirectionParser.requestedLiteralWords(in: expandedTranscript) == nil,
                          ComposePersistentMemoryCommand.parse(expandedTranscript) == nil,
                          ComposeSessionMemoryCommand.parse(expandedTranscript) == nil else {
                        reviewOriginalLocally(transcript, requestID: requestID)
                        return
                    }
                    authorizedTranscript = expandedTranscript
                    writing = edited
                }
            }
            let requestLiterals = ScribeRequestPolicy.directCodingLiterals(
                in: authorizedTranscript, existing: normalized.exactLiterals
            )
            // Preserve the speaker's exact request when a reply needs a
            // source. An explicit screen-context recovery can then use this
            // same pinned action without pretending that speech was the draft.
            exactLiterals = requestLiterals
            let request = ScribeRequest(
                id: requestID,
                intent: .compose,
                spokenTranscript: authorizedTranscript,
                context: nil,
                style: nil,
                resolvedEnvironment: environment,
                resolvedGuidance: resolvedGuidance,
                exactLiterals: requestLiterals,
                writingDefaults: activeWritingDefaults
            )
            activeRequest = request
            if !writing.unresolvedReferences.isEmpty {
                let selection: ComposeContextSnapshot?
                if !usesProjectStyle, ComposeSelectedTextRewritePolicy.canUseSelection(for: writing),
                   activeProviderAction?.destination == .legacyLocal {
                    selection = await selectedTextContext?.selectedText(for: requestID)
                } else { selection = nil }
                guard runGeneration == generation, activeRequestID == requestID else { return }
                guard let selection,
                      selection.target.action.actionID == requestID,
                      selection.target.source.captureID == capture.id,
                      selection.target.source.target == capture.target,
                      selectedTextContext?.authorizationIsCurrent(for: selection) == true else {
                    selectedTextContext?.clear(actionID: requestID)
                    failure = writing.unresolvedReferences.contains(.sourceRequired(transform: .reply))
                        ? .missingConversationSource : .missingSource
                    state = .failed(requestID: requestID, error: .invalidResult)
                    return
                }
                activeSelectedTextSnapshot = selection
                isSelectedTextRewriteAction = true
            } else {
                selectedTextContext?.clear(actionID: requestID)
            }
            guard try contextService.verifyTarget(for: capture) else {
                throw ScribeContextError.targetChanged
            }
            guard let providerAction = activeProviderAction else {
                throw ScribeProviderFailure(
                    phase: .generation,
                    category: .configurationInvalid,
                    retryDisposition: .reconnect
                )
            }
            await startGeneration(
                request,
                providerAction: providerAction,
                generation: runGeneration
            )
        } catch WhisperEngineError.emptyAudio, WhisperEngineError.noTranscript {
            guard runGeneration == generation, activeRequestID == requestID else { return }
            releaseVoiceLease()
            await finishEmptyRecording(requestID: requestID, expectedGeneration: runGeneration)
        } catch let error as ScribeContextError {
            guard runGeneration == generation, activeRequestID == requestID else { return }
            releaseVoiceLease()
            retainReviewedDraftOrFail(.context(error), requestID: requestID)
        } catch let error as ScribeProviderFailure {
            guard runGeneration == generation, activeRequestID == requestID else { return }
            releaseVoiceLease()
            setProviderFailure(error, requestID: requestID)
        } catch let error as ScribeProviderError {
            guard runGeneration == generation, activeRequestID == requestID else { return }
            releaseVoiceLease()
            setProviderFailure(error, requestID: requestID)
        } catch {
            guard runGeneration == generation, activeRequestID == requestID else { return }
            releaseVoiceLease()
            retainReviewedDraftOrFail(.transcription, requestID: requestID)
            scribeLogger.error("Compose transcription failed category=transcription")
        }
    }

    /// The visible proposal is a local confirmation step, never a provider
    /// result. The encrypted store rechecks the exact action, document,
    /// consent, and revision before this call can commit anything.
    @discardableResult
    func confirmPersistentMemoryProposal(id: UUID) -> Bool {
        guard case let .persistentMemoryProposal(review) = state,
              review.proposalID == id,
              review.requestID == activeRequestID,
              let capture = activeCapture,
              let proposal = activePersistentMemoryProposal,
              proposal.token.id == id,
              proposal.record.text.utf8.elementsEqual(review.fact.utf8),
              let memory = persistentMemoryContext else { return false }
        guard displayBudget?.expired() != true else {
            expireMemoryDisplay(requestID: review.requestID)
            return false
        }
        do {
            try memory.completeSave(
                proposal, decision: .confirmedByUser,
                actionID: review.requestID, capture: capture
            )
            let notice = ComposeSessionMemoryNotice(
                requestID: review.requestID,
                title: review.replacingFact == nil
                    ? "Saved for this document" : "Corrected for this document",
                detail: "Saved on this Mac for up to 30 days: \(review.fact)",
                lifetime: .init(source: .saved, expiresAt: proposal.record.expiresAt)
            )
            clearContext()
            clearContent()
            state = .memoryNotice(notice)
            return true
        } catch {
            failPersistentMemoryAction(requestID: review.requestID)
            return false
        }
    }

    @discardableResult
    func confirmPersistentMemoryForgetProposal(id: UUID) -> Bool {
        guard case let .persistentMemoryForgetProposal(review) = state,
              review.proposalID == id,
              review.requestID == activeRequestID,
              let capture = activeCapture,
              let proposal = activePersistentForgetProposal,
              proposal.token.id == id, proposal.selectedRecord?.text == review.selectedFact,
              let memory = persistentMemoryContext else { return false }
        guard displayBudget?.expired() != true else {
            expireMemoryDisplay(requestID: review.requestID)
            return false
        }
        do {
            try memory.confirmForgetCurrentDocument(
                proposal, actionID: review.requestID, capture: capture
            )
            let notice = ComposeSessionMemoryNotice(
                requestID: review.requestID,
                title: review.selectedFact == nil ? "Forgot saved facts for this document" : "Forgot saved fact",
                detail: review.selectedFact == nil
                    ? "The saved facts for this document were removed from Cadence."
                    : "The selected fact was removed. Other saved facts are unchanged."
            )
            clearContext()
            clearContent()
            state = .memoryNotice(notice)
            return true
        } catch {
            failPersistentMemoryAction(requestID: review.requestID)
            return false
        }
    }

    /// The pause notice owns no target. A button click must acquire a new
    /// document binding without starting speech or resolving a writer.
    func reviewPausedDraft(requestID: UUID, fromMenu: Bool = false) async {
        guard !isStarting, !isPreparingPausedReview, sessionArbiter.activeKind == nil,
              let memory = persistentMemoryContext, memory.permitsLocalDraftUse,
              let recovery = memory as? any InterruptedDocumentDraftServing,
              let handle = recovery.pausedDraft, handle.id == requestID,
              handle.expiresAt > Date.now else { return }
        let entryState = state
        switch entryState {
        case .idle, .cancelled, .succeeded:
            guard fromMenu, activeRequestID == nil, activeCapture == nil else { return }
            // An intervening session may have completed or stopped mid-insert.
            // Its delivery flags must never govern this newly authorized review.
            resetTransientState()
        case let .memoryNotice(notice):
            guard !fromMenu, notice.isPausedDraft, notice.requestID == requestID else { return }
        default: return
        }
        let lifetime = ComposeSessionMemoryNotice.Lifetime(source: .pausedDraft, expiresAt: handle.expiresAt)
        isPreparingPausedReview = true
        defer { isPreparingPausedReview = false }
        let revision = generation
        // Returning to the same visible state does not restore an earlier review request.
        let entryPresentation = presentationRevision
        do {
            try await contextService.prepareTarget()
            guard !Task.isCancelled, generation == revision, presentationRevision == entryPresentation,
                  state == entryState,
                  recovery.pausedDraft == handle, lifetime.expiresAt > Date.now, sessionArbiter.activeKind == nil,
                  persistentMemoryContext === memory, memory.permitsLocalDraftUse else {
                contextService.discardPreparedTarget()
                return
            }
            let capture = try contextService.capture()
            let id = UUID()
            activeRequestID = id
            activeCapture = capture
            onTargetPin?(capture.applicationTarget, capture.applicationTarget.displayName)
            guard memory.begin(actionID: id, capture: capture),
                  let draft = recovery.recover(actionID: id, capture: capture) else {
                clearContext()
                clearContent()
                throw ScribeContextError.targetChanged
            }
            actionRevision &+= 1
            recordingMode = .savedMemory
            isPersistentMemoryCommandAction = true
            presentRecoveredDraft(draft, requestID: id)
        } catch {
            contextService.discardPreparedTarget()
            guard !Task.isCancelled, generation == revision, presentationRevision == entryPresentation,
                  state == entryState, sessionArbiter.activeKind == nil,
                  persistentMemoryContext === memory, memory.permitsLocalDraftUse else { return }
            guard recovery.pausedDraft == handle, handle.expiresAt > Date.now else {
                state = .memoryNotice(.init(requestID: requestID, title: "Draft unavailable",
                    detail: "The paused draft is no longer available. Nothing was inserted."))
                return
            }
            state = .memoryNotice(.init(
                requestID: requestID, title: "Can’t verify this document",
                detail: "Focus the original saved document and choose Review here before \(lifetime.expiresAt.formatted(date: .omitted, time: .standard)). Nothing was inserted.",
                lifetime: lifetime
            ))
        }
    }

    private func recoverInterruptedDraft(requestID: UUID, capture: ScribeContextSnapshot) {
        guard recordingMode == .savedMemory || activeProviderAction?.destination == .legacyLocal,
              let recovery = persistentMemoryContext as? any InterruptedDocumentDraftServing,
              let draft = recovery.recover(actionID: requestID, capture: capture) else {
            clearContext()
            clearContent()
            state = .memoryNotice(.init(
                requestID: requestID, title: "No draft available",
                detail: "There’s no interrupted draft available for this document. Start a new Compose request."
            ))
            return
        }
        presentRecoveredDraft(draft, requestID: requestID)
    }

    private func presentRecoveredDraft(_ draft: InterruptedDocumentDraft, requestID: UUID) {
        selectedTextContext?.clear(actionID: requestID)
        sessionMemoryContext?.clear(actionID: requestID)
        let original = draft.request
        activeRequest = ScribeRequest(
            id: requestID, intent: .compose, spokenTranscript: original.spokenTranscript,
            style: original.style, resolvedEnvironment: original.resolvedEnvironment,
            resolvedGuidance: original.resolvedGuidance, exactLiterals: original.exactLiterals,
            writingDefaults: original.writingDefaults
        )
        factBudget = draft.factBudget
        activePersistentDraftFacts = draft.facts
        persistentDraftSnapshotResolved = true
        memoryDraftSnapshotResolved = true
        // Keep command status so the recovered request cannot be copied,
        // inserted or saved to history via the unpolished speech fallback.
        // Memory-only recovery needs the prior request for authorization,
        // but never exposes either recording as editable or fallback speech.
        if recordingMode != .savedMemory { literalTranscript = original.spokenTranscript }
        exactLiterals = original.exactLiterals
        resolvedEnvironment = original.resolvedEnvironment
        resolvedGuidance = original.resolvedGuidance
        activeWritingDefaults = original.writingDefaults
        let result = ScribeResult(requestID: requestID, text: draft.text)
        reviewedResult = result
        startDraftRevisionSession(result)
        state = .reviewing(result)
        performanceRecorder?.mark(.reviewReady, actionID: requestID)
    }

    // Notices intentionally release the capture and active request. Their
    // display authority belongs to the visible state, never a later recording.
    private func scheduleMemoryDisplayExpiry(at deadline: Date, requestID: UUID) {
        memoryDisplayExpiry?.cancel()
        let budget = ComposeMemoryDeadline(deadline, previous: displayBudget)
        displayBudget = budget
        memoryDisplayExpiry = Task { [weak self] in
            do { try await ContinuousClock().sleep(until: budget.instant) } catch { return }
            guard !Task.isCancelled else { return }
            self?.expireMemoryDisplay(requestID: requestID)
        }
    }

    private func expireMemoryDisplay(requestID: UUID) {
        guard state.requestID == requestID else { return }
        switch state {
        case let .memoryNotice(notice):
            if notice.isPausedDraft { discardPausedDraft(requestID: requestID) }
            else { state = .idle }
        case .persistentMemoryProposal, .persistentMemoryForgetProposal:
            clearContext()
            clearContent()
            state = .memoryNotice(.init(requestID: requestID, title: "Confirmation expired",
                detail: "No change was made. Focus the saved document and repeat the request to review it again."))
        default:
            break
        }
    }

    // A notice has already released its capture. Dismissing it should not
    // enqueue a cancellation that could stop the next recording.
    func dismissMemoryNotice(requestID: UUID) {
        guard case let .memoryNotice(notice) = state, notice.requestID == requestID else { return }
        state = .idle
    }

    func hideMemoryNoticeOnSleep() {
        switch state {
        case let .memoryNotice(notice) where notice.lifetime != nil:
            // The separate paused-draft deadline keeps running in the runtime.
            dismissMemoryNotice(requestID: notice.requestID)
        case .persistentMemoryProposal, .persistentMemoryForgetProposal:
            // A pending decision belongs to the visible session. Retire its
            // store token synchronously before any queued confirmation runs.
            clearContext()
            clearContent()
            state = .idle
        default:
            break
        }
    }

    func documentAccessibilityRevoked() {
        // Withdraw document access without deleting saved facts or cancelling
        // a plain dictation that never used document context.
        if let recovery = persistentMemoryContext as? any InterruptedDocumentDraftServing,
           let handle = recovery.pausedDraft {
            recovery.discardPausedDraft(requestID: handle.id)
        }
        sessionMemoryDidInvalidate()
        persistentMemoryDidInvalidate()
        if let id = activeRequestID, isSelectedTextRewriteAction {
            selectedTextAccessRevoked(actionID: id)
        }
        selectedTextContext?.clear(actionID: nil)
        sessionMemoryContext?.clear(actionID: nil)
        persistentMemoryContext?.clear(actionID: nil)
    }

    func refreshMemoryDeadlines() {
        if let displayBudget, let id = state.requestID {
            if displayBudget.expired() { expireMemoryDisplay(requestID: id) }
            else { scheduleMemoryDisplayExpiry(at: displayBudget.date, requestID: id) }
        }
        // Wake and wall-clock changes can race another writer or a revoked
        // grant even when the old expiry instant has not passed. Re-read the
        // frozen source identities before showing or refining an old version.
        guard ensureMemoryDraftAuthorization() else { return }
        if activeFactDeadline != nil, checkFactDeadline() { scheduleFactExpiryCheck() }
    }

    func sessionMemoryDidInvalidate() {
        if case let .memoryNotice(notice) = state, notice.lifetime?.source == .session {
            state = .idle
        } else if activeMemoryDraftFacts != nil {
            invalidateMemoryBackedDraft(requestID: activeRequestID)
        }
    }

    func discardPausedDraft(requestID: UUID) {
        guard case let .memoryNotice(notice) = state, notice.isPausedDraft,
              notice.requestID == requestID else { return }
        (persistentMemoryContext as? any InterruptedDocumentDraftServing)?.discardPausedDraft(requestID: requestID)
        state = .idle
    }

    func persistentMemoryDidInvalidate() {
        if case let .memoryNotice(notice) = state, notice.isPausedDraft {
            discardPausedDraft(requestID: notice.requestID)
        } else if case let .memoryNotice(notice) = state, notice.lifetime?.source == .saved {
            state = .idle
        } else if activePersistentDraftFacts != nil {
            invalidateMemoryBackedDraft(requestID: activeRequestID)
        } else if activePersistentMemoryProposal != nil || activePersistentForgetProposal != nil {
            guard let activeRequestID else { return }
            failPersistentMemoryAction(requestID: activeRequestID)
        }
    }

    private func failPersistentMemoryAction(requestID: UUID) {
        clearContext()
        clearContent()
        failure = .persistentMemoryUnavailable
        state = .failed(requestID: requestID, error: .unavailable)
    }

    private func finishEmptyRecording(
        requestID: UUID, expectedGeneration: Int, reason: ScribeSessionFailure = .transcriptionEmpty
    ) async {
        // A retained draft still needs explicit recovery; an empty recording does not.
        guard reviewedResult == nil, literalTranscript?.isEmpty != false else {
            retainReviewedDraftOrFail(reason, requestID: requestID)
            return
        }
        failure = reason
        state = .failed(requestID: requestID, error: .emptyResult)
        do { try await Task.sleep(for: noSpeechFeedbackDuration) } catch { return }
        guard generation == expectedGeneration, activeRequestID == requestID,
              failure == reason,
              state == .failed(requestID: requestID, error: .emptyResult) else { return }
        resetTransientState()
        state = .idle
    }

    func retryGeneration() async {
        // A failed revision must be recovered explicitly. Retrying the original
        // speech would silently replace the accepted version with an old draft.
        switch state {
        case .failed, .reviewing, .insertionRecovery: break
        default: return
        }
        guard canRetryGeneration, retryPreparation != generation else { return }
        guard let request = activeRequest,
              let providerAction = activeProviderAction else { return }
        generation += 1
        let retryGeneration = generation
        retryPreparation = retryGeneration
        defer {
            if retryPreparation == retryGeneration { retryPreparation = nil }
        }
        let revision = presentationRevision
        let retryCorrection = needsCorrectionRepair || failure == .spokenCorrectionMismatch
        let previousTask = generationTask
        previousTask?.cancel()
        await previousTask?.value
        guard generation == retryGeneration, presentationRevision == revision,
              activeRequestID == request.id, !Task.isCancelled else { return }
        do {
            if let activeCapture {
                guard try contextService.verifyTarget(for: activeCapture) else {
                    throw ScribeContextError.targetChanged
                }
            }
            try ScribeRequestPolicy.validateEgress(
                request,
                destination: providerAction.destination
            )
        } catch let error as ScribeContextError {
            retainReviewedDraftOrFail(.context(error), requestID: request.id)
            return
        } catch {
            setProviderFailure(.invalidResult, requestID: request.id)
            return
        }
        await startGeneration(
            request,
            providerAction: providerAction,
            generation: retryGeneration,
            retryCorrection: retryCorrection, manualRetry: true
        )
    }

    /// Only a first draft can be replaced with the original speech. A retry
    /// may keep its request ID, so each displayed control pins the attempt.
    var literalReviewAttemptID: UUID? {
        let id: UUID
        switch state {
        case .generating(let requestID), .generatingSlow(let requestID): id = requestID
        default: return nil
        }
        guard id == activeRequestID, activeCapture != nil, reviewedResult == nil,
              !isRefining, !usesSelectedTextContext, !isTranscriptOnly,
              // Only the current recording is eligible. The local fallback
              // discards the fact snapshots and the entire provider request.
              literalRecoveryTranscript?.isEmpty == false else { return nil }
        return activeAttemptID
    }

    func stopDraftingAndReviewWords(attemptID: UUID) {
        guard attemptID == literalReviewAttemptID, let requestID = activeRequestID,
              let words = literalRecoveryTranscript else { return }
        reviewOriginalLocally(words, requestID: requestID)
    }

    var canReviewLiteralAfterFailure: Bool {
        switch failure {
        case .provider, .capability, .recipientRestriction, .literalRepair,
             .captureInterrupted, .spokenCorrectionMismatch: break
        default: return false
        }
        guard case let .failed(id, _) = state, let id, id == activeRequestID,
              !isRefining, reviewedResult == nil, activeCapture != nil,
              !insertionOutcomeUncertain, !insertionCompleted,
              literalRecoveryTranscript?.isEmpty == false else { return false }
        return true
    }

    // Retry keeps the request ID but advances generation before it suspends.
    // A late click must never discard a new attempt or a different recording.
    var literalFailureGeneration: Int? { canReviewLiteralAfterFailure ? generation : nil }

    func reviewFailedRecording(generation displayed: Int) {
        guard displayed == literalFailureGeneration else { return }
        useLiteralTranscript()
    }

    func useLiteralTranscript() {
        guard case let .failed(id, _) = state, let requestID = activeRequestID, id == requestID,
              let literalTranscript = literalRecoveryTranscript, !literalTranscript.isEmpty,
              !isRefining, reviewedResult == nil, activeCapture != nil else { return }
        reviewOriginalLocally(literalTranscript, requestID: requestID)
    }

    private func reviewOriginalLocally(
        _ literalTranscript: String, requestID: UUID, requestedWords: String? = nil
    ) {
        // Selecting the original words ends all generation authority. Keep
        // only the pinned target needed for the user's eventual Insert.
        cancelOutstandingGeneration()
        sessionMemoryContext?.clear(actionID: requestID)
        persistentMemoryContext?.clear(actionID: requestID)
        clearContent()
        activeRequestID = requestID
        self.literalTranscript = literalTranscript
        recordingMode = .wordsOnly
        publishLiteralReview(requestedWords ?? literalTranscript, requestID: requestID)
    }

    private func publishLiteralReview(_ text: String, requestID: UUID) {
        let result = ScribeResult(requestID: requestID, text: text)
        reviewedResult = result
        startDraftRevisionSession(result)
        state = .reviewing(result)
        performanceRecorder?.mark(.reviewReady, actionID: requestID)
    }

    /// Starts a new, independently pinned dictation action.  A retained draft
    /// must never be reused as input to a new recording.
    private var isReRecording = false

    func reRecord(historyPermit: UUID? = nil) async throws {
        guard !isReRecording else { return }
        isReRecording = true
        defer { isReRecording = false }
        // Capture the one-action choice before cancel clears the old state.
        // Exclusion must not be undone by the generic Record Again route.
        let captureSelectedText = !isSelectedTextSourceExcluded
        let mode = recordingMode
        await cancel()
        try await beginDirectDictation(captureSelectedText: captureSelectedText, mode: mode,
                                       historyPermit: historyPermit)
    }

    /// The user explicitly discards the previous draft and supplies a complete
    /// new message. No prior source or draft becomes input to this recording.
    @discardableResult
    func recordReplacementWithoutSelectedSource(id: UUID, historyPermit: UUID? = nil) async throws -> Bool {
        guard !isReRecording, permitsSelectedSourceManagement, reviewedResult != nil,
              isSelectedTextSourceExcluded, activeSelectedTextSnapshot?.id == id else { return false }
        try await reRecord(historyPermit: historyPermit)
        return true
    }

    /// Discard the reviewed derivative and reuse only the user's editing
    /// instruction. Capture is refreshed in the original field, under fresh
    /// action/snapshot identities and current consent; no microphone is opened.
    @discardableResult
    func refreshSelectedTextSource(id: UUID) async -> Bool {
        guard !isRefreshingSelectedSource, !isReRecording, !isStarting,
              permitsSelectedSourceManagement, reviewedResult != nil,
              !isSelectedTextSourceExcluded, activeSelectedTextSnapshot?.id == id,
              ensureSelectedTextAuthorization(),
              let capture = activeCapture, let previousRequest = activeRequest,
              let providerAction = activeProviderAction, providerAction.destination == .legacyLocal,
              let selectedTextContext else { return false }
        isRefreshingSelectedSource = true
        defer { isRefreshingSelectedSource = false }
        let originalTranscript = literalTranscript
        cancelOutstandingGeneration()
        let expectedGeneration = generation
        actionRevision &+= 1
        performanceRecorder?.finish(actionID: previousRequest.id, outcome: .cancelled)
        clearContent()
        let requestID = UUID()
        activeRequestID = requestID
        isSelectedTextRewriteAction = true
        activeProviderAction = providerAction
        literalTranscript = originalTranscript
        resolvedEnvironment = previousRequest.resolvedEnvironment
        resolvedGuidance = previousRequest.resolvedGuidance
        exactLiterals = previousRequest.exactLiterals
        activeWritingDefaults = previousRequest.writingDefaults
        performanceRecorder?.begin(actionID: requestID)
        performanceRecorder?.mark(.targetPinned, actionID: requestID)
        state = .generating(requestID: requestID)
        do {
            try await contextService.restoreTargetForContextRefresh(capture)
            guard generation == expectedGeneration, activeRequestID == requestID else { return true }
            selectedTextContext.beginCapture(actionID: requestID, capture: capture, destination: providerAction.destination)
            let selection = await selectedTextContext.selectedText(for: requestID)
            guard generation == expectedGeneration, activeRequestID == requestID else { return true }
            guard let selection, selection.target.action.actionID == requestID,
                  selection.target.source.captureID == capture.id,
                  selection.target.source.target == capture.target,
                  selectedTextContext.authorizationIsCurrent(for: selection) else {
                selectedTextContext.clear(actionID: requestID)
                failure = .missingSource
                state = .failed(requestID: requestID, error: .invalidResult)
                return true
            }
            activeSelectedTextSnapshot = selection
            let request = ScribeRequest(id: requestID, intent: .compose,
                spokenTranscript: previousRequest.spokenTranscript,
                style: previousRequest.style, resolvedEnvironment: previousRequest.resolvedEnvironment,
                resolvedGuidance: previousRequest.resolvedGuidance, exactLiterals: previousRequest.exactLiterals,
                writingDefaults: previousRequest.writingDefaults)
            activeRequest = request
            await startGeneration(request, providerAction: providerAction, generation: expectedGeneration)
        } catch {
            guard generation == expectedGeneration, activeRequestID == requestID else { return true }
            failure = .context((error as? ScribeContextError) ?? .captureCleared)
            state = .failed(requestID: requestID, error: .unavailable)
        }
        return true
    }

    /// An explicit discard creates a new fact-free action from the same speech.
    /// It does not forget either memory store or change either setting.
    @discardableResult
    func regenerateWithoutSessionFacts(id: UUID) async -> Bool {
        await regenerateExcludingSessionFacts(sourceID: id, recordIDs: nil)
    }

    /// Discards one fact-backed draft and keeps the other frozen facts in a
    /// new action. A second exclusion compounds across both memory stores.
    @discardableResult
    func regenerateWithoutSessionFact(sourceID: UUID, recordID: UUID) async -> Bool {
        await regenerateExcludingSessionFacts(sourceID: sourceID, recordIDs: [recordID])
    }

    @discardableResult
    func regenerateExcludingFacts(_ selection: ScribeSessionFactsReviewSource.Exclusion) async -> Bool {
        guard let version = selection.versionID, let session = draftRevisionSession,
              session.currentVersion.id == version,
              session.versions.map(\.id) == selection.retainedVersionIDs else { return false }
        return await regenerateExcludingSessionFacts(sourceID: selection.sourceID, recordIDs: selection.recordIDs)
    }

    private func regenerateExcludingSessionFacts(sourceID id: UUID, recordIDs: Set<UUID>?) async -> Bool {
        guard !Task.isCancelled else { return false }
        switch prepareFactExclusion(sourceID: id, recordIDs: recordIDs) {
        case .stale: return false
        case .invalidated: return true
        case let .ready(request, provider, revision):
            await startGeneration(request, providerAction: provider, generation: revision)
            return true
        }
    }

    private enum FactExclusionPreparation {
        case stale, invalidated
        case ready(ScribeRequest, ScribeProviderActionSnapshot, Int)
    }

    // Keep the previous draft and full fact arrays out of the suspended
    // provider call. The new action needs only sources it still reads.
    private func prepareFactExclusion(sourceID id: UUID, recordIDs: Set<UUID>?) -> FactExclusionPreparation {
        guard isReviewingDraft, !isStarting, !isRefining, !insertionOutcomeUncertain,
              let oldRequest = activeRequest, let oldResult = reviewedResult,
              oldResult.requestID == oldRequest.id, oldRequest.id == id,
              activeMemoryDraftFacts != nil || activePersistentDraftFacts != nil,
              activeSelectedTextSnapshot == nil,
              let capture = activeCapture, let providerAction = activeProviderAction,
              providerAction.destination == .legacyLocal,
              ensureMemoryDraftAuthorization() else { return .stale }
        let activeSession = activeMemoryDraftFacts
        let activeSaved = activePersistentDraftFacts
        let activeIDs = (activeSession?.recordIDs ?? []) + (activeSaved?.recordIDs ?? [])
        guard (activeSession == nil || activeSession?.recordIDs.count == activeSession?.texts.count),
              (activeSaved == nil || activeSaved?.recordIDs.count == activeSaved?.texts.count) else {
            return .stale
        }
        if let recordIDs {
            guard !recordIDs.isEmpty, recordIDs.isSubset(of: Set(activeIDs)) else { return .stale }
        }
        let fullSession = memoryExclusionBaseline ?? activeSession
        let fullSaved = persistentExclusionBaseline ?? activeSaved
        let fullIDs = (fullSession?.recordIDs ?? []) + (fullSaved?.recordIDs ?? [])
        guard (fullSession == nil || fullSession?.recordIDs.count == fullSession?.texts.count),
              (fullSaved == nil || fullSaved?.recordIDs.count == fullSaved?.texts.count),
              Set(fullIDs).count == fullIDs.count else { return .stale }
        let fullPairs = Array(zip(fullSession?.recordIDs ?? [], fullSession?.texts ?? []))
            + Array(zip(fullSaved?.recordIDs ?? [], fullSaved?.texts ?? []))
        let activePairs = Array(zip(activeSession?.recordIDs ?? [], activeSession?.texts ?? []))
            + Array(zip(activeSaved?.recordIDs ?? [], activeSaved?.texts ?? []))
        let selectedIDs: Set<UUID>
        if let recordIDs {
            let omitted = Set(activePairs.filter { recordIDs.contains($0.0) }.map(\.1))
            // Two stores can contain the same exact fact. An omission must
            // remove both copies rather than quietly send the other one.
            selectedIDs = Set(fullPairs.filter { omitted.contains($0.1) }.map(\.0))
        } else {
            selectedIDs = Set(fullIDs)
        }
        let excludedIDs = memoryExcludedRecordIDs.union(selectedIDs)
        guard excludedIDs.isSubset(of: Set(fullIDs)) else { return .stale }
        let retainsSession = fullSession?.recordIDs.contains { !excludedIDs.contains($0) } == true
        let retainsSaved = fullSaved?.recordIDs.contains { !excludedIDs.contains($0) } == true

        let previousGeneration = generation
        do {
            guard try contextService.verifyTargetAllowingComposeReviewFocus(for: capture),
                  generation == previousGeneration, activeRequestID == id,
                  isReviewingDraft, !insertionOutcomeUncertain,
                  activeCapture == capture, reviewedResult == oldResult,
                  ensureMemoryDraftAuthorization() else { return .stale }
        } catch { return .stale }

        // Excluding facts changes the request ID, not the origin of the speech.
        // A recovered draft still refers to an earlier recording.
        let retainedBudget = factBudget
        let recoveredFromMemory = isPersistentMemoryCommandAction
        let originalTranscript = literalTranscript
        cancelOutstandingGeneration()
        let newGeneration = generation
        actionRevision &+= 1
        performanceRecorder?.finish(actionID: oldRequest.id, outcome: .cancelled)
        if !retainsSession { sessionMemoryContext?.clear(actionID: oldRequest.id) }
        if !retainsSaved { persistentMemoryContext?.clear(actionID: oldRequest.id) }
        clearContent()

        let requestID = UUID()
        let request = ScribeRequest(
            id: requestID, intent: .compose,
            spokenTranscript: oldRequest.spokenTranscript,
            style: oldRequest.style,
            resolvedEnvironment: oldRequest.resolvedEnvironment,
            resolvedGuidance: oldRequest.resolvedGuidance,
            exactLiterals: oldRequest.exactLiterals,
            writingDefaults: oldRequest.writingDefaults
        )
        activeRequestID = requestID
        activeRequest = request
        activeProviderAction = providerAction
        literalTranscript = originalTranscript
        resolvedEnvironment = oldRequest.resolvedEnvironment
        resolvedGuidance = oldRequest.resolvedGuidance
        exactLiterals = oldRequest.exactLiterals
        activeWritingDefaults = oldRequest.writingDefaults
        isPersistentMemoryCommandAction = recoveredFromMemory
        if retainsSession || retainsSaved { factBudget = retainedBudget }
        memoryExcludedActionID = requestID
        // A partially retained store still needs its complete snapshot for
        // equality checks. A nil baseline prevents any read of a dropped store,
        // including on retry. Keep only exclusions belonging to live baselines.
        memoryExclusionBaseline = retainsSession ? fullSession : nil
        persistentExclusionBaseline = retainsSaved ? fullSaved : nil
        let baselineIDs = (memoryExclusionBaseline?.recordIDs ?? [])
            + (persistentExclusionBaseline?.recordIDs ?? [])
        memoryExcludedRecordIDs = excludedIDs.intersection(baselineIDs)
        memoryDraftSnapshotResolved = !retainsSession
        persistentDraftSnapshotResolved = !retainsSaved
        if retainsSession,
           sessionMemoryContext?.rebindAction(
                from: oldRequest.id, to: requestID,
                capture: capture, destination: providerAction.destination
           ) != true {
            // The other store can still belong to the old action. Normal
            // invalidation only clears the newly published request ID.
            sessionMemoryContext?.clear(actionID: oldRequest.id)
            persistentMemoryContext?.clear(actionID: oldRequest.id)
            invalidateMemoryBackedDraft(requestID: requestID)
            return .invalidated
        }
        if retainsSaved,
           persistentMemoryContext?.rebindAction(
                from: oldRequest.id, to: requestID, capture: capture
           ) != true {
            persistentMemoryContext?.clear(actionID: oldRequest.id)
            invalidateMemoryBackedDraft(requestID: requestID)
            return .invalidated
        }
        performanceRecorder?.begin(actionID: requestID)
        performanceRecorder?.mark(.targetPinned, actionID: requestID)
        state = .generating(requestID: requestID)
        return .ready(request, providerAction, newGeneration)
    }

    /// Refinement consumes only this in-memory draft. It never prepares or
    /// captures a target while Cadence's review controls own focus.
    func beginRefinement() async throws {
        guard canRefineReviewedDraft, let session = draftRevisionSession,
              let providerAction = activeProviderAction else {
            throw ScribeCoordinatorError.invalidState
        }
        if !requiresCloudRefinementReview {
            try ScribeDraftRefinementPolicy.validateDestination(providerAction.destination)
        }
        try validateRevisionOrigin(session.origin)
        cancelOutstandingGeneration()
        let expectedGeneration = generation
        let action = RefinementAction(id: UUID(), session: session, providerAction: providerAction)
        comparison = nil
        refinementAction = action
        failure = nil
        providerFailure = nil
        isStarting = true
        // Publish refinement ownership before an asynchronous microphone start,
        // so Escape already means cancel this revision rather than discard.
        onStateChange?(state)
        defer {
            isStarting = false
            onStateChange?(state)
        }
        do {
            guard let capture = activeCapture,
                  try verifyRefinementTarget(capture) else { throw ScribeContextError.targetChanged }
            voiceLease = try sessionArbiter.acquire(for: .scribe)
            try await transcriptionEngine.startSession()
            guard generation == expectedGeneration, refinementAction?.id == action.id else {
                throw CancellationError()
            }
            // The engine can suspend while the saved document changes.
            guard ensureMemoryDraftAuthorization() else { throw ScribeContextError.captureCleared }
            try Task.checkCancellation()
            try contextService.validateRecordingTarget(
                capture, allowingReviewFocus: activePersistentDraftFacts != nil || requiresCloudRefinementReview
            )
            try Task.checkCancellation()
            // Review can remain open after a permission change. Voice refinement
            // follows the same microphone-only requirement as its initial gate.
            if recordingPermissions?.recordingPermissions().microphoneGranted == false {
                throw ScribeRecordingPermissionChanged(message: "Allow microphone access in Cadence settings to refine this draft.")
            }
            let refinementID = action.id
            let audio = SpeechAudioStream(engine: transcriptionEngine) { [weak self] chunk, level in
                guard let self, self.generation == expectedGeneration,
                      self.refinementAction?.id == refinementID else { return }
                self.onAudioLevel?(level, HUDWaveformEnvelope(chunk: chunk, level: level))
            }
            audioStream = audio
            try audio.start(audioCaptureService) { [weak self] stream in
                guard let self, self.audioStream === stream else { return }
                await self.finishRecording()
            }
            state = .listening(requestID: session.origin.actionID)
        } catch {
            guard generation == expectedGeneration, refinementAction?.id == action.id else { throw error }
            await retireRecording()
            guard generation == expectedGeneration, refinementAction?.id == action.id else { throw CancellationError() }
            if let contextError = error as? ScribeContextError {
                finishRefinement(failure: .context(contextError))
            } else if let arbiterError = error as? VoiceSessionArbiterError,
                      case let .busy(kind) = arbiterError {
                finishRefinement(failure: .voiceSessionBusy(kind))
            } else {
                finishRefinement(failure: .transcription)
            }
            throw error
        }
    }

    var reviewLabel: ScribeDraftLabel? {
        guard case let .reviewing(result) = state, result == reviewedResult,
              !isRefining, !insertionOutcomeUncertain, !isPersistentMemoryCommandAction else { return nil }
        if usesSelectedTextContext {
            guard let source = selectedTextReviewSource, !source.isUnchanged, !source.isExcluded else { return nil }
            return .polished
        }
        return ScribeDraftLabel.resolve(
            source: editableDraft?.source, spoken: literalRecoveryTranscript,
            written: result.text, wordsOnly: isTranscriptOnly
        )
    }

    var editableDraft: ScribeDraftVersion? {
        guard case .reviewing(let result) = state, result == reviewedResult,
              !isStarting, !isRefining, !insertionOutcomeUncertain,
              !isSelectedTextRewriteAction, !usesSelectedTextContext, permitsVersionReview,
              let session = draftRevisionSession, session.origin.actionID == result.requestID,
              session.origin.captureID == activeCapture?.id,
              session.currentVersion.text.utf8.elementsEqual(result.text.utf8) else { return nil }
        return session.currentVersion
    }

    /// Check the pinned document and the complete fact snapshot before a
    /// second, editable copy is created. Save validates the origin again.
    func authorizeDraftEdit(baseVersionID: UUID) -> Bool {
        guard editableDraft?.id == baseVersionID, let session = draftRevisionSession else { return false }
        do {
            try validateRevisionOrigin(session.origin)
            return true
        } catch {
            return false
        }
    }

    /// A user edit is an explicit local revision. It has no spoken instruction
    /// or provider binding, and grants no insertion or transmission authority.
    func editReviewedDraft(_ text: String, baseVersionID: UUID) throws {
        guard editableDraft?.id == baseVersionID, let session = draftRevisionSession else {
            throw ScribeDraftRevisionError.staleCompletion
        }
        try validateRevisionOrigin(session.origin)
        let updated = try draftRevisionStore.edit(text, in: session, baseVersionID: baseVersionID)
        guard updated.currentVersion.id != baseVersionID else { return }
        cancelOutstandingGeneration()
        comparison = nil
        lastRefinementInstruction = nil
        applyRevision(updated, literals: exactLiterals, binding: nil)
        failure = nil
        providerFailure = nil
        if let reviewedResult { state = .reviewing(reviewedResult) }
    }

    func undoRefinement() {
        guard let navigation = revisionNavigation, let previous = navigation.previous else { return }
        restoreRevision(from: navigation.current, to: previous)
    }

    func restoreRevision(from base: UUID, to destination: UUID) {
        guard revisionNavigation?.current == base, let session = draftRevisionSession,
              (try? validateRevisionOrigin(session.origin)) != nil,
              let restored = try? draftRevisionStore.restore(sessionID: session.id, origin: session.origin,
                                                             from: base, to: destination) else { return }
        cancelOutstandingGeneration()
        comparison = nil
        draftRevisionSession = restored
        exactLiterals = revisionLiterals[restored.currentVersion.id] ?? []
        let result = ScribeResult(requestID: restored.origin.actionID, text: restored.currentVersion.text)
        reviewedResult = result
        lastRefinementInstruction = nil
        failure = nil
        providerFailure = nil
        state = .reviewing(result)
    }

    func cancelRefinement() async {
        guard let id = refinementAction?.id else { return }
        cancelOutstandingGeneration()
        let owner = generation
        await retireRecording()
        guard owner == generation, refinementAction?.id == id else { return }
        finishRefinement(failure: nil)
    }

    /// Dictation's synchronous acquisition callback fences a ready provider
    /// completion before asynchronous microphone/transcription cleanup begins.
    func invalidateRefinementCompletion() {
        guard isRefining else { return }
        cancelOutstandingGeneration()
    }

    private func finishRefinementRecording() async {
        guard case .listening = state, let action = refinementAction else { return }
        let expectedGeneration = generation
        let requestID = action.session.origin.actionID
        let metrics = audioCaptureService.stopCapture()
        let endingStream = audioStream
        if metrics.isSilentTap(interrupted: endingStream?.wasInterrupted == true) {
            startRecordingRetirement(captureAlreadyStopped: true)
            await cancelRefinement()
            return
        }
        state = .transcribing(requestID: requestID)
        let complete = await finishAudioIngestion(cancel: false)
        guard generation == expectedGeneration, refinementAction?.id == action.id else { return }
        do {
            guard complete else {
                await transcriptionEngine.cancelSession()
                throw SpeechAudioStream.Failure.overflow
            }
            if endingStream?.wasInterrupted == true {
                await transcriptionEngine.cancelSession()
                guard generation == expectedGeneration, refinementAction?.id == action.id else { return }
                releaseVoiceLease()
                finishRefinement(failure: .captureInterrupted)
                return
            }
            if metrics.hasNoInputSignal(interrupted: false) {
                await transcriptionEngine.cancelSession()
                guard generation == expectedGeneration, refinementAction?.id == action.id else { return }
                releaseVoiceLease()
                finishRefinement(failure: .noMicrophoneSignal)
                return
            }
            let instruction = try await transcriptionEngine.finishSession(metrics: metrics)
                .cleanedText.trimmingCharacters(in: .whitespacesAndNewlines)
            guard generation == expectedGeneration, refinementAction?.id == action.id else { return }
            releaseVoiceLease()
            guard !instruction.isEmpty else {
                finishRefinement(failure: .transcriptionEmpty)
                return
            }
            lastRefinementInstruction = instruction
            if let correction = ScribeValueCorrection.parse(instruction) {
                correctValue(correction, instruction: instruction, action: action)
                return
            }
            if let restoration = ScribeFigureRestoration.parse(instruction) {
                restoreFigures(restoration, instruction: instruction, action: action)
                return
            }
            if let command = ScribeDraftRefinementPolicy.comparisonCommand(instruction) {
                guard ensureMemoryDraftAuthorization() else { return }
                let session = action.session
                let source: ScribeDraftComparison.Source?
                switch command {
                case .previous: source = .previous
                case .ambiguous: source = nil
                case .numbered(let number):
                    // Ordinals survive eviction. Never substitute the oldest
                    // retained wording for a discarded first draft.
                    source = session.earlierVersion(number: number)
                        .map { $0.id == session.navigation.previous ? .previous : .revision($0.id) }
                }
                comparison = source.flatMap {
                    ScribeDraftComparison(session: session, versionID: session.currentVersion.id, source: $0)
                }
                finishRefinement(failure: comparison == nil ? .comparisonUnavailable : nil)
                return
            }
            if let command = ScribeDraftRefinementPolicy.revisionCommand(instruction) {
                let navigation = action.session.navigation
                let destination: UUID?
                switch command {
                case .undo: destination = navigation.previous
                case .redo: destination = navigation.next
                case .ambiguous: destination = nil
                }
                finishRefinement(failure: destination == nil ? .revisionUnavailable : nil)
                if let destination { restoreRevision(from: navigation.current, to: destination) }
                return
            }
            guard let originalRequest = activeRequest else { throw ScribeDraftRefinementError.invalidOrigin }
            let processed = VocabularyPostProcessor.apply(to: instruction, configuration: localTextConfiguration)
            let normalized = ScribeLiteralNormalizer.normalize(
                processed, environmentID: resolvedEnvironment?.environmentID ?? .global
            )
            guard normalized.parseStatus == .clean else {
                finishRefinement(failure: .literalRepair)
                return
            }
            let token = try draftRevisionStore.beginRevision(
                sessionID: action.session.id, origin: action.session.origin,
                baseVersionID: action.session.currentVersion.id, revisionUtterance: normalized.text
            )
            refinementAction?.token = token
            let request = try ScribeDraftRefinementPolicy.request(
                token: token, session: action.session, originalRequest: originalRequest,
                instructionLiterals: exactLiterals + normalized.exactLiterals
            )
            if action.providerAction.destination.isRemote {
                do {
                    try validateRevisionOrigin(token.origin)
                    guard requiresCloudRefinementReview, let reviewedResult,
                          reviewedResult.text.utf8.elementsEqual(request.baseDraft.utf8) else {
                        throw ScribeDraftRefinementError.invalidOrigin
                    }
                    let preview = try ScribeDraftRefinementPolicy.cloudPreview(for: request, action: action.providerAction)
                    refinementAction?.pending = PendingCloudEdit(
                        request: request, preview: preview, generation: expectedGeneration
                    )
                    state = .reviewing(reviewedResult)
                } catch {
                    handleRefinementFailure(error)
                }
                return
            }
            await startRefinementGeneration(request, action: action, generation: expectedGeneration)
        } catch WhisperEngineError.emptyAudio, WhisperEngineError.noTranscript {
            guard generation == expectedGeneration, refinementAction?.id == action.id else { return }
            releaseVoiceLease()
            finishRefinement(failure: .transcriptionEmpty)
        } catch {
            guard generation == expectedGeneration, refinementAction?.id == action.id else { return }
            releaseVoiceLease()
            finishRefinement(failure: .transcription)
        }
    }

    /// The view returns just an opaque ID. Consume it before yielding so a
    /// delayed click or a second Send cannot reuse this permission.
    func respondToCloudRefinement(id: UUID, send: Bool) async {
        guard let action = refinementAction, let pending = action.pending,
              pending.preview.id == id, pending.generation == generation,
              action.token == pending.request.token, case .reviewing(let result) = state,
              result == reviewedResult else { return }
        refinementAction?.pending = nil
        guard send else {
            finishRefinement(failure: nil)
            return
        }
        guard requiresCloudRefinementReview,
              pending.request.baseDraft.utf8.elementsEqual(result.text.utf8),
              draftRevisionSession?.currentVersion.id == pending.request.token.baseVersionID else {
            finishRefinement(failure: .provider(.unavailable))
            return
        }
        state = .generating(requestID: pending.request.token.origin.actionID)
        await startRefinementGeneration(
            pending.request, action: action, generation: pending.generation, approvedPreview: pending.preview
        )
    }

    private func startRefinementGeneration(
        _ request: ScribeDraftRefinementRequest,
        action: RefinementAction,
        generation expectedGeneration: Int,
        retry: Bool = false,
        approvedPreview: ScribeCloudRefinementPreview? = nil
    ) async {
        let providerAction = action.providerAction
        do {
            if let approvedPreview {
                guard !retry, requiresCloudRefinementReview,
                      providerAction.destination == .openAIDirect,
                      approvedPreview.id == request.token.id,
                      approvedPreview.modelID == providerAction.selectedModelID,
                      action.pending?.preview == approvedPreview else {
                    throw ScribeDraftRefinementError.invalidOrigin
                }
            } else {
                try ScribeDraftRefinementPolicy.validateDestination(providerAction.destination)
            }
            guard generation == expectedGeneration, refinementAction?.token == request.token else { return }
            guard await providerDispatchAuthorization(providerAction) else { throw ScribeProviderError.unavailable }
            guard generation == expectedGeneration, refinementAction?.token == request.token else { return }
            try Task.checkCancellation()
            try validateRevisionOrigin(request.token.origin)
            guard let capture = activeCapture,
                  try (retry ? contextService.verifyTargetAllowingComposeReviewFocus(for: capture)
                             : verifyRefinementTarget(capture)) else { throw ScribeContextError.targetChanged }
            let update: ScribeRequestPolicy.TentativeUpdateBinding?
            if action.session.currentVersion.source == .originalGeneration,
               activeMemoryDraftFacts == nil, let saved = activePersistentDraftFacts,
               let original = activeRequest, original.id == request.token.origin.actionID {
                update = ScribeRequestPolicy.preparedUpdateBinding(for: original, facts: saved.texts)
            } else {
                update = nil
            }
            let input: ProviderSafeScribeInput
            if let approvedPreview {
                guard requiresCloudRefinementReview,
                      draftRevisionSession?.currentVersion.id == request.token.baseVersionID,
                      reviewedResult?.text.utf8.elementsEqual(request.baseDraft.utf8) == true else {
                    throw ScribeDraftRefinementError.invalidOrigin
                }
                input = approvedPreview.input
            } else {
                input = try ScribeDraftRefinementPolicy.providerSafeInput(
                    for: request, destination: providerAction.destination,
                    isSlack: capture.target.bundleIdentifier == "com.tinyspeck.slackmacgap",
                    preparedUpdate: update
                )
            }
            guard providerAction.provider.capabilities.contains(.semanticGeneration) else {
                throw ScribeProviderCapabilityRejection.unavailable
            }
            try ScribeProviderCapabilityPolicy.validate(
                input: input, profile: providerAction.capabilityProfile,
                requirements: approvedPreview == nil ? .draftRefinement : .reviewedDraftRefinement
            )
            attemptRevision &+= 1
            let providerRequest = ScribeProviderRequest(
                id: request.token.id, input: input,
                resultBinding: .init(
                    requestID: request.token.id, actionRevision: actionRevision, attemptRevision: attemptRevision,
                    providerKind: providerAction.destination.providerKind, modelID: providerAction.selectedModelID
                )
            )
            let attemptID = UUID()
            activeAttemptID = attemptID
            activeProviderRequest = providerRequest
            if !retry {
                noteGenerationAttempt(retry: false)
                if approvedPreview == nil { state = .generating(requestID: request.token.origin.actionID) }
            }
            guard generation == expectedGeneration, activeAttemptID == attemptID else { return }
            let startedAt = ContinuousClock.now
            softWaitTask?.cancel()
            softWaitTask = Task { @MainActor [weak self, generationSoftWait] in
                do {
                    try await ContinuousClock().sleep(until: startedAt.advanced(by: generationSoftWait), tolerance: .zero)
                } catch { return }
                guard let self, self.generation == expectedGeneration,
                      self.activeAttemptID == attemptID, self.refinementAction?.token == request.token else { return }
                self.state = .generatingSlow(requestID: request.token.origin.actionID)
            }
            let task = Task { [weak self, provider = providerAction.provider, generationTimeout, factDeadline = factBudget] in
                do {
                    let result = try await Self.generate(
                        providerRequest, provider: provider, timeout: generationTimeout, startedAt: startedAt,
                        factDeadline: factDeadline?.date, continuousDeadline: factDeadline?.instant
                    )
                    guard let self, !Task.isCancelled, self.generation == expectedGeneration,
                          self.activeAttemptID == attemptID, self.refinementAction?.token == request.token,
                          self.checkFactDeadline() else { return }
                    guard result.requestID == providerRequest.id, result.binding == providerRequest.resultBinding else {
                        throw ScribeProviderError.invalidResult
                    }
                    try self.validateRevisionOrigin(request.token.origin)
                    let normalizedOutput = ScribeDraftRefinementPolicy.reviseUnchangedOutput(
                        try ScribeOutputPolicy.normalizedOutput(result.text), for: request
                    )
                    // Keep the already reviewed version when the model made no
                    // change, including when it missed a newly requested rule.
                    guard Data(normalizedOutput.utf8) != Data(request.baseDraft.utf8) else {
                        self.finishRefinement(failure: .refinementUnchanged)
                        return
                    }
                    try self.acceptRevision(normalizedOutput, request: request, binding: result.binding)
                } catch {
                    guard let self, !Task.isCancelled, self.generation == expectedGeneration,
                          self.activeAttemptID == attemptID, self.refinementAction?.token == request.token,
                          self.checkFactDeadline() else { return }
                    if providerAction.destination == .legacyLocal, let providerError = error as? ScribeProviderError,
                       [.timedOut, .offline, .busy, .unavailable].contains(providerError) {
                        self.failedRefinement = request
                    }
                    self.handleRefinementFailure(error)
                }
            }
            generationTask = task
            await task.value
            guard generation == expectedGeneration else { return }
            generationTask = nil
            softWaitTask?.cancel()
            softWaitTask = nil
        } catch {
            guard generation == expectedGeneration, refinementAction?.id == action.id else { return }
            handleRefinementFailure(error)
        }
    }

    private func correctValue(_ correction: ScribeValueCorrection, instruction: String, action: RefinementAction) {
        let session = action.session
        do {
            try validateRevisionOrigin(session.origin)
            guard let capture = activeCapture, let original = activeRequest,
                  try verifyRefinementTarget(capture) else { throw ScribeContextError.targetChanged }
            let base = session.currentVersion.text
            guard let edited = correction.applying(to: base, protectedValues: exactLiterals.map(\.value)) else {
                finishRefinement(failure: .correctionUnavailable)
                return
            }
            guard !edited.utf8.elementsEqual(base.utf8) else {
                finishRefinement(failure: .refinementUnchanged)
                return
            }
            let token = try draftRevisionStore.beginRevision(
                sessionID: session.id, origin: session.origin,
                baseVersionID: session.currentVersion.id, revisionUtterance: instruction
            )
            refinementAction?.token = token
            let request = try ScribeDraftRefinementPolicy.request(
                token: token, session: session, originalRequest: original, instructionLiterals: exactLiterals
            )
            try acceptRevision(edited, request: request, binding: nil, compare: true)
        } catch {
            guard refinementAction?.id == action.id else { return }
            handleRefinementFailure(error)
        }
    }

    private func restoreFigures(_ restoration: ScribeFigureRestoration, instruction: String, action: RefinementAction) {
        let session = action.session
        guard ensureMemoryDraftAuthorization() else { return }
        let source: ScribeDraftVersion?
        switch restoration {
        case .previous: source = session.versions.prefix(session.currentVersionIndex).last
        case let .numbered(number, _): source = session.earlierVersion(number: number)
        case .ambiguous: source = nil
        }
        guard let previous = source, let original = activeRequest, let capture = activeCapture else {
            finishRefinement(failure: .figuresUnavailable)
            return
        }
        do {
            try validateRevisionOrigin(session.origin)
            guard try verifyRefinementTarget(capture) else { throw ScribeContextError.targetChanged }
            guard let merged = restoration.merge(previous: previous.text, current: session.currentVersion.text) else {
                finishRefinement(failure: .figuresUnavailable)
                return
            }
            guard !merged.utf8.elementsEqual(session.currentVersion.text.utf8) else {
                finishRefinement(failure: .refinementUnchanged)
                return
            }
            let token = try draftRevisionStore.beginRevision(
                sessionID: session.id, origin: session.origin,
                baseVersionID: session.currentVersion.id, revisionUtterance: instruction
            )
            refinementAction?.token = token
            let restoredLiterals = (revisionLiterals[previous.id] ?? []).filter {
                Data(merged.utf8).range(of: Data($0.value.utf8)) != nil
            }
            let request = try ScribeDraftRefinementPolicy.request(
                token: token, session: session, originalRequest: original,
                instructionLiterals: exactLiterals + restoredLiterals
            )
            try acceptRevision(merged, request: request, binding: nil, compare: true)
        } catch {
            guard refinementAction?.id == action.id else { return }
            handleRefinementFailure(error)
        }
    }

    private func acceptRevision(_ output: String, request: ScribeDraftRefinementRequest,
                                binding: ScribeProviderResultBinding?, compare: Bool = false) throws {
        let facts = (activeMemoryDraftFacts?.texts ?? []) + (activePersistentDraftFacts?.texts ?? [])
        let bindingForReview = activeRequest.flatMap {
            ScribeRequestPolicy.tentativeUpdateBinding($0.spokenTranscript, facts: facts)
        }
        let validated = try ScribeDraftRefinementPolicy.validateOutput(
            output, for: request, isSlack: activeCapture?.target.bundleIdentifier == "com.tinyspeck.slackmacgap",
            tentativeUpdate: bindingForReview,
            reviewingCodingTask: activeRequest.map { ScribeRequestPolicy.isCodingDelegation($0.spokenTranscript) } ?? false
        )
        let session = try draftRevisionStore.completeRevision(request.token, refinedDraft: validated)
        applyRevision(session, literals: request.exactLiterals, binding: binding)
        if compare { comparison = ScribeDraftComparison(session: session, versionID: session.currentVersion.id) }
        finishRefinement(failure: nil)
    }

    private func applyRevision(_ session: ScribeDraftRevisionSession, literals: [ScribeExactLiteral],
                               binding: ScribeProviderResultBinding?) {
        draftRevisionSession = session
        let text = session.currentVersion.text
        let outputBytes = Data(text.utf8)
        exactLiterals = literals.filter { outputBytes.range(of: Data($0.value.utf8)) != nil }
        revisionLiterals[session.currentVersion.id] = exactLiterals
        let retainedVersions = Set(session.versions.map(\.id))
        revisionLiterals = revisionLiterals.filter { retainedVersions.contains($0.key) }
        reviewedResult = ScribeResult(requestID: session.origin.actionID, text: text, binding: binding)
    }

    private func handleRefinementFailure(_ error: Error) {
        if let error = error as? ScribeContextError {
            finishRefinement(failure: .context(error))
        } else if error as? ScribeDraftRefinementError == .factsChanged {
            finishRefinement(failure: .refinementFactsChanged)
        } else if let rejection = error as? ScribeProviderCapabilityRejection {
            finishRefinement(failure: .capability(rejection))
        } else if error is ScribeRecipientRestrictionValidationError {
            finishRefinement(failure: .recipientRestriction)
        } else if let error = error as? ScribeProviderError {
            finishRefinement(failure: .provider(error))
        } else {
            finishRefinement(failure: .provider(.invalidResult))
        }
    }

    private func finishRefinement(failure: ScribeSessionFailure?) {
        guard ensureMemoryDraftAuthorization() else { return }
        if let token = refinementAction?.token { _ = try? draftRevisionStore.discardRevision(token) }
        refinementAction = nil
        activeProviderRequest = nil
        activeAttemptID = nil
        self.failure = failure
        providerFailure = nil
        if let reviewedResult { state = .reviewing(reviewedResult) }
    }

    private func verifyRefinementTarget(_ capture: ScribeContextSnapshot) throws -> Bool {
        // Clicking Refine or reviewing a transfer may focus Cadence.
        // Neither authorizes a new editor or a different target.
        if activePersistentDraftFacts != nil || requiresCloudRefinementReview {
            return try contextService.verifyTargetAllowingComposeReviewFocus(for: capture)
        }
        return try contextService.verifyTarget(for: capture)
    }

    private func validateRevisionOrigin(_ origin: ScribeDraftRevisionOrigin) throws {
        guard ensureMemoryDraftAuthorization() else { throw ScribeContextError.captureCleared }
        guard let capture = activeCapture, origin.actionID == activeRequestID,
              origin.captureID == capture.id, origin.target == capture.target,
              origin.providerActionIdentity == activeProviderAction?.actionIdentity,
              draftRevisionSession?.origin == origin else { throw ScribeDraftRefinementError.invalidOrigin }
    }

    private func startDraftRevisionSession(_ result: ScribeResult) {
        guard let capture = activeCapture else { return }
        let transcript: String
        if isPersistentMemoryCommandAction {
            guard activeRequest?.intent == .compose, activeRequest?.id == result.requestID else { return }
            transcript = ""
        } else {
            guard let literalTranscript else { return }
            transcript = literalTranscript
        }
        draftRevisionStore = ScribeDraftRevisionStore()
        draftRevisionSession = draftRevisionStore.start(
            origin: .init(
                actionID: result.requestID, captureID: capture.id, target: capture.target,
                providerActionIdentity: activeProviderAction?.actionIdentity
            ),
            originalSpokenRequest: transcript, initialDraft: result.text,
            transcriptOnly: isTranscriptOnly
        )
        revisionLiterals = draftRevisionSession.map { [$0.currentVersion.id: exactLiterals] } ?? [:]
        lastRefinementInstruction = nil
    }

    enum DeliveryEvidence: Equatable { case eventsPosted, cursorAdvanced }
    private(set) var completedDelivery: DeliveryEvidence?
    var onInsertedHistoryDraft: ((ComposeHistoryDraft, DeliveryEvidence) -> Void)?

    func insertReviewedResult() async throws {
        _ = try await insertReviewedResultWithEvidence()
    }

    func insertReviewedResultWithEvidence() async throws -> DeliveryEvidence {
        guard !isRefining, !isSelectedTextSourceExcluded,
              failure != .selectedTextUnchanged else { throw ScribeCoordinatorError.invalidState }
        guard !insertionCompleted, insertionAttemptID == nil, !insertionOutcomeUncertain else {
            throw ScribeCoordinatorError.insertionAlreadyCompleted
        }
        guard let result = reviewedResult else {
            throw ScribeCoordinatorError.invalidState
        }
        return try await insert(result, source: .polished)
    }

    func insertUnpolishedResult() async throws {
        _ = try await insertUnpolishedResultWithEvidence()
    }

    func insertUnpolishedResultWithEvidence() async throws -> DeliveryEvidence {
        guard !isRefining else { throw ScribeCoordinatorError.invalidState }
        guard !insertionCompleted, insertionAttemptID == nil, !insertionOutcomeUncertain else {
            throw ScribeCoordinatorError.insertionAlreadyCompleted
        }
        guard let requestID = activeRequestID,
              let literalTranscript = literalRecoveryTranscript,
              !literalTranscript.isEmpty else {
            throw ScribeCoordinatorError.invalidState
        }
        return try await insert(ScribeResult(requestID: requestID, text: literalTranscript), source: .unpolished)
    }

    private enum InsertSource { case polished, unpolished }

    private func insert(_ result: ScribeResult, source: InsertSource) async throws -> DeliveryEvidence {
        guard !insertionCompleted, insertionAttemptID == nil, !insertionOutcomeUncertain else {
            throw ScribeCoordinatorError.insertionAlreadyCompleted
        }
        guard let capture = activeCapture, activeRequestID == result.requestID else {
            throw ScribeCoordinatorError.invalidState
        }
        try Task.checkCancellation()
        guard ensureSelectedTextAuthorization() else { throw ScribeContextError.captureCleared }
        if source == .polished {
            guard ensureMemoryDraftAuthorization() else { throw ScribeContextError.captureCleared }
        }
        let insertedMemoryDraft = source == .polished
            && (activeMemoryDraftFacts != nil || activePersistentDraftFacts != nil)
        let attemptID = UUID()
        let attemptedVersion = draftRevisionSession?.currentVersion.id
        insertionAttemptID = attemptID
        defer {
            if insertionAttemptID == attemptID { insertionAttemptID = nil }
            if authorizedContextPostID == attemptID { authorizedContextPostID = nil }
        }

        // Selecting an action is terminal for any retained retry. A late
        // completion cannot replace, resurrect, or redirect this draft.
        cancelOutstandingGeneration()
        let insertionGeneration = generation
        let ownsAttempt: @MainActor () -> Bool = { [weak self] in
            guard let self else { return false }
            return self.generation == insertionGeneration && self.insertionAttemptID == attemptID
                && self.activeRequestID == result.requestID && self.activeCapture?.id == capture.id
        }
        let selectedSource = source == .polished ? activeSelectedTextSnapshot : nil
        state = .inserting(requestID: result.requestID)
        performanceRecorder?.mark(.insertionAttempted, actionID: result.requestID)
        do {
            let inserted: Bool
            var acknowledged = 0
            if let selectedSource {
                inserted = try await contextService.insert(result.text, for: capture, selectedTextPreflight: { [weak self] in
                    guard let self, ownsAttempt(), !Task.isCancelled,
                          self.activeSelectedTextSnapshot == selectedSource,
                          self.ensureSelectedTextAuthorization(),
                          let context = self.selectedTextContext else { return false }
                    let revalidation = await context.revalidateSelection(selectedSource)
                    guard revalidation == .current, ownsAttempt(), !Task.isCancelled,
                          self.activeSelectedTextSnapshot == selectedSource,
                          self.ensureSelectedTextAuthorization() else { return false }
                    self.authorizedContextPostID = attemptID
                    return true
                }, checkingProgress: { [weak self] posted in
                    guard let self, ownsAttempt(), !Task.isCancelled,
                          self.activeSelectedTextSnapshot == selectedSource,
                          self.ensureSelectedTextAuthorization(),
                          let context = self.selectedTextContext,
                          await context.replacementProgressReached(
                            selectedSource, posted: posted, acknowledged: acknowledged
                          ), ownsAttempt(), !Task.isCancelled,
                          self.activeSelectedTextSnapshot == selectedSource,
                          self.ensureSelectedTextAuthorization() else { return false }
                    acknowledged = posted
                    return true
                })
            } else if insertedMemoryDraft {
                // A draft can span many event batches. Revocation must stop
                // the suffix even if the editor and its cursor are unchanged.
                let stillAuthorized: @MainActor () -> Bool = { [weak self] in
                    guard let self, ownsAttempt(), !Task.isCancelled,
                          self.activeMemoryDraftFacts != nil || self.activePersistentDraftFacts != nil
                    else { return false }
                    return self.ensureMemoryDraftAuthorization()
                }
                inserted = try await contextService.insert(
                    result.text, for: capture, selectedTextPreflight: { [weak self] in
                        guard stillAuthorized() else { return false }
                        self?.authorizedContextPostID = attemptID
                        return true
                    }, checkingProgress: { _ in stillAuthorized() }
                )
                if Task.isCancelled, authorizedContextPostID == attemptID {
                    throw ScribeContextError.insertionUnconfirmed
                }
                guard stillAuthorized() else { throw ScribeContextError.captureCleared }
            } else {
                inserted = try await contextService.insert(result.text, for: capture)
            }
            guard ownsAttempt() else { throw ScribeContextError.captureCleared }
            guard inserted else {
                throw ScribeContextError.unsupportedSelection
            }
            if let selectedSource {
                let reached = await selectedTextContext?.replacementProgressReached(
                    selectedSource, posted: result.text.utf16.count, acknowledged: acknowledged
                )
                guard ownsAttempt() else { throw ScribeContextError.captureCleared }
                guard activeSelectedTextSnapshot == selectedSource, ensureSelectedTextAuthorization() else {
                    throw ScribeContextError.captureCleared
                }
                guard reached == true else { throw ScribeContextError.insertionUnconfirmed }
            }
            guard ownsAttempt(), !Task.isCancelled else {
                throw ScribeContextError.insertionUnconfirmed
            }
            let observedCursor = contextService.observedInsertionProgress(for: capture)
            insertionCompleted = true
            if source == .polished, observedCursor {
                recordReviewedDraftChoice(.inserted, result: result)
            }
            // Capture only a permitted derivative at the final ownership check.
            // The caller may resume after a different request has begun.
            let evidence: DeliveryEvidence = observedCursor || selectedSource != nil ? .cursorAdvanced : .eventsPosted
            let history = source == .polished ? eligibleHistoryDraft(for: result) : unpolishedHistoryDraft()
            clearContext()
            clearContent()
            completedDelivery = evidence
            if let history { onInsertedHistoryDraft?(history, evidence) }
            state = .succeeded(requestID: result.requestID)
            return evidence
        } catch let error as ScribeContextError {
            guard ownsAttempt() else { throw ScribeContextError.captureCleared }
            if insertedMemoryDraft, !ensureMemoryDraftAuthorization() { throw ScribeContextError.captureCleared }
            if error == .insertionUnconfirmed { insertionOutcomeUncertain = true }
            failure = .context(error)
            // `reviewedResult` is intentionally untouched for an unpolished
            // insertion attempt. Recovery always preserves both routes.
            state = source == .polished ? .insertionRecovery(result) : (reviewedResult.map(ScribeSessionState.insertionRecovery) ?? .failed(requestID: result.requestID, error: .unavailable))
            throw error
        } catch {
            // The event emitter can fail after posting some events. Do not
            // leave the session stuck in `inserting` or imply nothing landed.
            guard ownsAttempt() else { throw ScribeContextError.captureCleared }
            if insertedMemoryDraft, !ensureMemoryDraftAuthorization() { throw ScribeContextError.captureCleared }
            let recoveryError = ScribeContextError.insertionUnconfirmed
            insertionOutcomeUncertain = true
            if case let GuardedTextInsertionError.stoppedBetweenBatches(offset) = error,
               DictationUnsentText(text: result.text, postedUTF16: offset) != nil {
                unsentRecovery = UnsentRecovery(
                    id: attemptID, postedUTF16: offset, usedOriginalWords: source == .unpolished,
                    requestID: result.requestID, versionID: attemptedVersion
                )
            }
            failure = .context(recoveryError)
            state = source == .polished ? .insertionRecovery(result) : (reviewedResult.map(ScribeSessionState.insertionRecovery) ?? .failed(requestID: result.requestID, error: .unavailable))
            throw recoveryError
        }
    }

    /// Keep only an offset until the user chooses Copy. Use the exact attempted
    /// version, including when the user inserted speech instead of the draft.
    func unsentTextForCopy(id: UUID) -> String? {
        guard let recovery = currentUnsentRecovery, recovery.id == id else { return nil }
        switch state {
        case .insertionRecovery: break
        case .failed where recovery.usedOriginalWords: break
        default: return nil
        }
        let text = recovery.usedOriginalWords ? takeUnpolishedDraftForCopy() : takeReviewedDraftForCopy()
        guard let text, unsentRecovery == recovery else { return nil }
        return DictationUnsentText(text: text, postedUTF16: recovery.postedUTF16)?.remainder
    }

    private var currentUnsentRecovery: UnsentRecovery? {
        guard insertionOutcomeUncertain, failure == .context(.insertionUnconfirmed),
              let recovery = unsentRecovery, activeRequestID == recovery.requestID,
              recovery.usedOriginalWords || recovery.versionID == draftRevisionSession?.currentVersion.id
        else { return nil }
        return recovery
    }

    private func historyRecovery(for source: InsertSource) -> ComposeHistoryDraft.Recovery? {
        guard insertionOutcomeUncertain else { return nil }
        // The original speech and the reviewed draft can have completely
        // different lengths. An offset belongs to exactly one of them.
        guard let recovery = currentUnsentRecovery,
              recovery.usedOriginalWords == (source == .unpolished) else {
            return .init(stoppedAfterUTF16: nil)
        }
        return .init(stoppedAfterUTF16: recovery.postedUTF16)
    }

    // Copy is one synchronous operation. Decide content and archive eligibility
    // together so a second, failed authorization cannot leave stale text in
    // the caller with what looks like an intentionally history-free result.
    struct ReviewedCopy {
        let text: String
        let history: ComposeHistoryDraft?
        fileprivate let revision: UInt64
        fileprivate let requestID: UUID
        fileprivate let versionID: UUID?
    }

    func prepareReviewedCopy() -> ReviewedCopy? {
        guard cloudRefinementPreview == nil else { return nil }
        let revision = presentationRevision
        guard ensureSelectedTextAuthorization(), ensureMemoryDraftAuthorization(),
              revision == presentationRevision, let result = reviewedResult,
              activeRequestID == result.requestID else { return nil }
        return ReviewedCopy(text: result.text, history: eligibleHistoryDraft(for: result),
                            revision: revision, requestID: result.requestID,
                            versionID: draftRevisionSession?.currentVersion.id)
    }

    func takeReviewedDraftForCopy() -> String? { prepareReviewedCopy()?.text }

    func stillOwnsCopy(_ copy: ReviewedCopy) -> Bool {
        guard let current = prepareReviewedCopy() else { return false }
        return current.revision == copy.revision && current.requestID == copy.requestID
            && current.versionID == copy.versionID && current.text.utf8.elementsEqual(copy.text.utf8)
    }

    func noteReviewedDraftCopied(_ copy: ReviewedCopy) {
        guard copy.revision == presentationRevision, copy.requestID == activeRequestID,
              copy.versionID == draftRevisionSession?.currentVersion.id,
              let result = reviewedResult, result.text.utf8.elementsEqual(copy.text.utf8) else { return }
        recordReviewedDraftChoice(.copied, result: result)
    }

    private func recordReviewedDraftChoice(_ selection: ScribeSessionMemoryDraftSelection, result: ScribeResult) {
        guard !usesProjectStyle, !isSelectedTextRewriteAction, !isPersistentMemoryCommandAction,
              activeSelectedTextSnapshot == nil,
              activeMemoryDraftFacts == nil, activePersistentDraftFacts == nil,
              activeRequestID == result.requestID, reviewedResult == result,
              let capture = activeCapture,
              let session = draftRevisionSession,
              session.origin.actionID == result.requestID,
              session.origin.captureID == capture.id,
              session.currentVersion.text == result.text,
              let destination = activeProviderAction?.destination,
              destination == .legacyLocal else { return }
        sessionMemoryContext?.rememberChosenDraft(
            result.text, draftID: session.currentVersion.id, selection: selection,
            actionID: result.requestID, capture: capture, destination: destination
        )
    }

    func reviewedHistoryDraft() -> ComposeHistoryDraft? {
        guard ensureSelectedTextAuthorization(), ensureMemoryDraftAuthorization(),
              let reviewedResult else { return nil }
        return eligibleHistoryDraft(for: reviewedResult)
    }

    private func eligibleHistoryDraft(for reviewedResult: ScribeResult) -> ComposeHistoryDraft? {
        // Local capture consent does not grant retention of a derivative.
        guard activeRequestID == reviewedResult.requestID, activeSelectedTextSnapshot == nil,
              activeMemoryDraftFacts == nil, activePersistentDraftFacts == nil,
              let literalTranscript = literalRecoveryTranscript,
              !literalTranscript.isEmpty else { return nil }
        let manual = draftRevisionSession?.currentVersion.source == .manualEdit
        let sameAsSpeech = isTranscriptOnly && !manual
            && literalTranscript.utf8.elementsEqual(reviewedResult.text.utf8)
        return ComposeHistoryDraft(
            requestID: reviewedResult.requestID,
            originalText: literalTranscript,
            composedText: sameAsSpeech ? nil : reviewedResult.text,
            historyPermit: recordingHistoryPermit,
            isManualEdit: manual,
            recovery: historyRecovery(for: .polished)
        )
    }

    func takeUnpolishedDraftForCopy() -> String? {
        guard let literalTranscript = literalRecoveryTranscript,
              !literalTranscript.isEmpty else { return nil }
        return literalTranscript
    }

    func unpolishedHistoryDraft() -> ComposeHistoryDraft? {
        guard let requestID = activeRequestID,
              let literalTranscript = literalRecoveryTranscript,
              !literalTranscript.isEmpty else { return nil }
        return ComposeHistoryDraft(
            requestID: requestID,
            originalText: literalTranscript,
            composedText: nil,
            historyPermit: recordingHistoryPermit,
            recovery: historyRecovery(for: .unpolished)
        )
    }

    func cancel() async {
        let cancelledRequestID = activeRequestID
        cancelOutstandingGeneration()
        // Revoke optional content synchronously, before microphone/engine
        // teardown can suspend. Cancelled drafts may not remain copyable.
        selectedTextContext?.clear(actionID: nil)
        if isSelectedTextRewriteAction { clearContent() }

        let owner = generation
        await retireRecording()
        guard generation == owner else { return }
        if activeCapture == nil {
            contextService.discardPreparedTarget()
        }
        clearContext()
        clearContent()
        state = .cancelled(requestID: cancelledRequestID)
    }

    func dismissPanel() async {
        await cancel()
        guard case .cancelled = state else { return }
        state = .idle
    }

    private func startGeneration(
        _ request: ScribeRequest,
        providerAction: ScribeProviderActionSnapshot,
        generation expectedGeneration: Int,
        retryCorrection: Bool = false, manualRetry: Bool = false
    ) async {
        let dispatchRevision = presentationRevision
        let authorized = await providerDispatchAuthorization(providerAction)
        guard generation == expectedGeneration, activeRequestID == request.id else { return }
        if manualRetry {
            guard !Task.isCancelled, presentationRevision == dispatchRevision else { return }
            retryPreparation = nil
        }
        guard authorized else {
            // Authorization is a narrow egress gate.  A denial must not
            // destructively cancel a previously reviewed draft or clear its
            // processed dictation/target needed for local recovery.
            activeProviderRequest = nil
            activeAttemptID = nil
            retainReviewedDraftOrFail(
                .provider(.unavailable),
                requestID: request.id
            )
            return
        }
        guard generation == expectedGeneration, activeRequestID == request.id,
              ensureSelectedTextAuthorization() else { return }
        do {
            // The authorization closure can suspend while settings, consent,
            // or the focused target changes. Re-check the exact pinned target
            // immediately before building any request or dispatching egress.
            guard let activeCapture,
                  try (request.id == memoryExcludedActionID
                    ? contextService.verifyTargetAllowingComposeReviewFocus(for: activeCapture)
                    : contextService.verifyTarget(for: activeCapture)) else {
                throw ScribeContextError.targetChanged
            }
        } catch let error as ScribeContextError {
            retainReviewedDraftOrFail(.context(error), requestID: request.id)
            return
        } catch {
            retainReviewedDraftOrFail(.context(.targetChanged), requestID: request.id)
            return
        }
        failure = nil
        providerFailure = nil
        attemptRevision &+= 1
        let binding = ScribeProviderResultBinding(
            requestID: request.id,
            actionRevision: actionRevision,
            attemptRevision: attemptRevision,
            providerKind: providerAction.destination.providerKind,
            modelID: providerAction.selectedModelID
        )
        let directReview: ScribeRequestPolicy.DirectDraftReview?
        let providerRequest: ScribeProviderRequest
        let selectedSource = activeSelectedTextSnapshot
        let isSlackTarget = activeCapture?.target.bundleIdentifier == "com.tinyspeck.slackmacgap"
        let selectedCompilation: ComposeGroundedCompilation?
        do {
            let input: ProviderSafeScribeInput
            if let selectedSource {
                directReview = nil
                guard let selectedTextContext else { throw ComposeGroundedCompilationError.invalidAuthority }
                let compilation = try selectedTextContext.compileRewrite(
                    request, using: selectedSource, destination: providerAction.destination
                )
                selectedCompilation = compilation
                input = compilation.input
            } else {
                selectedCompilation = nil
                guard let capture = activeCapture else {
                    retainReviewedDraftOrFail(.context(.targetChanged), requestID: request.id)
                    return
                }
                let memoryFacts: ComposeSessionMemoryDraftFacts?
                let persistentFacts: ComposeSessionMemoryDraftFacts?
                do {
                    let sourceFacts = !requiresMemoryRead(
                        baseline: memoryExclusionBaseline, for: request.id
                    ) ? nil
                        : try sessionMemoryContext?.draftFacts(
                            for: request.spokenTranscript, actionID: request.id,
                            capture: capture, destination: providerAction.destination
                        )
                    memoryFacts = try applyingMemoryExclusions(
                        sourceFacts, baseline: memoryExclusionBaseline, for: request.id
                    )
                    let readPersistent = requiresMemoryRead(
                        baseline: persistentExclusionBaseline, for: request.id
                    )
                    if readPersistent, request.id != memoryExcludedActionID,
                       providerAction.destination == .legacyLocal,
                       let persistentMemoryContext,
                       persistentMemoryContext.permitsLocalDraftUse {
                        _ = persistentMemoryContext.begin(actionID: request.id, capture: capture)
                    }
                    let sourcePersistentFacts: ComposeSessionMemoryDraftFacts?
                    if readPersistent {
                        sourcePersistentFacts = try persistentMemoryContext?.draftFacts(
                            for: request.spokenTranscript, actionID: request.id,
                            capture: capture, destination: providerAction.destination
                        )
                    } else {
                        sourcePersistentFacts = nil
                    }
                    persistentFacts = try applyingMemoryExclusions(
                        sourcePersistentFacts, baseline: persistentExclusionBaseline, for: request.id
                    )
                } catch ComposeSessionMemoryContextError.ambiguousFollowUp {
                    if activeMemoryDraftFacts != nil || activePersistentDraftFacts != nil {
                        invalidateMemoryBackedDraft(requestID: request.id)
                    } else {
                        retainReviewedDraftOrFail(.memoryAmbiguous, requestID: request.id)
                    }
                    return
                } catch ComposeSessionMemoryContextError.unavailable {
                    invalidateMemoryBackedDraft(requestID: request.id)
                    return
                } catch {
                    retainReviewedDraftOrFail(.memoryUnavailable, requestID: request.id)
                    return
                }
                if memoryDraftSnapshotResolved {
                    guard memoryFacts == activeMemoryDraftFacts else {
                        invalidateMemoryBackedDraft(requestID: request.id)
                        return
                    }
                } else {
                    activeMemoryDraftFacts = memoryFacts
                    memoryDraftSnapshotResolved = true
                }
                if persistentDraftSnapshotResolved {
                    guard persistentFacts == activePersistentDraftFacts else {
                        invalidateMemoryBackedDraft(requestID: request.id)
                        return
                    }
                } else {
                    activePersistentDraftFacts = persistentFacts
                    persistentDraftSnapshotResolved = true
                }
                guard checkFactDeadline() else { return }
                scheduleFactExpiryCheck()
                let allFactTexts = (memoryFacts?.texts ?? []) + (persistentFacts?.texts ?? [])
                guard allFactTexts.count <= 6,
                      allFactTexts.reduce(0, { $0 + $1.utf8.count }) <= 8_192 else {
                    retainReviewedDraftOrFail(.memoryUnavailable, requestID: request.id)
                    return
                }
                directReview = .init(request: request, facts: allFactTexts)
                input = try ScribeRequestPolicy.providerSafeInput(
                    for: request, destination: providerAction.destination,
                    memoryFacts: allFactTexts, retryCorrection: retryCorrection
                )
            }
            guard providerAction.provider.capabilities.contains(.semanticGeneration) else {
                throw ScribeProviderCapabilityRejection.unavailable
            }
            try ScribeProviderCapabilityPolicy.validate(
                input: input,
                profile: providerAction.capabilityProfile,
                requirements: selectedSource == nil ? .directTextDraft : .selectedTextRewrite
            )
            providerRequest = ScribeProviderRequest(
                id: request.id,
                input: input,
                resultBinding: binding
            )
            activeSelectedTextCompilation = selectedCompilation
        } catch let error as ComposeGroundedCompilationError {
            switch error {
            case .voiceTooLarge, .sourceTooLarge, .requiredSourceTooLarge:
                retainReviewedDraftOrFail(.provider(.inputTooLarge), requestID: request.id)
            default:
                selectedTextAccessRevoked(actionID: request.id)
            }
            return
        } catch let rejection as ScribeProviderCapabilityRejection {
            retainReviewedDraftOrFail(.capability(rejection), requestID: request.id)
            return
        } catch {
            retainReviewedDraftOrFail(.provider(.invalidResult), requestID: request.id)
            return
        }
        // Prepared exact/on-device drafts return without starting model work. Keep
        // the existing transcribing presentation until review is ready rather
        // than publishing a one-frame composing state for an immediate result.
        let immediateLocalDraft = providerRequest.input.preparedDraft != nil
            && { if case .transcribing = state { return true }; return false }()
        activeProviderRequest = providerRequest
        let attemptID = UUID()
        activeAttemptID = attemptID
        noteGenerationAttempt(retry: manualRetry)
        if !immediateLocalDraft {
            state = .generating(requestID: request.id)
            guard generation == expectedGeneration, activeAttemptID == attemptID else { return }
        }
        let startedAt = ContinuousClock.now
        performanceRecorder?.mark(.generationStarted, actionID: request.id)
        softWaitTask?.cancel()
        if !immediateLocalDraft {
            softWaitTask = Task { @MainActor [weak self, generationSoftWait] in
                do {
                    try await ContinuousClock().sleep(until: startedAt.advanced(by: generationSoftWait), tolerance: .zero)
                } catch {
                    return
                }
                guard let self,
                      self.generation == expectedGeneration,
                      self.activeAttemptID == attemptID,
                      case .generating = self.state else { return }
                self.state = .generatingSlow(requestID: request.id)
            }
        }

        let task = Task { [provider = providerAction.provider, generationTimeout, factDeadline = factBudget] in
            do {
                let result = try await Self.generate(
                    providerRequest,
                    provider: provider,
                    timeout: generationTimeout, startedAt: startedAt,
                    factDeadline: factDeadline?.date, continuousDeadline: factDeadline?.instant
                )
                guard !Task.isCancelled else { return }
                guard result.requestID == request.id,
                      result.binding == providerRequest.resultBinding else {
                    throw ScribeProviderError.invalidResult
                }
                let validatedText: String
                if let selectedCompilation {
                    let normalized = try ScribeOutputPolicy.normalizedOutput(result.text)
                    let effective = selectedSource.map {
                        ComposeSelectedTextRewritePolicy.reviseBoundedOutput(
                            normalized, source: $0.selectedText, instruction: request.spokenTranscript
                        )
                    } ?? normalized
                    validatedText = try ComposeContextCompiler.validateOutput(effective, for: selectedCompilation)
                    let directions = ScribeWritingDirectionParser.parse(
                        request.spokenTranscript, protectedValues: request.exactLiterals.map(\.value)
                    ).request.writingDirections
                    try ScribeRequestPolicy.validateBulletShape(validatedText, directions: directions)
                } else {
                    guard let directReview else { throw ScribeProviderError.invalidResult }
                    validatedText = try directReview.draftForReview(result.text)
                }
                if isSlackTarget {
                    try ScribeRequestPolicy.validateSlackOutput(validatedText, sources: [request.spokenTranscript])
                }
                let validatedResult = ScribeResult(
                    requestID: request.id,
                    text: validatedText,
                    binding: result.binding
                )
                await MainActor.run { [weak self] in
                    guard let self,
                          self.generation == expectedGeneration,
                          self.activeAttemptID == attemptID,
                          self.activeSelectedTextSnapshot == selectedSource,
                          self.ensureSelectedTextAuthorization(), self.checkFactDeadline() else { return }
                    if providerAction.destination == .legacyLocal, selectedSource == nil,
                       self.activeMemoryDraftFacts == nil, self.memoryExcludedActionID == nil,
                       let facts = self.activePersistentDraftFacts, let capture = self.activeCapture,
                       let recovery = self.persistentMemoryContext as? any InterruptedDocumentDraftServing,
                       let deadline = recovery.holdIfInterrupted(
                           .init(request: request, text: validatedResult.text, facts: facts, factBudget: self.factBudget), capture: capture
                       ) {
                        self.clearContext()
                        self.clearContent()
                        self.state = .memoryNotice(.init(
                            requestID: request.id, title: "Draft paused",
                            detail: "Nothing was inserted. Before \(deadline.formatted(date: .omitted, time: .standard)), focus the original document and choose Review here or say “Cadence, recover my draft” in Compose.",
                            lifetime: .init(source: .pausedDraft, expiresAt: deadline)
                        ))
                        return
                    }
                    guard self.memoryDraftFactsStillCurrent(for: request, destination: providerAction.destination) else {
                        self.invalidateMemoryBackedDraft(requestID: request.id)
                        return
                    }
                    self.reviewedResult = validatedResult
                    self.startDraftRevisionSession(validatedResult)
                    self.failure = selectedSource.map { Data($0.selectedText.utf8) == Data(validatedText.utf8) } == true
                        ? .selectedTextUnchanged : nil
                    self.providerFailure = nil
                    self.state = .reviewing(validatedResult)
                    self.performanceRecorder?.mark(.reviewReady, actionID: request.id)
                }
            } catch is ScribeSpokenCorrections.Mismatch {
                await MainActor.run { [weak self] in
                    guard let self, self.generation == expectedGeneration,
                          self.activeAttemptID == attemptID else { return }
                    self.needsCorrectionRepair = true
                    self.retainReviewedDraftOrFail(.spokenCorrectionMismatch, requestID: request.id)
                }
            } catch is ScribeRecipientRestrictionValidationError {
                await MainActor.run { [weak self] in
                    guard let self, self.generation == expectedGeneration,
                          self.activeAttemptID == attemptID else { return }
                    self.retainReviewedDraftOrFail(.recipientRestriction, requestID: request.id)
                }
            } catch is CancellationError {
                guard !Task.isCancelled else { return }
                let failure = ScribeProviderFailure(
                    phase: .generation,
                    category: .transportUnavailable,
                    retryDisposition: .manualNow
                )
                await MainActor.run { [weak self] in
                    guard let self,
                          self.generation == expectedGeneration,
                          self.activeAttemptID == attemptID, self.checkFactDeadline() else { return }
                    self.setProviderFailure(failure, requestID: request.id)
                }
            } catch let error as ScribeProviderFailure {
                await MainActor.run { [weak self] in
                    guard let self,
                          self.generation == expectedGeneration,
                          self.activeAttemptID == attemptID else { return }
                    self.setProviderFailure(error, requestID: request.id)
                }
            } catch let error as ScribeProviderError {
                await MainActor.run { [weak self] in
                    guard let self,
                          self.generation == expectedGeneration,
                          self.activeAttemptID == attemptID else { return }
                    self.setProviderFailure(error, requestID: request.id)
                }
            } catch {
                await MainActor.run { [weak self] in
                    guard let self,
                          self.generation == expectedGeneration,
                          self.activeAttemptID == attemptID else { return }
                    self.setProviderFailure(.unavailable, requestID: request.id)
                }
            }
        }
        generationTask = task
        await task.value
        if generation == expectedGeneration {
            softWaitTask?.cancel()
            softWaitTask = nil
            generationTask = nil
        }
    }

    nonisolated static func generate(
        _ request: ScribeProviderRequest,
        provider: any ScribeProvider,
        timeout: Duration,
        startedAt: ContinuousClock.Instant = .now,
        factDeadline: Date? = nil, continuousDeadline: ContinuousClock.Instant? = nil
    ) async throws -> ScribeResult {
        try Task.checkCancellation()
        let deadline = startedAt.advanced(by: timeout)
        guard .now < deadline else { throw ScribeProviderError.timedOut }
        let race = ScribeGenerationRace()
        return try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { continuation in
                guard race.install(continuation) else { return }
                let providerTask = Task {
                    do {
                        try Task.checkCancellation()
                        if let factDeadline, factDeadline <= .now { throw CancellationError() }
                        if let continuousDeadline, continuousDeadline <= ContinuousClock.now { throw CancellationError() }
                        guard race.canDispatch else { throw CancellationError() }
                        guard .now < deadline else { throw ScribeProviderError.timedOut }
                        race.resolve(.success(try await provider.generate(request)), before: deadline)
                    } catch {
                        race.resolve(.failure(error), before: deadline)
                    }
                }
                let timeoutTask = Task {
                    do {
                        try await ContinuousClock().sleep(until: deadline, tolerance: .zero)
                    } catch {
                        return
                    }
                    guard !Task.isCancelled else { return }
                    race.resolve(.failure(ScribeProviderError.timedOut))
                }
                race.installTasks(provider: providerTask, timeout: timeoutTask)
            }
        } onCancel: {
            race.cancel()
        }
    }

    private func setProviderFailure(_ error: ScribeProviderError, requestID: UUID) {
        if reviewedResult != nil {
            retainReviewedDraftOrFail(.provider(error), requestID: requestID)
            return
        }
        providerFailure = nil
        failure = .provider(error)
        state = .failed(requestID: requestID, error: error)
    }

    private func cancelOutstandingGeneration() {
        refinementAction?.pending = nil
        failedRefinement = nil
        generation &+= 1
        generationTask?.cancel()
        generationTask = nil
        softWaitTask?.cancel()
        softWaitTask = nil
        activeAttemptID = nil
    }

    private func setProviderFailure(_ error: ScribeProviderFailure, requestID: UUID) {
        providerFailure = error
        let legacyError: ScribeProviderError
        switch error.category {
        case .transportUnavailable:
            legacyError = .offline
        case .timedOut:
            legacyError = .timedOut
        case .cancelled:
            legacyError = .cancelled
        case .invalidResponse:
            legacyError = .invalidResult
        default:
            legacyError = .unavailable
        }
        retainReviewedDraftOrFail(.provider(legacyError), requestID: requestID)
    }

    /// Preserve an already reviewed draft whenever a later retry or egress
    /// checkpoint fails.  The visible reviewing state keeps copy/insert
    /// available and `failure` still tells the panel why retry stopped.
    private func retainReviewedDraftOrFail(
        _ sessionFailure: ScribeSessionFailure,
        requestID: UUID
    ) {
        failure = sessionFailure
        activeProviderRequest = nil
        activeAttemptID = nil
        if let reviewedResult {
            state = .reviewing(reviewedResult)
            return
        }
        switch sessionFailure {
        case let .provider(error):
            state = .failed(requestID: requestID, error: error)
        case .context:
            state = .failed(requestID: requestID, error: .unavailable)
        default:
            state = .failed(requestID: requestID, error: .unavailable)
        }
    }

    // Detach ownership synchronously. If cancel and startup failure race,
    // both wait on the same drain. Neither can stop a successor's engine.
    private var retiringRecording: Task<Void, Never>?
    private var drainingAudio: (id: UUID, task: Task<Bool, Never>)?

    @discardableResult
    private func startRecordingRetirement(captureAlreadyStopped: Bool = false) -> Task<Void, Never>? {
        if let retiringRecording { return retiringRecording }
        guard let lease = voiceLease else { return nil }
        voiceLease = nil
        if !captureAlreadyStopped, case .listening = state { _ = audioCaptureService.stopCapture() }
        let ingestion = audioStream?.close(cancel: true) ?? drainingAudio?.task
        audioStream = nil
        drainingAudio = nil
        ingestion?.cancel()
        let task = Task { @MainActor [weak self, transcriptionEngine, sessionArbiter] in
            _ = await ingestion?.value
            await transcriptionEngine.cancelSession()
            self?.retiringRecording = nil
            sessionArbiter.release(lease)
        }
        retiringRecording = task
        return task
    }

    private func retireRecording() async {
        await startRecordingRetirement()?.value
    }

    private func releaseVoiceLease() {
        guard let voiceLease else { return }
        sessionArbiter.release(voiceLease)
        self.voiceLease = nil
    }

    private func clearContext() {
        selectedTextContext?.clear(actionID: nil)
        sessionMemoryContext?.clear(actionID: activeRequestID)
        persistentMemoryContext?.clear(actionID: activeRequestID)
        activeSelectedTextSnapshot = nil
        activeSelectedTextCompilation = nil
        guard let activeCapture else { return }
        contextService.clear(activeCapture)
        onTargetClear?(activeCapture.applicationTarget.id)
        self.activeCapture = nil
    }

    private func finishPerformanceIfTerminal(_ state: ScribeSessionState) {
        switch state {
        case let .succeeded(requestID):
            performanceRecorder?.finish(actionID: requestID, outcome: .completed)
        case let .memoryNotice(notice):
            performanceRecorder?.finish(actionID: notice.requestID, outcome: .completed)
        case let .cancelled(requestID):
            if let requestID { performanceRecorder?.finish(actionID: requestID, outcome: .cancelled) }
        case let .failed(requestID, _):
            if let requestID { performanceRecorder?.finish(actionID: requestID, outcome: .failed) }
        default:
            break
        }
    }

    private func resetTransientState() {
        generationTask?.cancel()
        generationTask = nil
        softWaitTask?.cancel()
        softWaitTask = nil
        clearContext()
        clearContent()
        insertionCompleted = false
        insertionAttemptID = nil
        authorizedContextPostID = nil
        insertionOutcomeUncertain = false
    }

    private func clearContent() {
        completedDelivery = nil
        factExpiryCheck?.cancel()
        factExpiryCheck = nil
        shortcutPreparation = nil
        unsentRecovery = nil
        comparison = nil
        recordingMode = .writing
        projectChoices = nil
        diagnosticAttempt = .notApplicable
        activeWritingDefaults = []
        isSelectedTextSourceExcluded = false
        isSelectedTextRewriteAction = false
        selectedTextContext?.clear(actionID: nil)
        activeSelectedTextSnapshot = nil
        activeSelectedTextCompilation = nil
        refinementAction = nil
        failedRefinement = nil
        draftRevisionSession = nil
        draftRevisionStore = ScribeDraftRevisionStore()
        revisionLiterals = [:]
        lastRefinementInstruction = nil
        activeRequest = nil
        activeProviderRequest = nil
        activeProviderAction = nil
        factBudget = nil
        activeMemoryDraftFacts = nil
        activePersistentDraftFacts = nil
        activePersistentMemoryProposal = nil
        activePersistentForgetProposal = nil
        isPersistentMemoryCommandAction = false
        memoryDraftSnapshotResolved = false
        persistentDraftSnapshotResolved = false
        memoryExcludedActionID = nil
        memoryExclusionBaseline = nil
        persistentExclusionBaseline = nil
        memoryExcludedRecordIDs = []
        activeAttemptID = nil
        activeRequestID = nil
        literalTranscript = nil
        reviewedResult = nil
        failure = nil
        providerFailure = nil
        resolvedEnvironment = nil
        resolvedGuidance = nil
        exactLiterals = []
    }

    private func ensureSelectedTextAuthorization() -> Bool {
        guard let snapshot = activeSelectedTextSnapshot else { return true }
        guard selectedTextContext?.authorizationIsCurrent(for: snapshot) == true else {
            selectedTextAccessRevoked(actionID: snapshot.target.action.actionID)
            return false
        }
        if let compilation = activeSelectedTextCompilation,
           selectedTextContext?.compilationIsCurrent(compilation, using: snapshot) != true {
            selectedTextAccessRevoked(actionID: snapshot.target.action.actionID)
            return false
        }
        return true
    }

    private func memoryDraftFactsStillCurrent(
        for request: ScribeRequest, destination: ScribeEgressDestination
    ) -> Bool {
        guard activeMemoryDraftFacts != nil || activePersistentDraftFacts != nil else { return true }
        guard let capture = activeCapture, !factsExpired else { return false }
        if let expected = activeMemoryDraftFacts {
            guard let sourceFacts = try? sessionMemoryContext?.draftFacts(
                for: request.spokenTranscript, actionID: request.id,
                capture: capture, destination: destination
            ), let current = try? applyingMemoryExclusions(
                sourceFacts, baseline: memoryExclusionBaseline, for: request.id
            ),
                  current == expected else { return false }
        }
        if let expected = activePersistentDraftFacts {
            guard let sourceFacts = try? persistentMemoryContext?.draftFacts(
                for: request.spokenTranscript, actionID: request.id,
                capture: capture, destination: destination
            ), let current = try? applyingMemoryExclusions(
                sourceFacts, baseline: persistentExclusionBaseline, for: request.id
            ), current == expected else { return false }
        }
        // Both stores can perform synchronous work. A fact can expire during
        // those reads even when its record and consent revision still match.
        return !factsExpired
    }

    private func requiresMemoryRead(
        baseline: ComposeSessionMemoryDraftFacts?, for requestID: UUID
    ) -> Bool {
        guard !usesProjectStyle else { return false }
        guard requestID == memoryExcludedActionID else { return true }
        guard let baseline else { return false }
        return baseline.recordIDs.contains { !memoryExcludedRecordIDs.contains($0) }
    }

    private func applyingMemoryExclusions(
        _ sourceFacts: ComposeSessionMemoryDraftFacts?,
        baseline: ComposeSessionMemoryDraftFacts?, for requestID: UUID
    ) throws -> ComposeSessionMemoryDraftFacts? {
        guard requestID == memoryExcludedActionID else { return sourceFacts }
        guard let baseline else { return nil }
        if !requiresMemoryRead(baseline: baseline, for: requestID) { return nil }
        guard sourceFacts == baseline,
              baseline.recordIDs.count == baseline.texts.count else {
            throw ComposeSessionMemoryContextError.unavailable
        }
        let retained = zip(baseline.recordIDs, baseline.texts).filter {
            !memoryExcludedRecordIDs.contains($0.0)
        }
        guard !retained.isEmpty else { return nil }
        return .init(
            recordIDs: retained.map(\.0), texts: retained.map(\.1),
            localUseRevision: baseline.localUseRevision,
            details: baseline.details.filter { !memoryExcludedRecordIDs.contains($0.key) }
        )
    }

    private var activeFactDeadline: Date? {
        [activeMemoryDraftFacts, activePersistentDraftFacts]
            .compactMap { $0?.details.values.map(\.expiresAt).min() }.min()
    }

    private var factsExpired: Bool {
        guard let date = activeFactDeadline else { return false }
        return date <= .now || (factBudget?.date == date && factBudget?.expired() == true)
    }

    private func checkFactDeadline() -> Bool {
        guard factsExpired else { return true }
        invalidateMemoryBackedDraft(requestID: activeRequestID)
        return false
    }

    // The frozen snapshot bounds generation, review and refinement even if
    // the store hasn't purged the expired record yet. Retain no fact text.
    private func scheduleFactExpiryCheck() {
        factExpiryCheck?.cancel()
        factExpiryCheck = nil
        guard let id = activeRequestID, let deadline = activeFactDeadline else { return }
        let budget = ComposeMemoryDeadline(deadline, previous: factBudget)
        factBudget = budget
        factExpiryCheck = Task { [weak self] in
            do { try await ContinuousClock().sleep(until: budget.instant) } catch { return }
            guard !Task.isCancelled, let self, self.activeRequestID == id,
                  self.activeFactDeadline == deadline else { return }
            self.invalidateMemoryBackedDraft(requestID: id)
        }
    }

    private func ensureMemoryDraftAuthorization() -> Bool {
        guard activeMemoryDraftFacts != nil || activePersistentDraftFacts != nil else { return true }
        // A paused local result can be reviewed without acquiring a provider.
        // Only a captured memory command with saved facts can use this path.
        let localRecovery = recordingMode == .savedMemory && isPersistentMemoryCommandAction
            && activeProviderAction == nil && activePersistentDraftFacts != nil && activeMemoryDraftFacts == nil
        let destination: ScribeEgressDestination? = localRecovery ? .legacyLocal : activeProviderAction?.destination
        guard let request = activeRequest, let destination,
              memoryDraftFactsStillCurrent(for: request, destination: destination) else {
            invalidateMemoryBackedDraft(requestID: activeRequestID)
            return false
        }
        return true
    }

    private func invalidateMemoryBackedDraft(requestID: UUID?) {
        if let attempt = authorizedContextPostID, insertionAttemptID == attempt {
            insertionOutcomeUncertain = true
        }
        cancelOutstandingGeneration()
        // Revocation can interrupt a recording. Stop synchronously, then hold
        // this lease until its own ingestion and engine have drained.
        if isRefining { startRecordingRetirement() }
        clearContext()
        clearContent()
        failure = .memoryUnavailable
        state = .failed(requestID: requestID, error: .unavailable)
    }

    private func selectedTextAccessRevoked(actionID: UUID) {
        // Pending optional capture does not own the microphone or ordinary
        // speech. Once used, revoke every draft/version derived from it.
        guard isSelectedTextRewriteAction, activeRequestID == actionID else { return }
        if let attempt = authorizedContextPostID, insertionAttemptID == attempt {
            insertionOutcomeUncertain = true
        }
        cancelOutstandingGeneration()
        clearContext()
        clearContent()
        failure = .context(.captureCleared)
        state = .failed(requestID: actionID, error: .unavailable)
    }

    @discardableResult
    private func finishAudioIngestion(cancel: Bool) async -> Bool {
        guard let stream = audioStream, let lease = voiceLease else { return false }
        let task = stream.close(cancel: cancel)
        audioStream = nil
        drainingAudio = (lease.id, task)
        defer { if drainingAudio?.id == lease.id { drainingAudio = nil } }
        return await task.value
    }

    private var isTerminalState: Bool {
        switch state {
        case .succeeded, .memoryNotice, .cancelled, .failed:
            return true
        default:
            return false
        }
    }
}
