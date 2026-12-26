import Foundation
import OSLog

private let composeScreenDraftReviewLogger = Logger(
    subsystem: Bundle.main.bundleIdentifier ?? "Cadence", category: "ComposeScreenDraftReview"
)

enum ComposeScreenDraftReviewPhase: Equatable {
    case idle
    case awaitingCaptureApproval
    case choosingAndReading
    case awaitingProviderApproval(sourcePreview: String)
    case drafting
    case ready(String)
    case unavailable
}

/// Owns one explicit, copy-only screen-grounded draft attempt. A UI must call
/// the two approval methods from separate affirmative controls. Neither
/// constructing this service nor beginning an attempt reads screen content.
@MainActor
final class ComposeScreenDraftReviewController {
    private let consent: ComposeScreenContextConsentController
    private let screen: ComposeScreenContextActionController
    private let candidateIsCurrent: @MainActor (ScribeScreenContextReviewCandidate) -> Bool
    private let authorizeProviderDispatch: @MainActor (ScribeScreenContextReviewCandidate) async -> Bool
    private let permissions: @MainActor () -> ScribeContextPlatformPermissions
    private let now: @MainActor () -> Date
    private var candidate: ScribeScreenContextReviewCandidate?
    private var snapshot: ComposeScreenContextSnapshot?
    private var compilation: ComposeScreenTextDraftCompilation?
    private var operationRevision = UUID()
    private var task: Task<Void, Never>?
    private var expiryTask: Task<Void, Never>?
    private var reviewDeadline: ContinuousClock.Instant?

    var onPhaseChange: (@MainActor (ComposeScreenDraftReviewPhase) -> Void)?
    private(set) var phaseID = UUID()
    private(set) var phase: ComposeScreenDraftReviewPhase = .idle {
        didSet {
            phaseID = UUID()
            onPhaseChange?(phase)
        }
    }

    init(
        consent: ComposeScreenContextConsentController,
        screen: ComposeScreenContextActionController,
        candidateIsCurrent: @escaping @MainActor (ScribeScreenContextReviewCandidate) -> Bool,
        authorizeProviderDispatch: @escaping @MainActor (ScribeScreenContextReviewCandidate) async -> Bool,
        permissions: @escaping @MainActor () -> ScribeContextPlatformPermissions,
        now: @escaping @MainActor () -> Date = Date.init
    ) {
        self.consent = consent
        self.screen = screen
        self.candidateIsCurrent = candidateIsCurrent
        self.authorizeProviderDispatch = authorizeProviderDispatch
        self.permissions = permissions
        self.now = now
    }

    func begin(_ newCandidate: ScribeScreenContextReviewCandidate) -> Bool {
        cancel()
        guard candidateIsCurrent(newCandidate),
              newCandidate.providerAction.destination == .legacyLocal,
              newCandidate.providerAction.actionIdentity != nil else { return false }
        do {
            try consent.begin(
                actionID: newCandidate.request.id,
                capture: newCandidate.capture,
                eligibility: .eligible
            )
        } catch { return false }
        candidate = newCandidate
        limitReview(to: .now + .seconds(ComposeScreenContextConsentController.grantLifetime))
        phase = .awaitingCaptureApproval
        return true
    }

    private func limitReview(to proposed: ContinuousClock.Instant) {
        let deadline = min(reviewDeadline ?? proposed, proposed)
        reviewDeadline = deadline
        expiryTask?.cancel()
        let revision = operationRevision
        expiryTask = Task { [weak self] in
            do { try await ContinuousClock().sleep(until: deadline) }
            catch { return }
            guard let self, !Task.isCancelled, self.operationRevision == revision,
                  self.reviewDeadline == deadline else { return }
            self.fail()
        }
    }

    private var withinReviewDeadline: Bool {
        guard let reviewDeadline else { return false }
        return ContinuousClock.now < reviewDeadline
    }

    func canRequestReading(phaseID: UUID) -> Bool {
        guard phaseID == self.phaseID, phase == .awaitingCaptureApproval,
              let candidate else { return false }
        guard candidateIsCurrent(candidate),
              consent.isCurrent(actionID: candidate.request.id, capture: candidate.capture) else {
            fail()
            return false
        }
        return true
    }

    /// Call only after the person confirms the local screenshot/OCR disclosure.
    func approveLocalReading() {
        guard case .awaitingCaptureApproval = phase,
              let candidate, candidateIsCurrent(candidate) else { fail(); return }
        do {
            try consent.approveLocalOCR(
                actionID: candidate.request.id, capture: candidate.capture
            )
        } catch { fail(); return }
        let revision = operationRevision
        phase = .choosingAndReading
        task = Task { [weak self] in
            guard let self, revision == operationRevision, !Task.isCancelled else { return }
            let outcome = await screen.captureForExplicitChoice(
                actionID: candidate.request.id,
                capture: candidate.capture,
                eligibility: .eligible
            )
            guard revision == operationRevision, !Task.isCancelled else { return }
            if case .unavailable(.cancelled) = outcome {
                // Closing the system picker is a choice to keep the existing
                // draft, not a failed screen-context attempt.
                cancel()
                return
            }
            guard candidateIsCurrent(candidate),
                  case let .captured(snapshot) = outcome,
                  snapshot.target.action.actionID == candidate.request.id,
                  snapshot.target.action.captureID == candidate.capture.id,
                  !snapshot.screenText.isEmpty else { fail(); return }
            // Recognition time consumes part of the source lifetime. Never
            // leave a preview visible for the longer consent window alone.
            let age = now().timeIntervalSince(snapshot.capturedAt)
            let maximum = ComposeScreenTextDraftCompiler.maximumSourceAge
            guard age >= 0, age < maximum, withinReviewDeadline,
                  consent.isCurrent(actionID: candidate.request.id, capture: candidate.capture) else {
                fail()
                return
            }
            limitReview(to: .now + .seconds(maximum - age))
            self.snapshot = snapshot
            phase = .awaitingProviderApproval(sourcePreview: snapshot.screenText)
        }
    }

