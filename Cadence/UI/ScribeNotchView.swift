import AppKit
import OSLog
import SwiftUI

private let scribeNotchViewLogger = Logger(
    subsystem: Bundle.main.bundleIdentifier ?? "Cadence",
    category: "ScribeNotchView"
)

enum ScribeNotchMotion {
    static let surface = Animation.spring(
        response: 0.26,
        dampingFraction: 0.94,
        blendDuration: 0.04
    )
    static let content = Animation.easeOut(duration: 0.12)
    static let replacement = Animation.easeInOut(duration: 0.16)
    static let feedback = Animation.easeOut(duration: 0.14)
    static let sourceTypingMaximumDuration = 0.68
    static let typingMinimumDuration = 0.16
    static let typingSecondsPerCharacter = 0.006
    static let maximumTypingUpdates = 40
    static let collapsedHardwareSize = NSSize(width: 154, height: 34)
    static let collapsedFloatingSize = NSSize(width: 112, height: 32)
    static let canvasSize = NSSize(
        width: ScribeNotchGeometry.surfaceSize.width
            + (ScribeNotchGeometry.hardwareAttachmentShoulderRadius * 2),
        height: ScribeNotchGeometry.surfaceSize.height + 44
    )

    static func typingDuration(
        characterCount: Int,
        maximumDuration: Double
    ) -> Double {
        min(
            maximumDuration,
            max(
                typingMinimumDuration,
                Double(characterCount) * typingSecondsPerCharacter
            )
        )
    }
}

@MainActor
final class ScribeNotchViewModel: ObservableObject {
    @Published var readingSize: ComposeReadingSize = .standard
    @Published private(set) var presentation = ScribeNotchPresentation(
        content: .hidden,
        pill: .hidden
    )
    @Published var recordingIndicator: RecordingIndicator?
    @Published private(set) var exactLiteralSummary: String?

    func updateExactLiterals(_ literals: [ScribeExactLiteral]) {
        let summary = ScribeReviewSpeech.literalCount(literals.count)
        if exactLiteralSummary != summary { exactLiteralSummary = summary }
    }
    @Published private(set) var surfaceSize = ScribeNotchMotion.collapsedHardwareSize
    @Published private(set) var contentOpacity = 0.0
    @Published private(set) var displayedSource = ""
    @Published private(set) var displayedResult = ""
    @Published private(set) var sourceOpacity = 1.0
    @Published private(set) var resultOpacity = 0.0
    @Published private(set) var actionsOpacity = 0.0
    @Published private(set) var statusText = "Transcribing"
    @Published private(set) var hasHardwareNotch = true
    @Published private(set) var topGap: CGFloat = 0
    @Published private(set) var feedbackNeedsReview = false
    @Published private(set) var feedbackMessage = ""
    @Published private(set) var feedbackOpacity = 0.0
    @Published private(set) var completedSourceTypeOn = false
    @Published private(set) var canRefineReviewedDraft = false
    @Published private(set) var canUndoRefinement = false
    @Published private(set) var refinementUnavailableReason: String?
    @Published private(set) var isRefining = false
    @Published private(set) var reviewNotice: String?
    @Published private(set) var lastRefinementInstruction: String?
    @Published private(set) var selectedTextContextStatus: String?
    @Published private(set) var sessionMemoryContextStatus: String?
    @Published private(set) var sessionFactsReviewSource: ScribeSessionFactsReviewSource?
    @Published private(set) var selectedTextReviewSource: ScribeSelectedTextReviewSource?
    @Published private(set) var insertionOutcomeUncertain = false
    @Published var unsentRecovery: ScribeCoordinator.UnsentRecovery?
    @Published var cursorCopyReason: ScribeCursorCopyReason?
    var onCopyUnsent: ((UUID) -> Void)?
    // Even Undo to identical words is a new publication. Invalidate the
    // rendered controls independently of the draft string's equality.
    @Published private(set) var reviewRevision: UInt64 = 0
    private(set) var screenPhaseID = UUID()
    @Published private(set) var canUseScreenContext = false
    @Published private(set) var screenDraftPhase: ComposeScreenDraftReviewPhase = .idle
    @Published private(set) var isInspectingSource = false
    @Published private(set) var isInspectingFacts = false
    @Published private(set) var editableDraft: ScribeDraftVersion?
    @Published private(set) var editingID: UUID?
    private(set) var proposedEdit: String?

    private func activeComparison(for displayed: ScribeDraftComparison) -> ScribeDraftComparison? {
        guard !isInspectingContext, showsDraftActions,
              let active = comparison, active.versionID == displayed.versionID,
              active.source == displayed.source, editableDraft?.id == active.versionID,
              comparisonOptions?.allows(active.source) == true else { return nil }
        return active
    }

    func reviewChanges(_ selection: Set<Int>, from displayed: ScribeDraftComparison) {
        guard let active = activeComparison(for: displayed),
              let proposed = active.restoring(selection) else { return }
        beginEditing(active.versionID, proposal: proposed)
    }

    func reviewFigures(from displayed: ScribeDraftComparison, selection: Set<Int>? = nil) {
        guard let active = activeComparison(for: displayed),
              let proposed = active.restoringFigures(selection: selection) else { return }
        beginEditing(active.versionID, proposal: proposed)
    }
    var onBeginEdit: ((UUID) -> Bool)?
    var onSaveEdit: ((UUID, String) -> Bool)?

    func updateEditableDraft(_ version: ScribeDraftVersion?) {
        if let id = editingID, id != version?.id { endEditing(id) }
        editableDraft = version
    }

    func beginEditing(_ id: UUID, proposal: String? = nil) {
        guard !isInspectingContext, showsDraftActions, editableDraft?.id == id,
              onBeginEdit?(id) ?? (sessionFactsReviewSource == nil && sessionMemoryContextStatus == nil)
        else { return }
        proposedEdit = proposal
        editingID = id
        onInteractionAvailabilityChanged?(allowsInteraction)
    }

    func endEditing(_ id: UUID) {
        guard editingID == id else { return }
        proposedEdit = nil
        editingID = nil
        onInteractionAvailabilityChanged?(allowsInteraction)
    }

    func saveEdit(_ text: String, id: UUID) -> Bool {
        guard editingID == id, editableDraft?.id == id, onSaveEdit?(id, text) == true else { return false }
        endEditing(id)
        return true
    }

    var isInspectingContext: Bool {
        editingID != nil || isInspectingSource || isInspectingFacts || screenDraftPhase != .idle
    }
    var permitsReviewedInsertion: Bool {
        !insertionOutcomeUncertain && cursorCopyReason == nil
            && selectedTextReviewSource?.isExcluded != true
            && selectedTextReviewSource?.isUnchanged != true
            && !isInspectingContext
    }

    func updateInsertionOutcomeUncertain(_ value: Bool) {
        insertionOutcomeUncertain = value
    }

    var onInsert: (() -> Void)?
    var onBeginScreenDraft: ((UInt64) -> Void)?
    var onApproveScreenReading: ((UUID) -> Void)?
    var onApproveScreenProviderUse: ((UUID) -> Void)?
    var onCopyScreenDraft: ((UUID) -> Void)?
    var onCancelScreenDraft: ((UUID) -> Void)?
    var onExcludeSelectedTextSource: ((UUID) -> Void)?
    var onInspectSelectedTextSource: ((UUID) -> Bool)?
    var onPreviewSelectedTextSource: ComposeReviewPreviewAction?
    var onRecordWithoutSelectedSource: ((UUID) -> Void)?
    var onRefreshSelectedTextSource: ((UUID) -> Void)?
    var onRegenerateExcludingFacts: ((ScribeSessionFactsReviewSource.Exclusion) -> Void)?
    var onSavePersistentMemory: ((UUID) -> Void)?
    var onConfirmPersistentMemoryForget: ((UUID) -> Void)?
    var onReviewPausedDraft: ((UUID) -> Void)?
    var onDiscardPausedDraft: ((UUID) -> Void)?
    var onCopy: (() -> Void)?
    var onDiscard: (() -> Void)?
    var onRetry: (() -> Void)?
    var onRetryStartup: ((UUID) -> Void)?
    var onDismissMemoryNotice: ((UUID) -> Void)?
    var onRefine: (() -> Void)?
    var onCloudRefinementDecision: ((UUID, Bool) -> Void)?
    @Published var cloudRefinementPreview: ScribeCloudRefinementPreview?
    @Published var requiresCloudRefinementReview = false
    @Published var revisionNavigation: ScribeDraftRevisionSession.Navigation?
    var onRestoreRevision: ((UUID, UUID) -> Void)?
    var onToggleComparison: ((UUID, ScribeDraftComparison.Source) -> Void)?
    @Published private(set) var comparisonOptions: ScribeDraftComparison.Options?
    @Published private(set) var comparison: ScribeDraftComparison?

