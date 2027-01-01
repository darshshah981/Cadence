import AppKit
import Foundation

/// The frozen facts included in one reviewed local draft. The review surface
/// displays these exact values without looking up or retaining other memory.
/// `id` is the draft action ID, so a control from an earlier draft cannot act
/// on another draft sharing the same local memory-consent revision.
struct ScribeSessionFactsReviewSource: Equatable, Identifiable, Sendable {
    enum Kind: Equatable, Sendable { case session, saved, mixed }
    let id: UUID
    let facts: [String]
    let recordIDs: [UUID]
    let kind: Kind
    let versionID: UUID?
    let retainedVersionIDs: [UUID]
    var retainedVersionCount: Int { retainedVersionIDs.count }
    let factReviewReasons: [Int: ScribeSpokenCorrections.FactReviewReason]
    var tentativeFactIndices: Set<Int> { Set(factReviewReasons.keys) }

    struct Exclusion: Sendable {
        let sourceID: UUID
        let versionID: UUID?
        let recordIDs: Set<UUID>
        let retainedVersionIDs: [UUID]
    }

    func exclusion(_ ids: Set<UUID>) -> Exclusion {
        .init(sourceID: id, versionID: versionID, recordIDs: ids, retainedVersionIDs: retainedVersionIDs)
    }

    func matchingRecordIDs(at index: Int) -> Set<UUID> {
        guard allowsRegeneration, facts.indices.contains(index) else { return [] }
        return Set(facts.indices.filter { facts[$0] == facts[index] }.map { recordIDs[$0] })
    }
    private let providerAvailable: Bool
    private let details: [UUID: ComposeSessionMemoryDraftFacts.Detail]

    func detail(at index: Int) -> ComposeSessionMemoryDraftFacts.Detail? {
        guard recordIDs.indices.contains(index) else { return nil }
        return details[recordIDs[index]]
    }

    init(
        id: UUID, facts: [String], recordIDs: [UUID] = [], kind: Kind = .session,
        reviewedText: String? = nil, reviewReasons: [Int: ScribeSpokenCorrections.FactReviewReason]? = nil,
        versionID: UUID? = nil, providerAvailable: Bool = true,
        retainedVersionIDs: [UUID] = [], details: [UUID: ComposeSessionMemoryDraftFacts.Detail] = [:]
    ) {
        self.retainedVersionIDs = retainedVersionIDs
        self.providerAvailable = providerAvailable
        self.details = details
        self.versionID = versionID
        factReviewReasons = reviewReasons ?? reviewedText.map {
            ScribeSpokenCorrections.factReviewReasons(facts, draft: $0)
        } ?? [:]
        self.id = id
        self.facts = facts
        self.kind = kind
        // A malformed producer can never make an index select another fact.
        self.recordIDs = recordIDs.count == facts.count
            && Set(recordIDs).count == recordIDs.count ? recordIDs : []
    }

    var status: String {
        switch kind {
        case .session: "Session facts · This Mac"
        case .saved: "Saved facts · This Mac"
        case .mixed: "Saved and session facts · This Mac"
        }
    }

    var allowsRegeneration: Bool { providerAvailable && !facts.isEmpty && recordIDs.count == facts.count }
}

/// Only fixed text and counts may leave the review in an unsolicited
/// announcement. Drafts, destinations, error details, instructions, selections,
/// memory and exact values are read only on deliberate navigation.
enum ScribeReviewSpeech {
    static func literalCount(_ count: Int) -> String? {
        guard count > 0 else { return nil }
        return count == 1 ? "1 exact literal" : "\(count) exact literals"
    }

