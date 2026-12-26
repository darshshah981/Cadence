import Foundation

@MainActor
protocol ComposeSelectedTextContextServing: AnyObject {
    var onAccessRevoked: ((UUID) -> Void)? { get set }
    func beginCapture(actionID: UUID, capture: ScribeContextSnapshot, destination: ScribeEgressDestination)
    func selectedText(for actionID: UUID) async -> ComposeContextSnapshot?
    func authorizationIsCurrent(for snapshot: ComposeContextSnapshot) -> Bool
    func preview(_ kind: ComposeReviewPreview.Kind, for snapshot: ComposeContextSnapshot) async -> ComposeReviewPreview?
    func compileRewrite(_ request: ScribeRequest, using snapshot: ComposeContextSnapshot,
                        destination: ScribeEgressDestination) throws -> ComposeGroundedCompilation
    func compilationIsCurrent(_ compilation: ComposeGroundedCompilation, using snapshot: ComposeContextSnapshot) -> Bool
    func revalidateSelection(_ snapshot: ComposeContextSnapshot) async -> ComposeSelectionRevalidationOutcome
    func replacementProgressReached(_ snapshot: ComposeContextSnapshot, posted: Int, acknowledged: Int) async -> Bool
    func clear(actionID: UUID?)
}

extension ComposeSelectedTextContextServing {
    func preview(_ kind: ComposeReviewPreview.Kind, for snapshot: ComposeContextSnapshot) async -> ComposeReviewPreview? { nil }
}

/// Owns one invocation's local source and its grants. No source text is stored
/// in preferences, logs, history, diagnostics, or a cloud request by this type.
@MainActor
final class ComposeSelectedTextContextController: ComposeSelectedTextContextServing {
    var onAccessRevoked: ((UUID) -> Void)?
    private(set) var preferences: ComposeSelectedTextContextPreferences
    private let reader: any ComposeSelectedTextReading
    private let permissions: @MainActor () -> ScribeContextPlatformPermissions
    private let now: @MainActor () -> Date
    private var policy = ScribeContextPolicySnapshot()
    private var target: ComposeContentCaptureTarget?
    private var captureTask: Task<ComposeContentCaptureOutcome, Never>?
    private var permissionTask: Task<Void, Never>?
    private var snapshot: ComposeContextSnapshot?
    private var pendingPreviewID: UUID?
    private lazy var contentService = ComposeContentCaptureService(
        reader: reader,
        policy: { [weak self] in self?.policy ?? .init() },
        permissions: { [weak self] in self?.permissions() ?? .init() },
        currentTarget: { [weak self] in self?.target },
        now: { [weak self] in self?.now() ?? Date() }
    )

    init(
        preferences: ComposeSelectedTextContextPreferences = .init(),
        reader: any ComposeSelectedTextReading = SystemComposeSelectedTextReader(),
        permissions: @escaping @MainActor () -> ScribeContextPlatformPermissions = { .init() },
        now: @escaping @MainActor () -> Date = Date.init
    ) {
        self.preferences = preferences
        self.reader = reader
        self.permissions = permissions
        self.now = now
    }

    func updatePreferences(_ preferences: ComposeSelectedTextContextPreferences) {
        guard self.preferences != preferences else { return }
        let actionID = target?.action.actionID
        self.preferences = preferences
        clear(actionID: nil)
        if let actionID { onAccessRevoked?(actionID) }
    }