    func updateComparison(options: ScribeDraftComparison.Options?, comparison: ScribeDraftComparison?) {
        comparisonOptions = options
        self.comparison = comparison?.versionID == options?.versionID ? comparison : nil
    }

    @Published var refinementRetryID: UUID?
    @Published var providerRetryRevision: UInt64?
    var onRetryReviewedGeneration: ((UInt64) -> Void)?
    var onRetryRefinement: ((UUID) -> Void)?
    var onCancelRefinement: (() -> Void)?
    var onLocalRecording: ((_ startupID: UUID, _ memoryOnly: Bool) -> Void)?
    var onReviewTranscript: ((Int) -> Void)?
    var onStopDrafting: ((UUID) -> Void)?
    var onConfigureProvider: (() -> Void)?
    var onReturnToTargetApp: (() -> Void)?
    var onOpenPermissions: (() -> Void)?
    var onReplacementCompleted: (() -> Void)?
    var onInteractionAvailabilityChanged: ((Bool) -> Void)?

    private var transitionTask: Task<Void, Never>?
    private var feedbackTask: Task<Void, Never>?
    private var reducedMotion = false
    private var completedResult: ScribeResult?

    var isVisible: Bool {
        presentation.content != .hidden
    }

    var showsReviewActions: Bool {
        presentation.allowsReviewActions && !isRefining
    }

    var allowsInteraction: Bool {
        showsReviewActions || (isRefining && isVisible) || presentation.literalReviewAttemptID != nil
    }

    var showsRefinementActions: Bool {
        showsDraftActions && !presentation.isTranscriptOnly
    }

    var showsDraftActions: Bool {
        switch presentation.content {
        case .replacing, .ready, .insertionRecovery: return true
        default: return false
        }
    }

    private var readyStatusText: String {
        if cloudRefinementPreview != nil { return "Review before sending" }
        if selectedTextReviewSource?.isUnchanged == true { return "No changes made" }
        if reviewNotice != nil { return "Draft kept" }
        if let label = presentation.draftLabel { return label.title }
        return presentation.isTranscriptOnly ? "Your words" : "Composed"
    }

    var refinementHelp: String {
        if let refinementUnavailableReason { return refinementUnavailableReason }
        if requiresCloudRefinementReview {
            return "Say how to change the draft. Review the draft and your instruction before sending them to OpenAI."
        }
        return "Say how to change this draft. Your current draft stays available."
    }

    func updateSelectedTextContextStatus(_ status: String?) {
        selectedTextContextStatus = status
    }

    func updateScreenDraftAvailability(_ available: Bool, revision: UInt64 = 0) {
        if reviewRevision != revision { reviewRevision = revision }
        canUseScreenContext = available
    }

    func updateScreenDraftPhase(_ next: ComposeScreenDraftReviewPhase, phaseID: UUID = UUID()) {
        guard screenDraftPhase != next || screenPhaseID != phaseID else { return }
        screenPhaseID = phaseID
        screenDraftPhase = next
        onInteractionAvailabilityChanged?(allowsInteraction)
    }

    func updateSessionMemoryContextStatus(_ status: String?) {
        sessionMemoryContextStatus = status
    }

    // Undo can return to the same version. Give each presentation a
    // distinct lifetime so a closing popover cannot release a newer one.
    private(set) var factsPresentationID = UUID()

    func updateSessionFactsReviewSource(_ source: ScribeSessionFactsReviewSource?) {
        guard sessionFactsReviewSource != source else { return }
        factsPresentationID = UUID()
        isInspectingFacts = false
        sessionFactsReviewSource = source
        onInteractionAvailabilityChanged?(allowsInteraction)
    }

    func setInspectingFacts(_ isPresented: Bool, sourceID: UUID? = nil, presentationID: UUID? = nil) {
        if let presentationID, presentationID != factsPresentationID { return }
        if let sourceID, sessionFactsReviewSource?.id != sourceID { return }
        let value = isPresented && sessionFactsReviewSource != nil
        guard value != isInspectingFacts else { return }
        isInspectingFacts = value
        onInteractionAvailabilityChanged?(allowsInteraction)
    }

    func updateSelectedTextReviewSource(_ source: ScribeSelectedTextReviewSource?) {
        guard selectedTextReviewSource != source else { return }
        if selectedTextReviewSource?.id != source?.id { isInspectingSource = false }
        selectedTextReviewSource = source
        onInteractionAvailabilityChanged?(allowsInteraction)
    }

    func setInspectingSource(_ isPresented: Bool, sourceID: UUID? = nil) {
        if let sourceID, selectedTextReviewSource?.id != sourceID { return }
        let value = isPresented && selectedTextReviewSource != nil
        guard value != isInspectingSource else { return }
        isInspectingSource = value
        onInteractionAvailabilityChanged?(allowsInteraction)
    }

    func updateRefinement(
        canRefineReviewedDraft: Bool,
        canUndoRefinement: Bool,
        unavailableReason: String?,
        isRefining: Bool,
        reviewNotice: String? = nil,
        lastInstruction: String? = nil
    ) {
        self.canRefineReviewedDraft = canRefineReviewedDraft
        self.canUndoRefinement = canUndoRefinement
        self.refinementUnavailableReason = unavailableReason
        self.isRefining = isRefining
        self.reviewNotice = reviewNotice
        self.lastRefinementInstruction = lastInstruction
        if cloudRefinementPreview != nil {
            statusText = "Review before sending"
        } else if isRefining, showsRefinementActions {
            statusText = "Preparing refinement"
        } else if !isRefining {
            switch presentation.content {
            case .replacing, .ready:
                statusText = readyStatusText
            default:
                break
            }
        }
    }

    var failureLiteralTranscript: String? {
        guard case let .failure(_, literalTranscript, _) = presentation.content else {
            return nil
        }
        return literalTranscript
    }

    var failureRecovery: ScribeNotchFailureRecovery {
        guard case let .failure(_, _, recovery) = presentation.content else {
            return .none
        }
        return recovery
    }

    func enableProviderRetry(message: String, revision: UInt64) {
        switch presentation.content {
        case let .failure(_, literal, .none):
            apply(ScribeNotchPresentation(
                content: .failure(message: message, literalTranscript: literal, recovery: .retryGeneration),
                pill: presentation.pill, isTranscriptOnly: presentation.isTranscriptOnly,
                literalFailureGeneration: presentation.literalFailureGeneration,
                literalReviewAttemptID: presentation.literalReviewAttemptID
            ))
        case .ready, .replacing:
            if reviewNotice != nil, selectedTextReviewSource?.isExcluded != true {
                reviewNotice = message
                providerRetryRevision = revision
            }
        default: break
        }
    }

    func configureDisplay(hasHardwareNotch: Bool) {
        self.hasHardwareNotch = hasHardwareNotch
        topGap = hasHardwareNotch ? 0 : ScribeNotchGeometry.floatingTopGap
        if !isVisible {
            surfaceSize = collapsedSize
        }
    }

    func setReducedMotion(_ reducedMotion: Bool) {
        guard self.reducedMotion != reducedMotion else { return }
        self.reducedMotion = reducedMotion
        guard reducedMotion else { return }

        // Accessibility can change while source text is typing or the surface
        // is collapsing. Stop that cosmetic work and settle the current state.
        transitionTask?.cancel()
        var transaction = Transaction(animation: nil)
        transaction.disablesAnimations = true
        withTransaction(transaction) {
            surfaceSize = isVisible ? ScribeNotchGeometry.surfaceSize : collapsedSize
            contentOpacity = isVisible ? 1 : 0
        }
        transitionTask = Task { @MainActor [weak self] in
            guard let self, !Task.isCancelled else { return }
            await self.render(self.presentation.content)
        }
    }

    func apply(_ next: ScribeNotchPresentation) {
        guard next != presentation else { return }
        transitionTask?.cancel()
        transitionTask = nil
        if next.content == .hidden { updateEditableDraft(nil) }
        if next.pill == .listening || !feedbackMessage.isEmpty {
            feedbackTask?.cancel()
            feedbackTask = nil
            feedbackMessage = ""
            feedbackOpacity = 0
        }
        let wasVisible = isVisible
        // Do not carry facts into a dismissal animation or the next render task.
        switch presentation.content {
        case .memoryNotice, .persistentMemoryProposal, .persistentMemoryForgetProposal:
            clearText()
        default:
            break
        }
        presentation = next

        guard next.content != .hidden else {
            completedResult = nil
            onInteractionAvailabilityChanged?(false)
            dismissSurface()
            return
        }

        if !wasVisible {
            surfaceSize = collapsedSize
            contentOpacity = 0
            withAnimation(reducedMotion ? nil : ScribeNotchMotion.surface) {
                surfaceSize = ScribeNotchGeometry.surfaceSize
            }
        }

        // Result readiness is synchronous. Expansion can animate independently,
        // but neither source typing nor a fade owns text, hit testing, or keys.
        switch next.content {
        case let .replacing(_, result), let .ready(result):
            publishReadyResult(result)
            return
        default:
            onInteractionAvailabilityChanged?(allowsInteraction)
        }

        transitionTask = Task { @MainActor [weak self] in
            guard let self, !Task.isCancelled else { return }
            if !wasVisible, !self.reducedMotion {
                try? await Task.sleep(for: .milliseconds(120))
                guard !Task.isCancelled else { return }
            }
            withAnimation(self.reducedMotion ? nil : ScribeNotchMotion.content) {
                self.contentOpacity = 1
            }
            await self.render(next.content)
        }
    }