    static func message(
        for state: ScribeSessionState,
        updatedDraft: Bool = false,
        transcriptOnly: Bool = false,
        hasRecoveryWords: Bool = false,
        literalCount: Int = 0,
        uncertainInsertion: Bool = false,
        emptySpeech: Bool = false,
        noMicrophoneSignal: Bool = false
    ) -> String? {
        switch state {
        case .idle, .listening, .transcribing, .generating, .inserting:
            // Start and stop are announced by the actual recording indicator.
            return nil
        case .generatingSlow:
            return "Still composing. You can keep waiting or cancel."
        case .reviewing:
            let title = transcriptOnly ? "Transcript ready." : (updatedDraft ? "Draft updated." : "Compose draft ready.")
            let summary = Self.literalCount(literalCount).map { " \($0)." } ?? ""
            return title + summary + " Review in Cadence with Shift Command R."
        case .insertionRecovery:
            return uncertainInsertion
                ? "Insertion unconfirmed. Check the destination before copying your draft."
                : "Could not insert. Your draft is still available in Cadence."
        case .persistentMemoryProposal:
            return "Review this fact before saving. Escape cancels."
        case .persistentMemoryForgetProposal:
            return "Review before forgetting facts. Escape keeps them."
        case let .memoryNotice(notice):
            return notice.isPausedDraft ? "A paused draft is available in Cadence." : "Review memory status in Cadence."
        case .succeeded:
            return "Insertion requested. Check the destination."
        case .cancelled:
            return "Compose cancelled."
        case let .failed(_, error):
            if noMicrophoneSignal { return "No microphone signal. Check the input device and mute setting." }
            if emptySpeech { return "No speech detected. Try recording again." }
            switch error {
            case .offline: return "Compose is offline. Check your connection."
            case .timedOut: return "Compose timed out. Review recovery options in Cadence."
            default:
                return hasRecoveryWords
                    ? "Compose could not finish. Your original words are available in Cadence."
                    : "Compose needs attention. Review the error in Cadence."
            }
        }
    }
}

enum ScribeNotchContent: Equatable, Sendable {
    case hidden
    case transcribing
    case typingTranscript(String, isSlow: Bool)
    case replacing(source: String, result: ScribeResult)
    case ready(ScribeResult)
    case persistentMemoryProposal(ComposePersistentMemoryReviewProposal)
    case persistentMemoryForgetProposal(ComposePersistentMemoryForgetReview)
    case memoryNotice(ComposeSessionMemoryNotice)
    case insertionRecovery(message: String, result: ScribeResult)
    case inserting
    case failure(
        message: String,
        literalTranscript: String?,
        recovery: ScribeNotchFailureRecovery
    )
}

enum ScribeNotchFailureRecovery: Equatable, Sendable {
    case none
    case retryGeneration
    case setUpProvider
    case reviewProvider
    case providerStartup(StartupOffer)

    struct StartupOffer: Equatable, Sendable {
        let id: UUID
        let allowsMemory: Bool
        let action: Action

        enum Action: Sendable { case setup, review, retry }

        init(id: UUID, failure: ScribeProviderFailure, allowsMemory: Bool) {
            self.id = id
            self.allowsMemory = allowsMemory
            switch ScribeNotchFailureRecovery.providerRecovery(for: failure) {
            case .setUpProvider: action = .setup
            case .retryGeneration: action = .retry
            default: action = .review
            }
        }
    }
    case returnToTargetApp
    case openPermissions

    static func providerRecovery(
        for failure: ScribeProviderFailure?
    ) -> Self? {
        guard let failure else { return nil }
        if failure.category == .setupRequired {
            return .setUpProvider
        }
        if failure.category == .balanceRequired { return .reviewProvider }
        switch failure.retryDisposition {
        case .reconnect, .changeConfiguration:
            return .reviewProvider
        case .manualNow, .manualAfterWait:
            return .retryGeneration
        case .none, .updateCadence:
            return nil
        }
    }

    static func contextRecovery(
        for error: ScribeContextError?
    ) -> Self? {
        switch error {
        case .accessibilityDenied:
            return .openPermissions
        case .noFocusedTarget, .targetChanged:
            return .returnToTargetApp
        case .captureCleared:
            // The old capture no longer authorizes work. Retrying the same
            // request cannot recover it; the message asks for a new invocation.
            return ScribeNotchFailureRecovery.none
        default:
            return nil
        }
    }
}

enum ScribePillPresentation: Equatable, Sendable {
    case hidden
    case listening
    case transcribing
    case scribed
    case failed
}

