import Foundation

actor ScribeProviderSetupAttemptFence {
    private var valid = true
    func check() -> Bool { valid }
    func invalidate() { valid = false }
}

@MainActor
final class ScribeProviderSetupSession {
    private(set) var credentialBuffer = ""
    private(set) var modelSearchQuery = ""
    private(set) var selectedModelID: String?
    private(set) var attemptRevision = 0
    private(set) var providerKind: ScribeProviderKind?
    /// A setup-only receipt is created only after the visible recipient
    /// disclosure has been acknowledged. It never survives a provider change
    /// or setup dismissal.
    private(set) var disclosureAuthorization: ScribeProviderConsentReceipt?
    private var validationTask: Task<Void, Never>?
    private var retirement: Task<Void, Never>?
    weak var catalog: ScribeModelCatalogService?
    private var currentFence: ScribeProviderSetupAttemptFence?
    private let consentAuthority: ScribeProviderConsentAuthority
    private let cancelConnectionAttempt: @Sendable () async -> Void

    init(
        consentAuthority: ScribeProviderConsentAuthority,
        cancelConnectionAttempt: @escaping @Sendable () async -> Void = {}
    ) {
        self.consentAuthority = consentAuthority
        self.cancelConnectionAttempt = cancelConnectionAttempt
    }

    func begin(
        providerKind: ScribeProviderKind,
        credential: String,
        operation: @escaping @Sendable (
            _ revision: Int,
            _ credential: String,
            _ attemptFence: @escaping @Sendable () async -> Bool
        ) async -> Void
    ) {
        invalidateValidation()
        self.providerKind = providerKind
        credentialBuffer = credential
        attemptRevision += 1
        let revision = attemptRevision
        let attemptFence = ScribeProviderSetupAttemptFence()
        currentFence = attemptFence
        validationTask = Task { [weak self] in
            await operation(revision, credential, { await attemptFence.check() })
            self?.completeAttempt(revision: revision)
        }
    }

    func prepareAttempt(providerKind: ScribeProviderKind, credential: String) -> Int {
        invalidateValidation()
        self.providerKind = providerKind
        credentialBuffer = credential
        attemptRevision += 1
        return attemptRevision
    }

    func completeAttempt(revision: Int) {
        guard attemptRevision == revision else { return }
        credentialBuffer = ""
        validationTask = nil
        attemptRevision += 1
        let fence = currentFence
        currentFence = nil
        if let fence { Task { await fence.invalidate() } }
    }

    // Invalidate the UI revision synchronously. New disclosure must wait for
    // prior consent revocation, even across a rapid close and reopen.
    func retire(to kind: ScribeProviderKind?) {
        let fence = cancelValidation()
        credentialBuffer = ""
        modelSearchQuery = ""
        selectedModelID = nil
        disclosureAuthorization = nil
        providerKind = kind
        attemptRevision += 1
        let prior = retirement
        retirement = Task { [cancelConnectionAttempt, consentAuthority, catalog] in
            await fence?.invalidate()
            await prior?.value
            await cancelConnectionAttempt()
            await catalog?.clearSetupCatalog()
            await consentAuthority.revokeAllEphemeral()
        }
    }

    func waitForRetirement() async {
        await retirement?.value
    }

    func providerSwitched(to providerKind: ScribeProviderKind) async {
        retire(to: providerKind)
        await waitForRetirement()
    }

    func dismiss() async {
        retire(to: nil)
        await waitForRetirement()
    }

    func acceptsCallback(revision: Int) -> Bool {
        revision == attemptRevision && validationTask?.isCancelled != true
    }

    func credential(for kind: ScribeProviderKind) throws -> String {
        guard providerKind == kind, !credentialBuffer.isEmpty else {
            throw ScribeProviderConnectionError.staleAttempt
        }
        return credentialBuffer
    }

    func setModelSearchQuery(_ query: String) {
        // Search is session-only; do not allow unbounded UI state to outlive a
        // dismissed setup sheet.
        modelSearchQuery = String(query.prefix(256))
    }

    func selectModel(_ modelID: String?) {
        let normalized = modelID?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        selectedModelID = normalized.isEmpty ? nil : normalized
    }

    @discardableResult
    func authorizeDisclosure(_ receipt: ScribeProviderConsentReceipt) async -> Bool {
        let revision = attemptRevision
        guard providerKind == receipt.providerKind,
              receipt.disclosureRevision == ScribeProviderDisclosure.version(for: receipt.providerKind),
              await consentAuthority.verify(receipt), revision == attemptRevision,
              !Task.isCancelled else { return false }
        disclosureAuthorization = receipt
        return true
    }

    func authorizedReceipt(
        for providerKind: ScribeProviderKind,
        origin: String
    ) async -> ScribeProviderConsentReceipt? {
        guard self.providerKind == providerKind,
              let disclosureAuthorization,
              disclosureAuthorization.providerKind == providerKind,
              disclosureAuthorization.recipientOrigin == origin,
              disclosureAuthorization.disclosureRevision == ScribeProviderDisclosure.version(for: providerKind) else {
            return nil
        }
        let revision = attemptRevision
        guard await consentAuthority.verify(disclosureAuthorization),
              revision == attemptRevision, self.disclosureAuthorization == disclosureAuthorization,
              !Task.isCancelled else { return nil }
        return disclosureAuthorization
    }

    @discardableResult
    private func cancelValidation() -> ScribeProviderSetupAttemptFence? {
        validationTask?.cancel()
        validationTask = nil
        let fence = currentFence
        currentFence = nil
        return fence
    }

    private func invalidateValidation() {
        let fence = cancelValidation()
        Task { await fence?.invalidate() }
    }
}