    func resetImmediately() {
        transitionTask?.cancel()
        feedbackTask?.cancel()
        transitionTask = nil
        feedbackTask = nil
        presentation = ScribeNotchPresentation(content: .hidden, pill: .hidden)
        completedResult = nil
        updateEditableDraft(nil)
        isRefining = false
        onInteractionAvailabilityChanged?(false)
        surfaceSize = collapsedSize
        contentOpacity = 0
        displayedSource = ""
        displayedResult = ""
        sourceOpacity = 1
        resultOpacity = 0
        actionsOpacity = 0
        feedbackMessage = ""
        feedbackOpacity = 0
        completedSourceTypeOn = false
        cloudRefinementPreview = nil
        requiresCloudRefinementReview = false
        canRefineReviewedDraft = false
        canUndoRefinement = false
        revisionNavigation = nil
        updateComparison(options: nil, comparison: nil)
        refinementUnavailableReason = nil
        reviewNotice = nil
        providerRetryRevision = nil
        lastRefinementInstruction = nil
        exactLiteralSummary = nil
        selectedTextContextStatus = nil
        sessionMemoryContextStatus = nil
        sessionFactsReviewSource = nil
        unsentRecovery = nil
        cursorCopyReason = nil
        selectedTextReviewSource = nil
        isInspectingSource = false
        isInspectingFacts = false
    }

    func showFeedback(_ message: String, needsReview: Bool = false) {
        feedbackTask?.cancel()
        feedbackNeedsReview = needsReview
        feedbackMessage = message
        withAnimation(reducedMotion ? nil : ScribeNotchMotion.feedback) {
            feedbackOpacity = 1
        }
        feedbackTask = Task { @MainActor [weak self] in
            try? await Task.sleep(for: .milliseconds(needsReview ? 3_000 : 1_100))
            guard let self, !Task.isCancelled else { return }
            withAnimation(self.reducedMotion ? nil : ScribeNotchMotion.feedback) {
                self.feedbackOpacity = 0
            }
            try? await Task.sleep(for: .milliseconds(150))
            guard !Task.isCancelled else { return }
            self.feedbackMessage = ""
        }
    }

    private var collapsedSize: NSSize {
        hasHardwareNotch
            ? ScribeNotchMotion.collapsedHardwareSize
            : ScribeNotchMotion.collapsedFloatingSize
    }

    private func dismissSurface() {
        withAnimation(reducedMotion ? nil : ScribeNotchMotion.content) {
            contentOpacity = 0
            actionsOpacity = 0
            sourceOpacity = 0
            resultOpacity = 0
        }
        guard !reducedMotion else {
            surfaceSize = collapsedSize
            return
        }
        transitionTask = Task { @MainActor [weak self] in
            try? await Task.sleep(for: .milliseconds(110))
            guard let self, !Task.isCancelled else { return }
            withAnimation(ScribeNotchMotion.surface) {
                self.surfaceSize = self.collapsedSize
            }
        }
    }

    private func render(_ content: ScribeNotchContent) async {
        switch content {
        case .hidden:
            return
        case .transcribing:
            statusText = "Transcribing"
            completedSourceTypeOn = false
            clearText()
        case let .typingTranscript(text, isSlow):
            statusText = isRefining
                ? (isSlow ? "Still refining" : "Refining")
                : (isSlow ? "Still composing" : "Composing")
            completedSourceTypeOn = false
            actionsOpacity = 0
            resultOpacity = 0
            displayedResult = ""
            sourceOpacity = 1
            if displayedSource != text {
                await type(
                    text,
                    into: \.displayedSource,
                    maximumDuration: ScribeNotchMotion.sourceTypingMaximumDuration,
                    preservingExistingPrefix: true
                )
            }
        case .replacing, .ready:
            // Published by apply before scheduling any cosmetic work.
            return
        case let .persistentMemoryProposal(proposal):
            statusText = proposal.replacingFact == nil ? "Review saved fact" : "Review correction"
            displayedSource = ""
            if let previous = proposal.replacingFact {
                displayedResult = "Replace this saved fact:\n\n\(previous)\n\nWith:\n\n\(proposal.fact)"
            } else {
                displayedResult = "Save this exact fact for this document for up to 30 days?\n\n\(proposal.fact)"
            }
            if let deadline = proposal.confirmationDeadline {
                displayedResult = "Confirm by \(deadline.formatted(date: .omitted, time: .standard)).\n\n" + displayedResult
            }
            sourceOpacity = 0
            resultOpacity = 1
            withAnimation(reducedMotion ? nil : ScribeNotchMotion.content) {
                actionsOpacity = 1
            }
        case let .persistentMemoryForgetProposal(proposal):
            statusText = proposal.title
            displayedSource = ""
            displayedResult = proposal.detail
            if let deadline = proposal.confirmationDeadline {
                displayedResult = "Confirm by \(deadline.formatted(date: .omitted, time: .standard)).\n\n" + displayedResult
            }
            sourceOpacity = 0
            resultOpacity = 1
            withAnimation(reducedMotion ? nil : ScribeNotchMotion.content) {
                actionsOpacity = 1
            }
        case let .memoryNotice(notice):
            statusText = notice.title
            displayedSource = ""
            displayedResult = notice.detail
            sourceOpacity = 0
            resultOpacity = 1
            withAnimation(reducedMotion ? nil : ScribeNotchMotion.content) {
                actionsOpacity = 1
            }
        case let .insertionRecovery(message, result):
            statusText = "Check insertion"
            displayedSource = ""
            displayedResult = "\(message)\n\n\(result.text)"
            sourceOpacity = 0
            resultOpacity = 1
            withAnimation(reducedMotion ? nil : ScribeNotchMotion.content) {
                actionsOpacity = 1
            }
        case .inserting:
            statusText = "Inserting"
            withAnimation(reducedMotion ? nil : ScribeNotchMotion.content) {
                actionsOpacity = 0
            }
        case let .failure(message, _, _):
            statusText = "Compose needs attention"
            displayedSource = ""
            displayedResult = message
            sourceOpacity = 0
            resultOpacity = 1
            withAnimation(reducedMotion ? nil : ScribeNotchMotion.content) {
                actionsOpacity = 1
            }
        }
    }

    private func publishReadyResult(_ result: ScribeResult) {
        displayedSource = ""
        displayedResult = result.text
        sourceOpacity = 0
        resultOpacity = 1
        actionsOpacity = 1
        contentOpacity = 1
        statusText = readyStatusText
        onInteractionAvailabilityChanged?(true)
        guard completedResult != result else { return }
        completedResult = result
        onReplacementCompleted?()
    }

    private func clearText() {
        displayedSource = ""
        displayedResult = ""
        sourceOpacity = 1
        resultOpacity = 0
        actionsOpacity = 0
    }

    private func type(
        _ text: String,
        into keyPath: ReferenceWritableKeyPath<ScribeNotchViewModel, String>,
        maximumDuration: Double,
        preservingExistingPrefix: Bool = false
    ) async {
        let characters = Array(text)
        guard !characters.isEmpty else {
            self[keyPath: keyPath] = ""
            return
        }
        if reducedMotion {
            self[keyPath: keyPath] = text
            return
        }

        let existingCharacters = Array(self[keyPath: keyPath])
        let startingCount: Int
        if preservingExistingPrefix,
           existingCharacters.count <= characters.count,
           Array(characters.prefix(existingCharacters.count)) == existingCharacters {
            startingCount = existingCharacters.count
        } else {
            self[keyPath: keyPath] = ""
            startingCount = 0
        }
        guard startingCount < characters.count else {
            self[keyPath: keyPath] = text
            return
        }
        let totalDuration = ScribeNotchMotion.typingDuration(
            characterCount: characters.count,
            maximumDuration: maximumDuration
        )
        let remainingCount = characters.count - startingCount
        let remainingDuration = totalDuration
            * (Double(remainingCount) / Double(characters.count))
        let updateCount = min(
            remainingCount,
            ScribeNotchMotion.maximumTypingUpdates
        )
        let charactersPerUpdate = max(1, Int(ceil(Double(remainingCount) / Double(updateCount))))
        let nanoseconds = UInt64(
            remainingDuration / Double(max(1, Int(ceil(Double(remainingCount) / Double(charactersPerUpdate)))))
                * 1_000_000_000
        )

        var end = startingCount
        while end < characters.count {
            guard !Task.isCancelled else { return }
            end = min(characters.count, end + charactersPerUpdate)
            self[keyPath: keyPath] = String(characters.prefix(end))
            if end < characters.count {
                try? await Task.sleep(nanoseconds: nanoseconds)
            }
        }
    }
}