    /// Call only after a second confirmation naming the exact local recipient
    /// and displaying the OCR text that will be provided to it.
    func approveProviderUse() {
        guard case .awaitingProviderApproval = phase, withinReviewDeadline,
              let candidate, let snapshot,
              candidateIsCurrent(candidate),
              let identity = candidate.providerAction.actionIdentity else { fail(); return }
        let provider = ScribeContextProviderBinding(
            actionIdentity: identity,
            recipientOrigin: candidate.providerAction.destination.recipientOrigin,
            providerDisclosureRevision: candidate.providerAction.destination.disclosureVersion
        )
        do {
            try consent.approveProviderUse(
                actionID: candidate.request.id, capture: candidate.capture,
                provider: provider, destination: .legacyLocal
            )
            // Adding the second approval advances the policy revision. Renew
            // capture authority for the same already-read snapshot; it does
            // not capture pixels again or expand the selected window.
            let currentPolicy = consent.policy(
                actionID: candidate.request.id, capture: candidate.capture
            )
            let captureAuthorization = try ScribeContextPolicy.authorize(
                .init(action: snapshot.target.action, operation: .capture(.screenText)),
                using: currentPolicy, permissions: permissions(), at: now()
            )
            let authorizedSnapshot = ComposeScreenContextSnapshot(
                id: snapshot.id, target: snapshot.target,
                screenText: snapshot.screenText, lines: snapshot.lines,
                capturedAt: snapshot.capturedAt,
                authorization: captureAuthorization,
                limitations: snapshot.limitations
            )
            let prepared = try ComposeScreenTextDraftCompiler.compile(
                request: candidate.request, snapshot: authorizedSnapshot,
                provider: provider, destination: .legacyLocal,
                policy: currentPolicy,
                permissions: permissions(), now: now()
            )
            self.snapshot = authorizedSnapshot
            compilation = prepared
            let revision = operationRevision
            phase = .drafting
            task = Task { [weak self] in
                guard let self, revision == operationRevision, !Task.isCancelled else { return }
                let authorized = await authorizeProviderDispatch(candidate)
                // Cancellation can retire this operation while the provider
                // is suspended. Only the current owner may fail its review.
                guard revision == operationRevision, !Task.isCancelled else { return }
                guard authorized, candidateIsCurrent(candidate),
                      revalidate(prepared, candidate: candidate, snapshot: authorizedSnapshot) else {
                    fail(); return
                }
                do {
                    let result = try await ScribeCoordinator.generate(
                        .init(id: candidate.request.id, input: prepared.input),
                        provider: candidate.providerAction.provider,
                        timeout: ScribeCoordinator.defaultGenerationTimeout
                    )
                    guard revision == operationRevision, !Task.isCancelled else { return }
                    guard candidateIsCurrent(candidate),
                          result.requestID == candidate.request.id,
                          revalidate(prepared, candidate: candidate, snapshot: authorizedSnapshot) else {
                        fail(); return
                    }
                    let text = try ComposeScreenTextDraftCompiler.validateOutput(
                        result.text, request: candidate.request, compilation: prepared
                    )
                    phase = .ready(text)
                } catch {
                    composeScreenDraftReviewLogger.debug("Explicit screen draft unavailable")
                    if revision == operationRevision { fail() }
                }
            }
        } catch { fail() }
    }

    func copyableDraft() -> String? {
        guard case let .ready(text) = phase,
              let candidate, let snapshot, let compilation,
              candidateIsCurrent(candidate),
              revalidate(compilation, candidate: candidate, snapshot: snapshot) else {
            fail()
            return nil
        }
        return text
    }

    func cancel() { retire(to: .idle) }

    private func fail() { retire(to: .unavailable) }

    private func retire(to terminal: ComposeScreenDraftReviewPhase) {
        operationRevision = UUID()
        task?.cancel()
        task = nil
        expiryTask?.cancel()
        expiryTask = nil
        reviewDeadline = nil
        consent.revoke(actionID: candidate?.request.id)
        candidate = nil
        snapshot = nil
        compilation = nil
        if phase != terminal { phase = terminal }
    }

    private func revalidate(
        _ compilation: ComposeScreenTextDraftCompilation,
        candidate: ScribeScreenContextReviewCandidate,
        snapshot: ComposeScreenContextSnapshot
    ) -> Bool {
        guard withinReviewDeadline else { return false }
        return (try? ComposeScreenTextDraftCompiler.revalidate(
            compilation, request: candidate.request, snapshot: snapshot,
            provider: compilation.provider, destination: .legacyLocal,
            policy: consent.policy(actionID: candidate.request.id, capture: candidate.capture),
            permissions: permissions(), now: now()
        )) != nil
    }
}