    func beginCapture(actionID: UUID, capture: ScribeContextSnapshot, destination: ScribeEgressDestination) {
        clear(actionID: nil)
        guard destination == .legacyLocal, preferences.permitsTextEditCapture,
              ComposeSelectedTextEligibilityPolicy.permits(capture) else { return }
        let action = ScribeContextActionBinding(
            actionID: actionID, captureID: capture.id, target: capture.target,
            opaqueSurfaceID: nil, eligibility: .eligible
        )
        let target = ComposeContentCaptureTarget(action: action, context: capture)
        self.target = target
        // Refresh can reuse the invocation and pinned editor. Give every
        // read a new receipt so even identical targets retire old results.
        policy = ScribeContextPolicySnapshot(isEnabled: true, captureGrants: [
            .init(id: UUID(), scope: .application(bundleIdentifier: ComposeTextEditApplicationIdentity.bundleIdentifier),
                  categories: [.selectedText], window: .init(acceptedAt: now(), expiresAt: .distantFuture),
                  invocation: action)
        ])
        let revision = policy.revision
        let service = contentService
        captureTask = Task { [weak self] in
            guard !Task.isCancelled, self?.policy.revision == revision else { return .unavailable(.cancelled) }
            return await service.captureSelectedText(from: target)
        }
        // Poll only a coarse permission bit while an opted-in action exists.
        // This performs no text reads and stops on clear, revocation, or finish.
        permissionTask = Task { [weak self] in
            while !Task.isCancelled {
                do { try await Task.sleep(for: .seconds(1)) } catch { return }
                guard let self, !Task.isCancelled, self.policy.revision == revision,
                      self.target?.action.actionID == actionID else { return }
                if !self.permissions().accessibility {
                    self.clear(actionID: actionID)
                    self.onAccessRevoked?(actionID)
                    return
                }
            }
        }
    }

    func selectedText(for actionID: UUID) async -> ComposeContextSnapshot? {
        guard !Task.isCancelled, target?.action.actionID == actionID else { return nil }
        if let snapshot { return authorizationIsCurrent(for: snapshot) ? snapshot : nil }
        guard let captureTask else { return nil }
        let revision = policy.revision
        let outcome = await captureTask.value
        guard !Task.isCancelled, policy.revision == revision,
              target?.action.actionID == actionID else { return nil }
        self.captureTask = nil
        guard case .captured(let snapshot) = outcome,
              authorizationIsCurrent(for: snapshot) else {
            clear(actionID: actionID)
            return nil
        }
        self.snapshot = snapshot
        return snapshot
    }

    func authorizationIsCurrent(for snapshot: ComposeContextSnapshot) -> Bool {
        guard target == snapshot.target, preferences.permitsTextEditCapture else { return false }
        do {
            try ScribeContextPolicy.revalidate(
                snapshot.authorization,
                for: .init(action: snapshot.target.action, operation: .capture(.selectedText)),
                using: policy, permissions: permissions(), at: now()
            )
            return true
        } catch { return false }
    }

    func revalidateSelection(_ snapshot: ComposeContextSnapshot) async -> ComposeSelectionRevalidationOutcome {
        guard self.snapshot?.id == snapshot.id, authorizationIsCurrent(for: snapshot) else {
            return .unavailable(.policy(.policyChanged))
        }
        let result = await contentService.revalidateSelectedText(snapshot)
        guard !Task.isCancelled else { return .unavailable(.cancelled) }
        guard self.snapshot?.id == snapshot.id, authorizationIsCurrent(for: snapshot) else {
            return .unavailable(.policy(.policyChanged))
        }
        return result
    }

    // A matching caret is necessary for TextEdit replacement, but cannot
    // establish byte equality. A shorter prefix must never consume the draft.
    func replacementCaretReached(_ snapshot: ComposeContextSnapshot, replacement: String) async -> Bool {
        await replacementProgressReached(snapshot, posted: replacement.utf16.count, acknowledged: 0)
    }

    func replacementProgressReached(_ snapshot: ComposeContextSnapshot, posted: Int, acknowledged: Int) async -> Bool {
        guard posted > 0, snapshot.selectedRange.isValid,
              var progress = InsertionCaretProgress(
                original: NSRange(location: snapshot.selectedRange.location, length: snapshot.selectedRange.length),
                posted: posted, acknowledged: acknowledged
              ) else { return false }
        let clock = ContinuousClock()
        let deadline = clock.now.advanced(by: .milliseconds(200))
        var delays = InsertionCaretProgress.replacementDelays.makeIterator()
        while true {
            guard !Task.isCancelled, self.snapshot == snapshot,
                  authorizationIsCurrent(for: snapshot) else { return false }
            let remaining = clock.now.duration(to: deadline)
            guard remaining >= .milliseconds(1) else { return false }
            var budget = ComposeContentCaptureBudget()
            budget.timeoutMilliseconds = Int(remaining / .milliseconds(1))
            budget.attributeTimeoutMilliseconds = min(budget.attributeTimeoutMilliseconds, budget.timeoutMilliseconds)
            guard let range = try? await reader.readSelectedRange(from: snapshot.target, budget: budget),
                  !Task.isCancelled, clock.now < deadline, self.snapshot == snapshot,
                  authorizationIsCurrent(for: snapshot), range.isValid else { return false }
            switch progress.observe(NSRange(location: range.location, length: range.length)) {
            case .confirmed: return true
            case .invalid: return false
            case .pending: break
            }
            guard let delay = delays.next() else { return false }
            do { try await clock.sleep(until: min(deadline, clock.now.advanced(by: .milliseconds(delay)))) }
            catch { return false }
        }
    }