struct DraftChangeChoices: View {
    let comparison: ScribeDraftComparison
    @Binding var selected: Set<Int>
    let identifierPrefix: String

    private func fragment(_ text: String) -> String {
        let visible = text.replacingOccurrences(of: "\n", with: "↵").replacingOccurrences(of: "\t", with: "⇥")
        return visible.allSatisfy(\.isWhitespace) ? visible.replacingOccurrences(of: " ", with: "·") : visible
    }

    private func label(_ change: ScribeDraftComparison.Change) -> String {
        if change.earlier.isEmpty { return "Remove “\(fragment(change.now))”" }
        if change.now.isEmpty { return "Restore “\(fragment(change.earlier))”" }
        return "Replace “\(fragment(change.now))” with “\(fragment(change.earlier))”"
    }

    var body: some View {
        ForEach(comparison.changes) { change in
            Toggle(isOn: Binding(get: { selected.contains(change.id) }, set: { value in
                if value { selected.insert(change.id) } else { selected.remove(change.id) }
            })) {
                VStack(alignment: .leading, spacing: 2) {
                    Text(verbatim: label(change))
                    if change.context != "▸" {
                        Text(verbatim: change.context).foregroundStyle(FlowTheme.textSecondary)
                    }
                }
                .fixedSize(horizontal: false, vertical: true)
            }
            .toggleStyle(.cadenceCheckbox)
            .accessibilityIdentifier("\(identifierPrefix)-restore-change-\(change.id)")
        }
    }
}

struct ScribeChangePicker: View {
    let comparison: ScribeDraftComparison
    let onReview: (Set<Int>) -> Void
    @State private var selected: Set<Int> = []

    var body: some View {
        DisclosureGroup("Choose changes to restore") {
            VStack(alignment: .leading, spacing: 8) {
                DraftChangeChoices(comparison: comparison, selected: $selected, identifierPrefix: "scribe")
                Button("Review selected changes") { onReview(selected) }
                    .buttonStyle(.cadencePlain)
                    .foregroundStyle(FlowTheme.accent)
                    .disabled(selected.isEmpty)
                    .accessibilityHint("Opens the combined text for editing before you save")
                    .accessibilityIdentifier("scribe-review-selected-changes")
            }
            .padding(.top, 5)
        }
        .font(.caption)
    }
}

private struct ScribeInlineDraftEditor: View {
    let readingPoints: CGFloat
    let version: ScribeDraftVersion
    let usesFacts: Bool
    let onSave: (String) -> Bool
    let onCancel: () -> Void
    @State private var text: String
    @State private var failed = false
    @FocusState private var focused: Bool

    init(version: ScribeDraftVersion, proposedEdit: String?, usesFacts: Bool, readingPoints: CGFloat,
         onSave: @escaping (String) -> Bool, onCancel: @escaping () -> Void) {
        self.readingPoints = readingPoints
        self.version = version
        self.usesFacts = usesFacts
        self.onSave = onSave
        self.onCancel = onCancel
        _text = State(initialValue: proposedEdit ?? version.text)
    }

    private var validationMessage: String? {
        if failed { return "Draft changed. Cancel and reopen." }
        do {
            _ = try ScribeOutputPolicy.validatedManualEdit(text)
            return nil
        } catch ScribeProviderError.emptyResult {
            return "Enter some text"
        } catch ScribeProviderError.resultTooLarge {
            return "Shorten to 64 KB"
        } catch {
            return "Remove control characters"
        }
    }

    @ViewBuilder private var editor: some View {
        if #available(macOS 15, *), usesFacts {
            TextEditor(text: $text).writingToolsBehavior(.disabled)
        } else {
            TextEditor(text: $text)
        }
    }

    var body: some View {
        let warning = validationMessage
        VStack(spacing: 6) {
            editor
                .font(.system(size: max(13, readingPoints)))
                .foregroundStyle(FlowTheme.textPrimary)
                .scrollContentBackground(.hidden)
                .autocorrectionDisabled()
                .focused($focused)
                .padding(4)
                .background(Color.white.opacity(0.08), in: RoundedRectangle(cornerRadius: 6))
                .accessibilityLabel("Edit Compose draft")
                .accessibilityHint("Command Return saves the draft. Escape cancels the edit.")
                .accessibilityIdentifier("scribe-inline-editor")
            HStack(spacing: 10) {
                Text(warning ?? (usesFacts ? "Local edit · Excluded from history" : "Local edit"))
                    .foregroundStyle(FlowTheme.textSecondary)
                    .lineLimit(2)
                Spacer(minLength: 0)
                Button("Cancel", action: onCancel)
                    .accessibilityIdentifier("scribe-cancel-edit")
                    .keyboardShortcut(.cancelAction)
                Button("Save edit") { failed = !onSave(text) }
                    .fontWeight(.semibold)
                    .foregroundStyle(FlowTheme.accent)
                    .disabled(warning != nil)
                    .keyboardShortcut(.return, modifiers: .command)
                    .help("Save edit and return to review (⌘Return)")
                    .accessibilityHint("Command Return saves the edit without inserting")
                    .accessibilityIdentifier("scribe-save-edit")
            }
            .font(.system(size: 11))
            .buttonStyle(.cadencePlain)
            .frame(minHeight: 26)
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 9)
        .task(id: version.id) {
            // Focus after AppKit finishes replacing the review controls.
            await Task.yield()
            guard !Task.isCancelled else { return }
            focused = true
        }
        .onExitCommand(perform: onCancel)
    }
}