struct ScribeNotchPresentation: Equatable, Sendable {
    let content: ScribeNotchContent
    let pill: ScribePillPresentation
    var isTranscriptOnly = false
    var draftLabel: ScribeDraftLabel?
    var literalFailureGeneration: Int?
    var literalReviewAttemptID: UUID?

    /// A newly raised borderless panel otherwise announces only "dialog".
    /// Never put user text in a window title or the system window list.
    var windowTitle: String {
        switch content {
        case .hidden: "Cadence"
        case .transcribing: "Transcribing"
        case .typingTranscript(_, let slow): slow ? "Still composing" : "Composing"
        case .replacing, .ready: isTranscriptOnly ? "Transcript ready" : "Compose draft ready"
        case .insertionRecovery: "Check insertion"
        case .inserting: "Inserting"
        case .failure: "Compose needs attention"
        case .persistentMemoryProposal: "Review fact before saving"
        case .persistentMemoryForgetProposal: "Review before forgetting facts"
        case .memoryNotice: "Memory status"
        }
    }

    var allowsReviewActions: Bool {
        switch content {
        case .replacing, .ready, .persistentMemoryProposal, .persistentMemoryForgetProposal, .memoryNotice, .insertionRecovery, .failure:
            return true
        default:
            return false
        }
    }

    var requiresImmediateFocusHandoff: Bool {
        if case .inserting = content {
            return true
        }
        return false
    }

    static func project(
        state: ScribeSessionState,
        literalTranscript: String?,
        failureMessage: String?,
        canRetryGeneration: Bool = false,
        failureRecovery: ScribeNotchFailureRecovery? = nil,
        transcriptOnly: Bool = false,
        literalFailureGeneration: Int? = nil,
        literalReviewAttemptID: UUID? = nil
    ) -> Self {
        let literal = literalTranscript?
            .trimmingCharacters(in: .whitespacesAndNewlines)

        switch state {
        case .idle, .succeeded, .cancelled:
            return Self(content: .hidden, pill: .hidden)
        case .listening:
            return Self(content: .hidden, pill: .listening)
        case .transcribing:
            return Self(content: .transcribing, pill: .transcribing)
        case .generating:
            return Self(
                content: literal.map { .typingTranscript($0, isSlow: false) } ?? .transcribing,
                pill: .transcribing,
                literalReviewAttemptID: literal?.isEmpty == false ? literalReviewAttemptID : nil
            )
        case .generatingSlow:
            return Self(
                content: literal.map { .typingTranscript($0, isSlow: true) } ?? .transcribing,
                pill: .transcribing,
                literalReviewAttemptID: literal?.isEmpty == false ? literalReviewAttemptID : nil
            )
        case let .reviewing(result):
            if transcriptOnly {
                return Self(content: .ready(result), pill: .scribed, isTranscriptOnly: true)
            }
            return Self(
                content: .replacing(source: literal ?? "", result: result),
                pill: .transcribing
            )
        case let .persistentMemoryProposal(proposal):
            return Self(content: .persistentMemoryProposal(proposal), pill: .scribed)
        case let .persistentMemoryForgetProposal(proposal):
            return Self(content: .persistentMemoryForgetProposal(proposal), pill: .scribed)
        case let .memoryNotice(notice):
            return Self(content: .memoryNotice(notice), pill: .scribed)
        case let .insertionRecovery(result):
            return Self(
                content: .insertionRecovery(
                    message: failureMessage
                        ?? "Return to the original app and insertion point. Your draft is still here.",
                    result: result
                ),
                pill: .failed
            )
        case .inserting:
            return Self(content: .inserting, pill: .scribed)
        case .failed:
            return Self(
                content: .failure(
                    message: failureMessage ?? "Compose could not finish this draft.",
                    literalTranscript: literal,
                    recovery: failureRecovery
                        ?? (canRetryGeneration ? .retryGeneration : .none)
                ),
                pill: .failed,
                literalFailureGeneration: literal?.isEmpty == false ? literalFailureGeneration : nil
            )
        }
    }
}