    func compileRewrite(
        _ request: ScribeRequest, using snapshot: ComposeContextSnapshot,
        destination: ScribeEgressDestination
    ) throws -> ComposeGroundedCompilation {
        guard self.snapshot == snapshot, authorizationIsCurrent(for: snapshot) else {
            throw ComposeGroundedCompilationError.sourceChanged
        }
        return try ComposeContextCompiler.compileSelectedRewrite(
            request, snapshot: snapshot, egress: destination, policy: policy,
            permissions: permissions(), now: now()
        )
    }

    func compilationIsCurrent(_ compilation: ComposeGroundedCompilation, using snapshot: ComposeContextSnapshot) -> Bool {
        guard self.snapshot == snapshot, authorizationIsCurrent(for: snapshot) else { return false }
        do {
            try ComposeContextCompiler.revalidateSelectedRewrite(
                compilation, snapshot: snapshot, egress: .legacyLocal, policy: policy,
                permissions: permissions(), now: now()
            )
            return true
        } catch { return false }
    }

    /// Each explicit preview owns a single, short-lived category receipt.
    /// The selected-text policy, compiler input and durable preferences never
    /// acquire this receipt, even when the reader fails or returns late.
    func preview(_ kind: ComposeReviewPreview.Kind, for snapshot: ComposeContextSnapshot) async -> ComposeReviewPreview? {
        guard !Task.isCancelled, self.snapshot == snapshot, authorizationIsCurrent(for: snapshot),
              snapshot.target.source.recognitionSignature?.role == "AXTextArea" else { return nil }
        let original = snapshot.target.action
        let field = snapshot.id.uuidString
        let action = ScribeContextActionBinding(actionID: original.actionID, captureID: original.captureID,
                                               target: original.target, opaqueSurfaceID: field, eligibility: original.eligibility)
        let request = ScribeContextPolicyRequest(action: action, operation: .capture(kind.category))
        let started = now()
        let id = UUID()
        var previewPolicy = policy
        previewPolicy.revision = id
        previewPolicy.captureGrants = [
            .init(id: UUID(), scope: .surface(bundleIdentifier: ComposeTextEditApplicationIdentity.bundleIdentifier,
                                            opaqueSurfaceID: field),
                  categories: [kind.category], window: .init(acceptedAt: started, expiresAt: started.addingTimeInterval(1)),
                  invocation: action)
        ]
        let budget = ComposeContentCaptureBudget()
        let clock = ContinuousClock()
        let deadline = clock.now.advanced(by: .milliseconds(budget.timeoutMilliseconds))
        pendingPreviewID = id
        defer { if pendingPreviewID == id { pendingPreviewID = nil } }
        do {
            let receipt = try ScribeContextPolicy.authorize(
                request, using: previewPolicy, permissions: permissions(), at: started
            )
            guard let value = try await reader.readPreview(kind, for: snapshot, budget: budget),
                  !Task.isCancelled, value.kind == kind, clock.now < deadline, pendingPreviewID == id,
                  self.snapshot == snapshot, authorizationIsCurrent(for: snapshot) else { return nil }
            try ScribeContextPolicy.revalidate(
                receipt, for: request, using: previewPolicy, permissions: permissions(), at: now()
            )
            return value
        } catch { return nil }
    }

    func clear(actionID: UUID?) {
        if let actionID, target?.action.actionID != actionID { return }
        pendingPreviewID = nil
        captureTask?.cancel()
        captureTask = nil
        permissionTask?.cancel()
        permissionTask = nil
        snapshot = nil
        target = nil
        policy = ScribeContextPolicySnapshot()
    }
}