struct ScribeNotchView: View {
    @ObservedObject var model: ScribeNotchViewModel
    @Environment(\.dynamicTypeSize) private var textCategory
    private var readingPoints: CGFloat { model.readingSize.points(for: textCategory) }
    private enum MemoryAction: Hashable { case discard, save, keep, forget }
    @FocusState private var memoryAction: MemoryAction?
    @AccessibilityFocusState private var spokenMemoryAction: MemoryAction?
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        ZStack(alignment: .top) {
            if model.hasHardwareNotch {
                notchAttachmentShoulders
            }
            surface
                .frame(
                    width: ScribeNotchGeometry.surfaceSize.width,
                    height: ScribeNotchGeometry.surfaceSize.height
                )
                .scaleEffect(
                    x: model.surfaceSize.width / ScribeNotchGeometry.surfaceSize.width,
                    y: model.surfaceSize.height / ScribeNotchGeometry.surfaceSize.height,
                    anchor: .top
                )
            if let recording = model.recordingIndicator, model.feedbackMessage.isEmpty {
                HStack(spacing: 6) {
                    Image(systemName: "record.circle.fill").foregroundStyle(.red)
                    Text(recording.title)
                        .font(.system(size: 11, weight: .semibold))
                        .foregroundStyle(FlowTheme.textPrimary)
                        .lineLimit(1)
                }
                .padding(.horizontal, 12)
                .frame(height: 26)
                .background(Capsule().fill(Color(nsColor: NSColor(hex: ScribeNotchPalette.surfaceHex, alpha: 1))))
                .offset(y: (model.presentation.content == .hidden ? 34 : model.surfaceSize.height) + 7)
                .allowsHitTesting(false)
                .accessibilityElement(children: .ignore)
                .accessibilityLabel(recording.title)
                .accessibilityIdentifier("cadence-notch-recording")
            } else {
                feedback.offset(y: model.surfaceSize.height + 7)
            }
        }
        .frame(
            width: ScribeNotchMotion.canvasSize.width,
            height: ScribeNotchMotion.canvasSize.height,
            alignment: .top
        )
        .onAppear { model.setReducedMotion(reduceMotion) }
        .onChange(of: memoryAction) { _, action in
            // Presenting the notch must leave focus in the editor. Only
            // follow an explicit move to a decision inside the panel.
            if let action { spokenMemoryAction = action }
        }
        .onChange(of: reduceMotion) { _, reduced in
            model.setReducedMotion(reduced)
        }
    }

    private var notchAttachmentShoulders: some View {
        HStack(spacing: 0) {
            ScribeNotchAttachmentShoulder(edge: .leading)
                .fill(Color(nsColor: NSColor(hex: ScribeNotchPalette.surfaceHex, alpha: 1)))
                .frame(
                    width: ScribeNotchGeometry.hardwareAttachmentShoulderRadius,
                    height: ScribeNotchGeometry.hardwareAttachmentShoulderRadius
                )
            Color.clear
                .frame(width: model.surfaceSize.width)
            ScribeNotchAttachmentShoulder(edge: .trailing)
                .fill(Color(nsColor: NSColor(hex: ScribeNotchPalette.surfaceHex, alpha: 1)))
                .frame(
                    width: ScribeNotchGeometry.hardwareAttachmentShoulderRadius,
                    height: ScribeNotchGeometry.hardwareAttachmentShoulderRadius
                )
        }
        .frame(
            width: model.surfaceSize.width
                + (ScribeNotchGeometry.hardwareAttachmentShoulderRadius * 2),
            alignment: .top
        )
        .opacity(model.contentOpacity)
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }

    @ViewBuilder
    private var feedback: some View {
        if !model.feedbackMessage.isEmpty {
            HStack(spacing: 6) {
                Image(systemName: model.feedbackNeedsReview ? "info.circle" : "checkmark")
                    .font(.system(size: 9, weight: .bold))
                    .foregroundStyle(model.feedbackNeedsReview ? FlowTheme.textPrimary : FlowTheme.success)
                    .accessibilityHidden(true)
                Text(model.feedbackMessage)
                    .font(.system(size: 10, weight: .semibold))
                    .foregroundStyle(FlowTheme.textPrimary)
            }
            .padding(.horizontal, 10)
            .frame(height: 28)
            .background {
                Capsule(style: .continuous)
                    .fill(Color(nsColor: NSColor(hex: ScribeNotchPalette.surfaceHex, alpha: 1)))
                    .overlay {
                        Capsule(style: .continuous)
                            .stroke(Color.white.opacity(0.12), lineWidth: 0.5)
                    }
            }
            .opacity(model.feedbackOpacity)
            .allowsHitTesting(false)
            .accessibilityElement(children: .combine)
            .accessibilityIdentifier("scribe-notch-feedback")
        }
    }

    private var surface: some View {
        ZStack {
            background
            // A recording badge can keep this panel alive for hours. A
            // transparent review still drives its spinner and exposes controls.
            // Keep the collapsing background, retire the entire review subtree.
            if model.isVisible {
                VStack(spacing: 0) {
                    if model.hasHardwareNotch {
                        Color.clear
                            .frame(height: ScribeNotchGeometry.hardwareNotchContentInset)
                            .accessibilityHidden(true)
                    }
                    if let preview = model.cloudRefinementPreview {
                        ScribeCloudRefinementReview(preview: preview, readingPoints: readingPoints) { id, send in
                            model.onCloudRefinementDecision?(id, send)
                        }
                        .id(preview.id)
                    } else if let version = model.editableDraft, model.editingID == version.id {
                        ScribeInlineDraftEditor(
                            version: version, proposedEdit: model.proposedEdit,
                            usesFacts: model.sessionFactsReviewSource != nil, readingPoints: readingPoints
                        ) { text in
                            model.saveEdit(text, id: version.id)
                        } onCancel: {
                            model.endEditing(version.id)
                        }
                        .id(version.id)
                    } else if model.screenDraftPhase != .idle {
                        screenDraftCanvas
                    } else if case .transcribing = model.presentation.content {
                        transcribingCanvas
                    } else {
                        header
                        textViewport
                        actions
                    }
                }
                .opacity(model.contentOpacity)
            }
        }
        .clipShape(surfaceShape)
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("scribe-notch-surface")
        .accessibilityHidden(!model.isVisible)
    }

    private var transcribingCanvas: some View {
        ZStack {
            Circle()
                .fill(FlowTheme.accent.opacity(0.08))
                .frame(width: 72, height: 72)
                .blur(radius: 18)
                .accessibilityHidden(true)

            VStack(spacing: 12) {
                ScribeTranscribingStatusView(fontSize: 12, spacing: 8)
                if model.isRefining {
                    cancelRefinementButton
                }
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .padding(.bottom, 12)
        .transition(.opacity)
    }

    private var screenDraftCanvas: some View {
        let phaseID = model.screenPhaseID
        return VStack(alignment: .leading, spacing: 9) {
            HStack {
                Text("Use visible context")
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundStyle(FlowTheme.textPrimary)
                Spacer()
                Button("Back") { model.onCancelScreenDraft?(phaseID) }
                    .font(.system(size: 10, weight: .medium))
                    .buttonStyle(.cadencePlain)
                    .foregroundStyle(FlowTheme.textSecondary)
                    .accessibilityIdentifier("scribe-screen-back")
            }
            switch model.screenDraftPhase {
            case .idle:
                EmptyView()
            case .awaitingCaptureApproval:
                Text("Choose one window. Cadence will read its visible text on this Mac for this draft. The screenshot is not saved.")
                    .font(.system(size: 11))
                    .foregroundStyle(FlowTheme.textSecondary)
                Spacer(minLength: 0)
                screenDraftAction("Choose window", identifier: "scribe-screen-approve-reading") {
                    model.onApproveScreenReading?(phaseID)
                }
            case .choosingAndReading:
                Text("Choose the original window in the system picker. Cadence will read only that window on this Mac.")
                    .font(.system(size: 11))
                    .foregroundStyle(FlowTheme.textSecondary)
                HStack(spacing: 8) {
                    ProgressView().controlSize(.small)
                    Text("Waiting for window selection")
                        .font(.system(size: 10))
                        .foregroundStyle(FlowTheme.textSecondary)
                }
                .padding(.top, 4)
                Spacer(minLength: 0)
            case let .awaitingProviderApproval(sourcePreview):
                Text("Send this recognized text to Apple Intelligence on this Mac to draft a response? It will not be saved as memory.")
                    .font(.system(size: 11))
                    .foregroundStyle(FlowTheme.textSecondary)
                ScrollView {
                    Text(sourcePreview)
                        .font(.system(size: 11))
                        .foregroundStyle(FlowTheme.textPrimary)
                        .textSelection(.enabled)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
                .accessibilityIdentifier("scribe-screen-source-preview")
                screenDraftAction("Use text for draft", identifier: "scribe-screen-approve-provider") {
                    model.onApproveScreenProviderUse?(phaseID)
                }
            case .drafting:
                Text("Drafting from the text you approved…")
                    .font(.system(size: 11))
                    .foregroundStyle(FlowTheme.textSecondary)
                HStack(spacing: 8) {
                    ProgressView().controlSize(.small)
                    Text("Apple Intelligence is writing")
                        .font(.system(size: 10))
                        .foregroundStyle(FlowTheme.textSecondary)
                }
                .padding(.top, 4)
                Spacer(minLength: 0)
            case let .ready(text):
                Text("Screen-grounded draft · Review and copy")
                    .font(.system(size: 11))
                    .foregroundStyle(FlowTheme.textSecondary)
                ScrollView {
                    Text(text)
                        .font(.system(size: 12))
                        .foregroundStyle(FlowTheme.textPrimary)
                        .textSelection(.enabled)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
                .accessibilityIdentifier("scribe-screen-draft")
                screenDraftAction("Copy draft", identifier: "scribe-screen-copy") {
                    model.onCopyScreenDraft?(phaseID)
                }
            case .unavailable:
                Text("Screen context is unavailable for this request. Your previous draft is still here.")
                    .font(.system(size: 11))
                    .foregroundStyle(FlowTheme.textSecondary)
                Spacer(minLength: 0)
            }
        }
        .padding(.horizontal, 13)
        // The containing surface has already reserved the hardware-notch
        // inset. Adding it again clips the preview and copy-only draft.
        .padding(.top, model.hasHardwareNotch ? 9 : 10)
        .padding(.bottom, 11)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .privacySensitive()
        .id(phaseID)
        .accessibilityIdentifier("scribe-screen-review")
    }

    private func screenDraftAction(
        _ title: String, identifier: String, action: @escaping () -> Void
    ) -> some View {
        Button(title, action: action)
            .font(.system(size: 11, weight: .semibold))
            .foregroundStyle(FlowTheme.accent)
            .buttonStyle(.cadencePlain)
            .frame(maxWidth: .infinity, alignment: .trailing)
            .accessibilityIdentifier(identifier)
    }

    private var header: some View {
        HStack(spacing: 7) {
            phaseStatus
                .id(model.statusText)
                .transition(reduceMotion ? .identity : .opacity)
            Spacer(minLength: 8)
            if model.showsDraftActions, let version = model.editableDraft {
                Button { model.beginEditing(version.id) } label: {
                    Label("Edit", systemImage: "pencil")
                        .font(.system(size: 11, weight: .semibold))
                        .frame(height: 28)
                }
                .buttonStyle(.cadencePlain)
                .help("Edit this draft locally without generating it again")
                .accessibilityValue(model.exactLiteralSummary ?? "")
                .accessibilityIdentifier("scribe-edit-draft")
            }
            if model.canUseScreenContext {
                let sourceRevision = model.reviewRevision
                Button("Use screen") { model.onBeginScreenDraft?(sourceRevision) }
                    .font(.system(size: 10, weight: .medium))
                    .foregroundStyle(FlowTheme.textSecondary)
                    .buttonStyle(.cadencePlain)
                    .help("Choose the original window and approve local visible-text reading")
                    .accessibilityIdentifier("scribe-use-screen-context")
            }
            if model.showsRefinementActions, let source = model.selectedTextReviewSource {
                ScribeSelectedTextSourceControl(source: source, identifier: "scribe-notch-selected-text-context",
                    canInspect: { model.onInspectSelectedTextSource?(source.id) ?? false },
                    onExclude: { model.onExcludeSelectedTextSource?($0) },
                    onRecordNewMessage: { model.onRecordWithoutSelectedSource?($0) },
                        onRefresh: { model.onRefreshSelectedTextSource?($0) },
                    onPresentationChange: { model.setInspectingSource($0, sourceID: source.id) },
                    onPreview: model.onPreviewSelectedTextSource)
            } else if model.showsRefinementActions, let status = model.selectedTextContextStatus {
                Text(status)
                    .font(.system(size: 9, weight: .medium))
                    .foregroundStyle(FlowTheme.textSecondary)
                    .lineLimit(1)
                    .help("This draft used selected text from TextEdit, processed on this Mac.")
                    .accessibilityIdentifier("scribe-notch-selected-text-context")
            }
            if model.showsRefinementActions, let source = model.sessionFactsReviewSource {
                let presentationID = model.factsPresentationID
                ScribeSessionFactsControl(
                    source: source, identifier: "scribe-notch-session-memory-context",
                    onRegenerate: { selection in
                        guard model.factsPresentationID == presentationID else { return }
                        model.onRegenerateExcludingFacts?(selection)
                    },
                    onPresentationChange: {
                        model.setInspectingFacts($0, sourceID: source.id, presentationID: presentationID)
                    }
                )
                .id(presentationID)
            } else if model.showsRefinementActions, let status = model.sessionMemoryContextStatus {
                Text(status)
                    .font(.system(size: 9, weight: .medium))
                    .foregroundStyle(FlowTheme.textSecondary)
                    .lineLimit(1)
                    .help("This draft used explicitly saved facts from this TextEdit document on this Mac.")
                    .accessibilityIdentifier("scribe-notch-session-memory-context")
            }
            if model.isRefining {
                cancelRefinementButton
            } else if let attemptID = model.presentation.literalReviewAttemptID {
                Button("Use my words") { model.onStopDrafting?(attemptID) }
                    .font(.system(size: 11, weight: .semibold))
                    .buttonStyle(.cadencePlain)
                    .foregroundStyle(FlowTheme.accent)
                    .frame(height: 28)
                    .help("Stop waiting and review the transcript before inserting")
                    .accessibilityHint("Stops drafting and opens your transcript for review")
                    .accessibilityIdentifier("scribe-notch-stop-drafting")
            }
        }
        .padding(.horizontal, 12)
        .frame(height: 34)
        .animation(
            reduceMotion ? nil : ScribeNotchMotion.content,
            value: model.statusText
        )
    }

    @ViewBuilder
    private var phaseStatus: some View {
        if model.statusText == "Transcribing" {
            ScribeTranscribingStatusView(fontSize: 10, spacing: 7)
        } else if model.statusText == "Composing"
                    || model.statusText == "Still composing" {
            ScribeScribingStatusView(isSlow: model.statusText == "Still composing")
        } else {
            HStack(spacing: 7) {
                phaseIcon.accessibilityHidden(true)
                Text(model.statusText)
                    .font(.system(size: 10, weight: .semibold))
                    .foregroundStyle(FlowTheme.textPrimary)
                    .accessibilityValue(model.showsDraftActions ? model.exactLiteralSummary ?? "" : "")
                    .accessibilityIdentifier("scribe-notch-phase")
            }
        }
    }

    // The adjacent text already describes the phase. An exposed checkmark
    // otherwise sounds like a selection, and some symbols speak their names.
    @ViewBuilder
    private var phaseIcon: some View {
        if let label = model.presentation.draftLabel, model.statusText == label.title {
            Image(systemName: label.symbol)
                .font(.system(size: 11, weight: .semibold))
                .foregroundStyle(label == .polished ? FlowTheme.accent : FlowTheme.textSecondary)
        } else if model.statusText == "Composed" || model.presentation.isTranscriptOnly {
            Image(systemName: "checkmark.circle.fill")
                .font(.system(size: 10, weight: .bold))
                .foregroundStyle(FlowTheme.success)
        } else {
            switch model.presentation.content {
            case let .memoryNotice(notice):
                Image(systemName: notice.isPausedDraft ? "pause.circle" : "checkmark")
                    .font(.system(size: 10, weight: .bold))
                    .foregroundStyle(FlowTheme.textPrimary)
            case .persistentMemoryProposal, .persistentMemoryForgetProposal:
                Image(systemName: "questionmark.circle")
                    .font(.system(size: 10, weight: .semibold))
                    .foregroundStyle(FlowTheme.textPrimary)
            case .insertionRecovery:
                phaseNotice("text.magnifyingglass")
            case .failure:
                phaseNotice("info.circle")
            default:
                if model.reviewNotice != nil { phaseNotice("doc.text") } else { HUDSpinnerView() }
            }
        }
    }

    private func phaseNotice(_ symbol: String) -> some View {
        Image(systemName: symbol)
            .font(.system(size: 11, weight: .medium))
            .foregroundStyle(FlowTheme.textSecondary)
            .accessibilityHidden(true)
    }

    private var textViewport: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 8) {
                if model.showsDraftActions, let reason = model.cursorCopyReason {
                    Text(reason.message)
                        .foregroundStyle(FlowTheme.textSecondary)
                        .accessibilityIdentifier("scribe-notch-cursor-notice")
                }
                if model.showsRefinementActions, let reviewNotice = model.reviewNotice {
                    Text(reviewNotice)
                        .foregroundStyle(FlowTheme.textSecondary)
                        .accessibilityIdentifier("scribe-notch-refinement-notice")
                    if let revision = model.providerRetryRevision, !model.isInspectingContext {
                        Button("Retry drafting") { model.onRetryReviewedGeneration?(revision) }
                            .font(.system(size: 12, weight: .semibold))
                            .buttonStyle(.cadencePlain)
                            .foregroundStyle(FlowTheme.accent)
                            .help("Send the original request again. A successful draft replaces this version.")
                            .accessibilityIdentifier("scribe-notch-retry-reviewed-generation")
                    }
                    if let retryID = model.refinementRetryID {
                        Button("Retry refinement") { model.onRetryRefinement?(retryID) }
                            .font(.system(size: 12, weight: .semibold))
                            .buttonStyle(.cadencePlain)
                            .foregroundStyle(FlowTheme.accent)
                            .help("Try the same instruction on this draft without recording again")
                            .accessibilityIdentifier("scribe-notch-retry-refinement")
                    }
                    if let instruction = model.lastRefinementInstruction {
                        Text("Last refinement: \(instruction)")
                            .foregroundStyle(FlowTheme.textSecondary)
                            .accessibilityIdentifier("scribe-notch-refinement-instruction")
                    }
                }
                ZStack(alignment: .topLeading) {
                    Text(model.displayedSource)
                        .foregroundStyle(FlowTheme.textSecondary)
                        .opacity(model.sourceOpacity)
                        .accessibilityHidden(model.sourceOpacity == 0)
                    Group {
                        if let options = model.comparisonOptions, model.showsDraftActions {
                            ScribeRevisionReview(options: options, comparison: model.comparison,
                                                 text: model.displayedResult, onToggle: model.onToggleComparison,
                                                 editableID: model.editableDraft?.id, onReview: model.reviewChanges,
                                                 onReviewFigures: model.reviewFigures)
                        } else {
                            Text(model.displayedResult)
                        }
                    }
                        .foregroundStyle(FlowTheme.textPrimary)
                        .opacity(model.resultOpacity)
                        .accessibilityHidden(model.resultOpacity == 0)
                }
            }
            .font(.system(size: readingPoints))
            .lineSpacing(3)
            .textSelection(.enabled)
            .frame(maxWidth: .infinity, alignment: .topLeading)
            .padding(.horizontal, 13)
            .padding(.vertical, 3)
        }
        .padding(.bottom, 4)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    @ViewBuilder
    private var actions: some View {
        let revision = model.reviewRevision
        HStack(spacing: 6) {
            if case let .persistentMemoryProposal(proposal) = model.presentation.content {
                notchIconAction(
                    systemName: "xmark", label: "Discard",
                    accessibilityIdentifier: "scribe-notch-memory-discard"
                ) { if revision == model.reviewRevision { model.onDiscard?() } }
                .memoryConfirmationDeadline(proposal.confirmationDeadline)
                .focused($memoryAction, equals: .discard)
                .accessibilityFocused($spokenMemoryAction, equals: .discard)
                .keyboardShortcut(.cancelAction)
                Spacer(minLength: 0)
                Button(proposal.replacingFact == nil ? "Save fact" : "Save correction") {
                    model.onSavePersistentMemory?(proposal.proposalID)
                }
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundStyle(FlowTheme.accent)
                    .buttonStyle(.cadencePlain)
                    .frame(height: 28)
                    .padding(.horizontal, 8)
                    .accessibilityLabel(proposal.replacingFact == nil
                        ? "Save this exact fact for this document"
                        : "Save this correction for this document")
                    .accessibilityIdentifier("scribe-notch-memory-save")
                    .memoryConfirmationDeadline(proposal.confirmationDeadline)
                    .focused($memoryAction, equals: .save)
                    .accessibilityFocused($spokenMemoryAction, equals: .save)
            } else if case let .persistentMemoryForgetProposal(proposal) = model.presentation.content {
                notchIconAction(
                    systemName: "xmark", label: "Keep facts",
                    accessibilityIdentifier: "scribe-notch-memory-forget-cancel"
                ) { if revision == model.reviewRevision { model.onDiscard?() } }
                .memoryConfirmationDeadline(proposal.confirmationDeadline)
                .focused($memoryAction, equals: .keep)
                .accessibilityFocused($spokenMemoryAction, equals: .keep)
                .keyboardShortcut(.cancelAction)
                Spacer(minLength: 0)
                CadenceActionButton(
                    forgetting: proposal, accessibilityIdentifier: "scribe-notch-memory-forget-confirm"
                ) { id in
                    guard revision == model.reviewRevision else { return }
                    model.onConfirmPersistentMemoryForget?(id)
                }
                .memoryConfirmationDeadline(proposal.confirmationDeadline)
                .focused($memoryAction, equals: .forget)
                .accessibilityFocused($spokenMemoryAction, equals: .forget)
            } else if case let .memoryNotice(notice) = model.presentation.content {
                if notice.isPausedDraft {
                    Button("Discard draft") { model.onDiscardPausedDraft?(notice.requestID) }
                        .font(.system(size: 11, weight: .semibold))
                        .buttonStyle(.cadencePlain)
                        .accessibilityIdentifier("scribe-notch-discard-paused-draft")
                }
                Spacer(minLength: 0)
                if notice.isPausedDraft {
                    Button("Review here") { model.onReviewPausedDraft?(notice.requestID) }
                        .font(.system(size: 11, weight: .semibold))
                        .foregroundStyle(FlowTheme.accent)
                        .buttonStyle(.cadencePlain)
                        .frame(height: 28)
                        .accessibilityIdentifier("scribe-notch-review-paused-draft")
                }
                Button(notice.isPausedDraft ? "Keep for recovery" : "Done") {
                    model.onDismissMemoryNotice?(notice.requestID)
                }
                    .keyboardShortcut(.cancelAction)
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundStyle(FlowTheme.accent)
                    .buttonStyle(.cadencePlain)
                    .frame(height: 28)
                    .padding(.horizontal, 8)
                    .accessibilityIdentifier("scribe-notch-memory-done")
            } else if case .failure = model.presentation.content {
                notchIconAction(
                    systemName: "xmark",
                    label: "Discard",
                    accessibilityIdentifier: "scribe-notch-discard"
                ) {
                    guard revision == model.reviewRevision else { return }
                    model.onDiscard?()
                }
                if model.failureLiteralTranscript != nil {
                    notchIconAction(
                        systemName: "doc.on.doc",
                        label: "Copy",
                        accessibilityIdentifier: "scribe-notch-copy-literal"
                    ) {
                        guard revision == model.reviewRevision else { return }
                        model.onCopy?()
                    }
                }
                Spacer(minLength: 0)
                if let recovery = model.unsentRecovery {
                    ScribeCopyUnsentButton(recovery: recovery, onCopy: model.onCopyUnsent)
                } else if let generation = model.presentation.literalFailureGeneration {
                    recoveryButton(
                        "Use my words",
                        help: "Review your transcript without asking the writing provider again",
                        accessibilityIdentifier: "scribe-notch-review-transcript"
                    ) { model.onReviewTranscript?(generation) }
                }
                switch model.failureRecovery {
                case let .providerStartup(offer):
                    if offer.allowsMemory {
                        recoveryButton(
                            "Memory only",
                            help: "Manage saved facts or say “Cadence, recover my draft” in the original document. Press the Compose shortcut to stop.",
                            accessibilityIdentifier: "scribe-notch-record-memory"
                        ) { model.onLocalRecording?(offer.id, true) }
                    }
                    if offer.action == .retry {
                        notchIconAction(
                            systemName: "arrow.clockwise",
                            label: "Try again",
                            accessibilityIdentifier: "scribe-notch-retry"
                        ) { model.onRetryStartup?(offer.id) }
                    } else {
                        notchIconAction(
                            systemName: "gearshape",
                            label: offer.action == .setup ? "Set up provider" : "Review provider",
                            accessibilityIdentifier: offer.action == .setup ? "scribe-notch-setup-provider" : "scribe-notch-review-provider"
                        ) { if revision == model.reviewRevision { model.onConfigureProvider?() } }
                    }
                    recoveryButton(
                        "Record words only",
                        help: "Transcribe on this Mac and review before inserting. Press the Compose shortcut to stop.",
                        accessibilityIdentifier: "scribe-notch-record-locally"
                    ) { model.onLocalRecording?(offer.id, false) }
                case .retryGeneration:
                    Button("Try again") {
                        guard revision == model.reviewRevision else { return }
                        model.onRetry?()
                    }
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundStyle(FlowTheme.accent)
                    .buttonStyle(.cadencePlain)
                    .frame(height: 28)
                    .padding(.horizontal, 8)
                    .contentShape(Rectangle())
                    .help("Try Compose again")
                    .accessibilityIdentifier("scribe-notch-retry")
                case .setUpProvider:
                    recoveryButton(
                        "Set up provider",
                        help: "Set up an AI provider for Compose",
                        accessibilityIdentifier: "scribe-notch-setup-provider"
                    ) {
                        guard revision == model.reviewRevision else { return }
                        model.onConfigureProvider?()
                    }
                case .reviewProvider:
                    recoveryButton(
                        "Review provider",
                        help: "Review the saved AI provider",
                        accessibilityIdentifier: "scribe-notch-review-provider"
                    ) {
                        guard revision == model.reviewRevision else { return }
                        model.onConfigureProvider?()
                    }
                case .returnToTargetApp:
                    recoveryButton(
                        "Return to app",
                        help: "Return to the original app if it is still available, then place the cursor",
                        accessibilityIdentifier: "scribe-notch-return-to-app"
                    ) {
                        guard revision == model.reviewRevision else { return }
                        model.onReturnToTargetApp?()
                    }
                case .openPermissions:
                    recoveryButton(
                        "Open permissions",
                        help: "Open Cadence permission setup",
                        accessibilityIdentifier: "scribe-notch-open-permissions"
                    ) {
                        guard revision == model.reviewRevision else { return }
                        model.onOpenPermissions?()
                    }
                case .none:
                    EmptyView()
                }
            } else {
                notchIconAction(
                    systemName: "xmark",
                    label: "Discard",
                    accessibilityIdentifier: "scribe-notch-discard"
                ) {
                    guard revision == model.reviewRevision else { return }
                    model.onDiscard?()
                }
                let copyTitle = model.selectedTextReviewSource?.isExcluded == true ? "Copy previous draft" : "Copy"
                let copyDraft = {
                    guard revision == model.reviewRevision else { return }
                    model.onCopy?()
                }
                let remainder: ScribeCoordinator.UnsentRecovery? = {
                    guard case .insertionRecovery = model.presentation.content else { return nil }
                    return model.unsentRecovery
                }()
                if model.cursorCopyReason == nil || remainder != nil {
                    notchIconAction(systemName: "doc.on.doc", label: copyTitle,
                                    accessibilityIdentifier: "scribe-notch-copy", action: copyDraft)
                }
                if model.showsRefinementActions, model.unsentRecovery == nil {
                    Button("Refine") { if revision == model.reviewRevision { model.onRefine?() } }
                        .font(.system(size: 11, weight: .semibold))
                        .buttonStyle(.cadencePlain)
                        .foregroundStyle(FlowTheme.textSecondary)
                        .disabled(!model.canRefineReviewedDraft)
                        .help(model.refinementHelp)
                        .accessibilityHint(model.refinementHelp)
                        .accessibilityIdentifier("scribe-notch-refine")
                }
                if model.showsDraftActions, let navigation = model.revisionNavigation {
                    HStack(spacing: 2) {
                        if let previous = navigation.previous {
                            notchIconAction(systemName: "arrow.uturn.backward", label: "Undo",
                                            accessibilityIdentifier: "scribe-notch-undo-refinement") {
                                model.onRestoreRevision?(navigation.current, previous)
                            }
                        }
                        if let next = navigation.next {
                            notchIconAction(systemName: "arrow.uturn.forward", label: "Redo",
                                            accessibilityIdentifier: "scribe-notch-redo-refinement") {
                                model.onRestoreRevision?(navigation.current, next)
                            }
                        }
                    }
                }
                Spacer(minLength: 0)
                if let recovery = remainder {
                    ScribeCopyUnsentButton(recovery: recovery, onCopy: model.onCopyUnsent)
                } else if let reason = model.cursorCopyReason {
                    // Keep a single Copy control. It replaces the unavailable
                    // Insert action without claiming the Return shortcut.
                    Button(action: copyDraft) {
                        ScribeReviewPrimaryLabel(title: "Copy", symbol: "doc.on.doc")
                    }
                    .buttonStyle(.cadencePlain)
                    .help(reason.message)
                    .accessibilityLabel(copyTitle)
                    .accessibilityHint(reason.message)
                    .accessibilityIdentifier("scribe-notch-copy")
                } else {
                    Button {
                        guard revision == model.reviewRevision else { return }
                        model.onInsert?()
                    } label: {
                        ScribeReviewPrimaryLabel(title: "Insert", symbol: "return")
                    }
                    .buttonStyle(.cadencePlain)
                    .help("Insert into the original app (Return)")
                    .accessibilityLabel("Insert")
                    .accessibilityHint("Press Return to insert into the original app")
                    .accessibilityIdentifier("scribe-notch-insert")
                    .disabled(!model.permitsReviewedInsertion)
                }
            }
        }
        .controlSize(.small)
        .padding(.horizontal, 10)
        .frame(height: 43)
        .opacity(model.isRefining ? 0 : model.actionsOpacity)
        .disabled(!model.showsReviewActions)
        .accessibilityHidden(!model.showsReviewActions)
        .allowsHitTesting(model.showsReviewActions)
        .overlay(alignment: .top) {
            Rectangle()
                .fill(Color.white.opacity(0.08))
                .frame(height: 0.5)
        }
    }

    private var cancelRefinementButton: some View {
        Button("Cancel refinement") { model.onCancelRefinement?() }
            .font(.system(size: 10, weight: .medium))
            .foregroundStyle(FlowTheme.textSecondary)
            .buttonStyle(.cadencePlain)
            .help("Keep the previous draft (Escape)")
            .accessibilityIdentifier("scribe-notch-cancel-refinement")
    }

    private func recoveryButton(
        _ title: String,
        help: String,
        accessibilityIdentifier: String,
        action: @escaping () -> Void
    ) -> some View {
        Button(title, action: action)
            .font(.system(size: 11, weight: .semibold))
            .foregroundStyle(FlowTheme.accent)
            .buttonStyle(.cadencePlain)
            .frame(height: 28)
            .padding(.horizontal, 8)
            .contentShape(Rectangle())
            .help(help)
            .accessibilityIdentifier(accessibilityIdentifier)
    }

    private func notchIconAction(
        systemName: String,
        label: String,
        accessibilityIdentifier: String,
        action: @escaping () -> Void
    ) -> some View {
        Button(action: action) {
            Image(systemName: systemName)
                .font(.system(size: 10, weight: .semibold))
                .foregroundStyle(FlowTheme.textSecondary)
                .frame(width: 27, height: 27)
                .background {
                    Circle()
                        .fill(Color.white.opacity(0.035))
                        .overlay {
                            Circle()
                                .stroke(Color.white.opacity(0.16), lineWidth: 0.75)
                        }
                }
        }
        .buttonStyle(.cadencePlain)
        .contentShape(Circle())
        .help(label)
        .accessibilityLabel(label)
        .accessibilityIdentifier(accessibilityIdentifier)
    }

    private var background: some View {
        Color(nsColor: NSColor(hex: ScribeNotchPalette.surfaceHex, alpha: 1))
    }

    private var surfaceShape: UnevenRoundedRectangle {
        let topRadius: CGFloat = model.hasHardwareNotch
            ? 0
            : ScribeNotchGeometry.surfaceBottomCornerRadius
        return UnevenRoundedRectangle(
            cornerRadii: RectangleCornerRadii(
                topLeading: topRadius,
                bottomLeading: ScribeNotchGeometry.surfaceBottomCornerRadius,
                bottomTrailing: ScribeNotchGeometry.surfaceBottomCornerRadius,
                topTrailing: topRadius
            ),
            style: .continuous
        )
    }
}

/// Use the space already reserved for the primary action. The return
/// symbol appears only when insertion is available for this review.
private struct ScribeReviewPrimaryLabel: View {
    let title: String
    let symbol: String
    @Environment(\.isEnabled) private var isEnabled
    @State private var hovered = false

    var body: some View {
        HStack(spacing: 5) {
            Text(title)
            if isEnabled {
                Image(systemName: symbol)
                    .font(.system(size: 9, weight: .bold))
                    .accessibilityHidden(true)
            }
        }
        .font(.system(size: 11, weight: .semibold))
        .foregroundStyle(isEnabled ? Color.black : FlowTheme.textSecondary)
        .frame(height: 28)
        .padding(.horizontal, 10)
        .background(isEnabled ? (hovered ? FlowTheme.brandPressed : FlowTheme.brand) : FlowTheme.accentSubtle,
                    in: Capsule(style: .continuous))
        .contentShape(Capsule(style: .continuous))
        .onHover { hovered = $0 }
    }
}

private struct ScribeScribingStatusView: View {
    let isSlow: Bool
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        TimelineView(.animation(minimumInterval: 1 / 30, paused: reduceMotion)) { context in
            let phase = context.date.timeIntervalSinceReferenceDate
                .truncatingRemainder(dividingBy: 1.2) / 1.2
            let pulse = reduceMotion
                ? 1.0
                : 0.96 + (0.06 * ((sin(phase * .pi * 2) + 1) / 2))

            HStack(spacing: 7) {
                CadenceComposeIcon(size: 14)
                    .foregroundStyle(
                        LinearGradient(
                            colors: [
                                Color(red: 0.45, green: 0.68, blue: 1),
                                Color(red: 0.76, green: 0.48, blue: 1),
                                Color(red: 1, green: 0.48, blue: 0.72)
                            ],
                            startPoint: .leading,
                            endPoint: .trailing
                        )
                    )
                    .scaleEffect(pulse)
                    .shadow(
                        color: Color(red: 0.68, green: 0.5, blue: 1).opacity(0.24),
                        radius: 4
                    )

                Text(isSlow ? "Still composing" : "Composing")
                    .font(.system(size: 10, weight: .semibold))
                    .foregroundStyle(FlowTheme.textPrimary)
            }
        }
        .accessibilityElement(children: .combine)
        .accessibilityLabel(isSlow ? "Still composing" : "Composing")
    }
}