enum ScribeNotchAutoDismissPolicy {
    static let attentionDelay: Duration = .seconds(6)

    static func delay(
        for presentation: ScribeNotchPresentation
    ) -> Duration? {
        if case let .failure(_, literalTranscript, recovery) = presentation.content {
            let hasRetainedText = !(literalTranscript?
                .trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ?? true)
            return hasRetainedText || recovery != .none ? nil : attentionDelay
        }
        return nil
    }
}

enum ScribeCopyOutsideDismissalPolicy {
    static func shouldDismiss(
        clickLocation: NSPoint,
        panelFrame: NSRect?
    ) -> Bool {
        guard let panelFrame else { return true }
        return !panelFrame.contains(clickLocation)
    }
}

enum ScribeNotchGeometry {
    static let surfaceSize = NSSize(width: 330, height: 176)
    static let floatingTopGap: CGFloat = 8
    static let hardwareNotchContentInset: CGFloat = 34
    static let surfaceBottomCornerRadius: CGFloat = 17
    static let hardwareAttachmentShoulderRadius =
        surfaceBottomCornerRadius - 4

    static func expandedFrame(
        screenFrame: NSRect,
        surfaceSize requestedSize: NSSize = surfaceSize,
        hasHardwareNotch: Bool
    ) -> NSRect {
        let size = NSSize(
            width: min(max(0, requestedSize.width), screenFrame.width),
            height: min(max(0, requestedSize.height), screenFrame.height)
        )
        let x = min(
            max(screenFrame.midX - size.width / 2, screenFrame.minX),
            screenFrame.maxX - size.width
        )
        let gap = hasHardwareNotch ? 0 : floatingTopGap
        let y = max(screenFrame.minY, screenFrame.maxY - size.height - gap)
        return NSRect(origin: NSPoint(x: floor(x), y: floor(y)), size: size)
    }
}

enum ScribeNotchPalette {
    static let surfaceHex: UInt32 = 0x000000
}

enum ScribeHUDProjection {
    static func visualState(
        for state: ScribeSessionState,
        replacementCompleted: Bool,
        failureMessage: String? = nil
    ) -> HUDVisualState {
        switch state {
        case .idle, .cancelled, .persistentMemoryProposal, .persistentMemoryForgetProposal, .memoryNotice:
            return .idle
        case .listening:
            return .scribeRecording
        case .transcribing, .generating, .generatingSlow:
            return .scribeTranscribing
        case .reviewing:
            return replacementCompleted ? .scribed : .scribeTranscribing
        case .inserting:
            return .scribed
        case .succeeded:
            return .idle
        case .insertionRecovery:
            return .error(message: "Check insertion")
        case let .failed(_, error):
            return .error(message: failureMessage ?? error.userMessage)
        }
    }
}

enum ScribeHUDRestorationAction: Equatable {
    case hide
    case leaveCurrentHUD
    case showIdle
    case showReadyLogo

    static func resolve(
        requiredPermissionsGranted: Bool,
        isDictationIdle: Bool,
        discardedComposedDraft: Bool = false
    ) -> Self {
        guard isDictationIdle else { return .leaveCurrentHUD }
        if discardedComposedDraft { return .hide }
        return requiredPermissionsGranted ? .showReadyLogo : .showIdle
    }
}

/// An interrupted refinement may restore only its own retained draft, after
/// Dictation has relinquished both recording and its terminal HUD feedback.
struct ScribeRefinementInterruption: Equatable {
    enum Resolution: Equatable {
        case wait
        case restoreReview
        case forget
    }

    let actionID: UUID

    func resolution(
        dictationState: DictationSessionState,
        dictationHUD: HUDVisualState,
        activeActionID: UUID?,
        scribeState: ScribeSessionState,
        isRefining: Bool
    ) -> Resolution {
        guard activeActionID == actionID else { return .forget }
        guard dictationState == .idle, dictationHUD == .idle, !isRefining else {
            return .wait
        }
        switch scribeState {
        case .reviewing, .insertionRecovery: return .restoreReview
        default: return .forget
        }
    }
}