private struct ScribeNotchAttachmentShoulder: Shape {
    enum Edge {
        case leading
        case trailing
    }

    let edge: Edge

    func path(in rect: CGRect) -> Path {
        var path = Path()
        switch edge {
        case .leading:
            path.move(to: CGPoint(x: rect.minX, y: rect.minY))
            path.addLine(to: CGPoint(x: rect.maxX, y: rect.minY))
            path.addLine(to: CGPoint(x: rect.maxX, y: rect.maxY))
            path.addQuadCurve(
                to: CGPoint(x: rect.minX, y: rect.minY),
                control: CGPoint(x: rect.maxX, y: rect.minY)
            )
            path.closeSubpath()
        case .trailing:
            path.move(to: CGPoint(x: rect.minX, y: rect.minY))
            path.addLine(to: CGPoint(x: rect.maxX, y: rect.minY))
            path.addQuadCurve(
                to: CGPoint(x: rect.minX, y: rect.maxY),
                control: CGPoint(x: rect.minX, y: rect.minY)
            )
            path.closeSubpath()
        }
        return path
    }
}

struct ScribeCopyUnsentButton: View {
    let recovery: ScribeCoordinator.UnsentRecovery
    let onCopy: ((UUID) -> Void)?

    var body: some View {
        Button(recovery.usedOriginalWords ? "Copy unsent original" : "Copy unsent") {
            onCopy?(recovery.id)
        }
        .font(.system(size: 12, weight: .semibold))
        .buttonStyle(.cadencePlain)
        .foregroundStyle(FlowTheme.accent)
        .help("Copy only the part Cadence never attempted to type. Check the editor before pasting.")
        .accessibilityHint("Check the original app for missing or repeated words before pasting.")
        .accessibilityIdentifier("scribe-copy-unsent")
    }
}
