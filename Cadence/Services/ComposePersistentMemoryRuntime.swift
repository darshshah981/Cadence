import Foundation
import OSLog

private let composePersistentMemoryRuntimeLogger = Logger(
    subsystem: Bundle.main.bundleIdentifier ?? "Cadence", category: "ComposePersistentMemoryRuntime"
)

/// Wall time catches forward jumps. Continuous time includes sleep and caps
/// remaining access when the wall clock moves backwards.
struct ComposeMemoryDeadline: Sendable {
    let date: Date
    let instant: ContinuousClock.Instant

    init(_ date: Date, now: Date = .now, previous: Self? = nil) {
        self.date = date
        let candidate = ContinuousClock.now.advanced(by: .seconds(max(0, date.timeIntervalSince(now))))
        if let previous {
            // Excluding an earlier fact may legitimately move the deadline.
            // Carry the previous clock basis across that transition.
            let delta = date.timeIntervalSince(previous.date)
            instant = min(previous.instant.advanced(by: .seconds(delta)), candidate)
        } else {
            instant = candidate
        }
    }

    func expired(at now: Date = .now) -> Bool {
        date <= now || instant <= ContinuousClock.now
    }
}

enum ComposePersistentMemoryRuntimeError: Error, Equatable {
    case unavailable, confirmationRequired, noCurrentAction, invalidFact
    case factNotFound, ambiguousFact
}

enum ComposePersistentMemoryActivationAuthority: Equatable {
    case notConfirmed, confirmedByUser
}

enum ComposePersistentMemoryDeletionAuthority: Equatable {
    case notConfirmed, confirmedByUser
}

@MainActor
protocol ComposePersistentMemoryContextServing: AnyObject {
    var acceptsExplicitSaves: Bool { get }
    var permitsLocalDraftUse: Bool { get }
    @discardableResult func begin(actionID: UUID, capture: ScribeContextSnapshot) -> Bool
    @discardableResult func rebindAction(
        from oldActionID: UUID, to newActionID: UUID,
        capture: ScribeContextSnapshot
    ) -> Bool
    func prepareSaveExplicitFact(
        _ text: String, actionID: UUID, capture: ScribeContextSnapshot
    ) throws -> ScribePersistentMemorySaveProposal
    func prepareCorrection(
        oldFact: String, newFact: String, actionID: UUID, capture: ScribeContextSnapshot
    ) throws -> (previous: ScribeSessionMemoryRecord, proposal: ScribePersistentMemorySaveProposal)
    func completeSave(
        _ proposal: ScribePersistentMemorySaveProposal,
        decision: ScribePersistentMemorySaveDecision,
        actionID: UUID, capture: ScribeContextSnapshot
    ) throws
    func inspect(actionID: UUID, capture: ScribeContextSnapshot) throws -> [ScribeSessionMemoryRecord]
    func draftFacts(
        for spokenRequest: String, actionID: UUID, capture: ScribeContextSnapshot,
        destination: ScribeEgressDestination
    ) throws -> ComposeSessionMemoryDraftFacts?
    func prepareForgetCurrentDocument(
        matching fact: String?, actionID: UUID, capture: ScribeContextSnapshot
    ) throws -> ScribePersistentMemoryForgetProposal
    func confirmForgetCurrentDocument(
        _ proposal: ScribePersistentMemoryForgetProposal,
        actionID: UUID, capture: ScribeContextSnapshot
    ) throws
    func clear(actionID: UUID?)
}

/// A validated local result can wait in RAM for an explicit, freshly authorized
/// return. Neither a provider binding nor a previous insertion target survives.
struct InterruptedDocumentDraft {
    let request: ScribeRequest
    let text: String
    let facts: ComposeSessionMemoryDraftFacts
    var factBudget: ComposeMemoryDeadline? = nil

    func recoveryDeadline(at now: Date) -> Date? {
        guard !facts.recordIDs.isEmpty else { return nil }
        var deadline = now.addingTimeInterval(120)
        if let factBudget {
            guard !factBudget.expired(at: now) else { return nil }
            let remaining = ContinuousClock.now.duration(to: factBudget.instant).components
            let seconds = Double(remaining.seconds) + Double(remaining.attoseconds) / 1e18
            guard seconds > 0 else { return nil }
            deadline = min(deadline, now.addingTimeInterval(seconds))
        }
        for id in facts.recordIDs {
            guard let detail = facts.details[id], detail.kind == .saved,
                  detail.expiresAt > now else { return nil }
            deadline = min(deadline, detail.expiresAt)
        }
        return deadline
    }
}

/// The menu must never retain the request, target, facts or draft text.
struct PausedDraftHandle: Equatable, Sendable {
    let id: UUID
    let expiresAt: Date
}

@MainActor
protocol InterruptedDocumentDraftServing: AnyObject {
    var pausedDraft: PausedDraftHandle? { get }
    func holdIfInterrupted(_ draft: InterruptedDocumentDraft, capture: ScribeContextSnapshot) -> Date?
    func discardPausedDraft(requestID: UUID)
    func recover(actionID: UUID, capture: ScribeContextSnapshot) -> InterruptedDocumentDraft?
}

/// Explicit durable-memory lifecycle for one supported surface. AppModel
/// constructs it inertly and opens only an already authorized domain. The
/// caller must bind identity at invocation,
/// show the exact save proposal, and obtain a fresh confirmation for both
/// storage activation and each fact before calling the corresponding methods.
@MainActor
final class ComposePersistentMemoryRuntime: ComposePersistentMemoryContextServing, InterruptedDocumentDraftServing {
    private let consent: ComposePersistentMemoryConsentController
    private let domainStore: ScribePersistentMemoryDomainStore
    private let scope: ScribeConversationActionScope
    private let securityBackend: any ScribePersistentMemorySecurityBackend
    private let permissions: @MainActor () -> ScribeContextPlatformPermissions
    private let now: @MainActor () -> Date
    private let onInvalidated: @MainActor () -> Void
    private var store: ScribePersistentMemoryStore?
    private var maintenance: ScribePersistentMemoryMaintenance?
    private var activeActionID: UUID?
    private var pendingForget: ScribePersistentMemoryForgetProposal?
    var onPausedDraftChange: ((PausedDraftHandle?) -> Void)?
    var onMaintenanceUnavailable: (() -> Void)?
    var pausedDraft: PausedDraftHandle? {
        held.map { PausedDraftHandle(id: $0.draft.request.id, expiresAt: $0.until) }
    }
    private var held: (key: ScribeConversationMemoryKey, draft: InterruptedDocumentDraft, until: Date)? {
        didSet { onPausedDraftChange?(pausedDraft) }
    }
    private var heldDeadline: ComposeMemoryDeadline?
    private var expiry: Task<Void, Never>?

    private func discardHeldDraft() {
        expiry?.cancel()
        expiry = nil
        heldDeadline = nil
        held = nil
    }

    func discardPausedDraft(requestID: UUID) {
        guard held?.draft.request.id == requestID else { return }
        discardHeldDraft()
    }

    func holdIfInterrupted(_ draft: InterruptedDocumentDraft, capture: ScribeContextSnapshot) -> Date? {
        guard permitsLocalDraftUse, draft.request.context == nil,
              draft.request.intent == .compose,
              draft.facts.localUseRevision == consent.localUseRevision,
              let key = scope.interruptedDocumentKey(actionID: draft.request.id, capture: capture)
        else { return nil }
        let start = now()
        guard let deadline = draft.recoveryDeadline(at: start) else { return nil }
        discardHeldDraft()
        held = (key, draft, deadline)
        refreshPausedDraftDeadline()
        return held == nil ? nil : deadline
    }

    func refreshPausedDraftDeadline() {
        guard let held else { return }
        expiry?.cancel()
        let current = now()
        let budget = ComposeMemoryDeadline(held.until, now: current, previous: heldDeadline)
        guard !budget.expired(at: current) else { discardHeldDraft(); return }
        heldDeadline = budget
        let id = held.draft.request.id
        let expires = budget.instant
        expiry = Task { [weak self] in
            do { try await ContinuousClock().sleep(until: expires) } catch { return }
            guard !Task.isCancelled else { return }
            self?.discardPausedDraft(requestID: id)
        }
    }

    func recover(actionID: UUID, capture: ScribeContextSnapshot) -> InterruptedDocumentDraft? {
        guard let held else { return nil }
        guard permitsLocalDraftUse, permissions().accessibility, heldDeadline?.expired(at: now()) == false else {
            discardHeldDraft()
            return nil
        }
        guard let access = scope.currentAccess(actionID: actionID, capture: capture),
              access.conversation.memoryKey == held.key else { return nil }
        defer { discardHeldDraft() }
        guard let current = try? draftFacts(
            for: held.draft.request.spokenTranscript, actionID: actionID,
            capture: capture, destination: .legacyLocal
        ), current == held.draft.facts, heldDeadline?.expired(at: now()) == false else { return nil }
        return held.draft
    }

    init(
        consent: ComposePersistentMemoryConsentController,
        domainStore: ScribePersistentMemoryDomainStore,
        adapter: any ScribeConversationBindingCapturing,
        enabled: @escaping @MainActor () -> Bool,
        permissions: @escaping @MainActor () -> ScribeContextPlatformPermissions,
        actionIsCurrent: @escaping @MainActor (UUID) -> Bool,
        targetIsCurrent: @escaping @MainActor (ScribeContextSnapshot) -> Bool,
        now: @escaping @MainActor () -> Date = Date.init,
        onInvalidated: @escaping @MainActor () -> Void = {},
        securityBackend: any ScribePersistentMemorySecurityBackend = SystemScribePersistentMemorySecurityBackend()
    ) throws {
        self.consent = consent
        self.domainStore = domainStore
        self.securityBackend = securityBackend
        self.permissions = permissions
        self.now = now
        self.onInvalidated = onInvalidated
        self.scope = try ScribeConversationActionScope(
            adapter: adapter, enabled: enabled, policy: { consent.policy },
            permissions: permissions, actionIsCurrent: actionIsCurrent,
            targetIsCurrent: targetIsCurrent, now: now
        )
    }

    var isOpen: Bool { consent.policy.isEnabled && store != nil && maintenance?.isRunning == true }
    var acceptsExplicitSaves: Bool { isOpen }
    var permitsLocalDraftUse: Bool { isOpen && consent.preferences.permitsLocalDraftUse }
    var maintenanceFailure: ScribePersistentMemoryMaintenance.Failure? { maintenance?.lastFailure }

    /// A previously confirmed domain may be reopened without creating one.
    /// Missing or corrupt data/key state is never replaced with an empty store.
    @discardableResult
    func openExisting() throws -> Bool {
        guard consent.policy.isEnabled else {
            stopMaintenance()
            clear()
            store = nil
            return false
        }
        guard let domain = try domainStore.load() else { return false }
        let keys = try domainStore.makeKeyStore(for: domain, backend: securityBackend)
        _ = try keys.keyData()
        try openStore(domain: domain, keys: keys)
        return true
    }

    /// Only the UI for the current local installation may call this after
    /// presenting the retention and backup terms. It creates no fact.
    func activate(authority: ComposePersistentMemoryActivationAuthority) throws {
        guard authority == .confirmedByUser else {
            throw ComposePersistentMemoryRuntimeError.confirmationRequired
        }
        guard consent.policy.isEnabled else { throw ComposePersistentMemoryRuntimeError.unavailable }
        let domain = try domainStore.create(authority: .confirmedByUser)
        let keys = try domainStore.makeKeyStore(for: domain, backend: securityBackend)
        _ = try keys.provision(authority: .confirmedByUser)
        try openStore(domain: domain, keys: keys)
        composePersistentMemoryRuntimeLogger.debug("Durable-memory domain opened")
    }

    @discardableResult
    func begin(actionID: UUID, capture: ScribeContextSnapshot) -> Bool {
        guard isOpen else { return false }
        guard scope.begin(actionID: actionID, capture: capture) != nil else { return false }
        pendingForget = nil
        activeActionID = actionID
        store?.invalidateOperations()
        return true
    }

    @discardableResult
    func rebindAction(
        from oldActionID: UUID, to newActionID: UUID,
        capture: ScribeContextSnapshot
    ) -> Bool {
        guard isOpen, activeActionID == oldActionID,
              scope.rebind(from: oldActionID, to: newActionID, capture: capture) != nil else {
            clear()
            return false
        }
        pendingForget = nil
        activeActionID = newActionID
        store?.invalidateOperations()
        return true
    }

    func prepareSaveExplicitFact(
        _ text: String, actionID: UUID, capture: ScribeContextSnapshot
    ) throws -> ScribePersistentMemorySaveProposal {
        let fact = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !fact.isEmpty, fact.utf8.count <= 4_096 else {
            throw ComposePersistentMemoryRuntimeError.invalidFact
        }
        let (store, access) = try currentStoreAndAccess(actionID: actionID, capture: capture)
        let createdAt = now()
        let record = ScribeSessionMemoryRecord(
            id: UUID(), scopeKey: access.conversation.memoryKey, text: fact,
            topics: ["general"], provenance: .explicitUser(statementID: UUID()),
            origin: .init(actionID: actionID, captureID: capture.id),
            createdAt: createdAt,
            expiresAt: createdAt.addingTimeInterval(ComposePersistentMemoryPreferences.retentionInterval),
            supersedesRecordID: nil
        )
        return try store.beginSave(record, for: access)
    }

    /// A correction is another reviewed save. The prior fact remains current
    /// until the replacement proposal is explicitly confirmed and committed.
    func prepareCorrection(
        oldFact: String, newFact: String,
        actionID: UUID, capture: ScribeContextSnapshot
    ) throws -> (previous: ScribeSessionMemoryRecord, proposal: ScribePersistentMemorySaveProposal) {
        let (store, access) = try currentStoreAndAccess(actionID: actionID, capture: capture)
        let read = try store.read(for: access)
        defer { store.releaseRead(read) }
        try store.revalidateRead(read, for: access)
        let facts = read.records.filter { $0.kind == .explicitUserFact }
        let correction = try ComposeMemoryFactMatch.correction(old: oldFact, new: newFact, facts: facts.map(\.text))
        let previous = facts[correction.index]
        let replacement = correction.text
        let createdAt = now()
        let record = ScribeSessionMemoryRecord(
            id: UUID(), scopeKey: access.conversation.memoryKey, text: replacement,
            topics: previous.topics, provenance: .explicitUser(statementID: UUID()),
            origin: .init(actionID: actionID, captureID: capture.id),
            createdAt: createdAt,
            expiresAt: createdAt.addingTimeInterval(ComposePersistentMemoryPreferences.retentionInterval),
            supersedesRecordID: previous.id
        )
        return (previous, try store.beginSave(record, for: access))
    }

    func completeSave(
        _ proposal: ScribePersistentMemorySaveProposal,
        decision: ScribePersistentMemorySaveDecision,
        actionID: UUID, capture: ScribeContextSnapshot
    ) throws {
        let (store, access) = try currentStoreAndAccess(actionID: actionID, capture: capture)
        try store.completeSave(proposal, decision: decision, for: access) {
            self.scope.isCurrent(access)
        }
        if held?.key == access.conversation.memoryKey { discardHeldDraft() }
    }

    func inspect(actionID: UUID, capture: ScribeContextSnapshot) throws -> [ScribeSessionMemoryRecord] {
        let (store, access) = try currentStoreAndAccess(actionID: actionID, capture: capture)
        let read = try store.read(for: access)
        defer { store.releaseRead(read) }
        try store.revalidateRead(read, for: access)
        return read.records
    }

    func draftFacts(
        for spokenRequest: String, actionID: UUID, capture: ScribeContextSnapshot,
        destination: ScribeEgressDestination
    ) throws -> ComposeSessionMemoryDraftFacts? {
        guard destination == .legacyLocal,
              consent.preferences.permitsLocalDraftUse else { return nil }
        // An unavailable or unsupported document follows the transcript-only
        // path. A previously fact-backed action still fails its pinned-snapshot
        // recheck if this changes before publication, Copy, or Insert.
        guard let (store, access) = try? currentStoreAndAccess(
            actionID: actionID, capture: capture
        ) else { return nil }
        let facts = try store.currentRecords(for: access).filter { $0.kind == .explicitUserFact }
        if ComposeSessionMemoryRelevance.needsClarification(facts, for: spokenRequest) {
            throw ComposeSessionMemoryContextError.ambiguousFollowUp
        }
        let relevant = ComposeSessionMemoryRelevance.select(facts, for: spokenRequest)
        guard !relevant.isEmpty else { return nil }
        guard relevant.count <= 6,
              relevant.reduce(0, { $0 + $1.text.utf8.count }) <= 8_192 else {
            throw ComposeSessionMemoryContextError.unavailable
        }
        return .init(records: relevant, kind: .saved, localUseRevision: consent.localUseRevision)
    }

    func prepareForgetCurrentDocument(
        matching fact: String?, actionID: UUID, capture: ScribeContextSnapshot
    ) throws -> ScribePersistentMemoryForgetProposal {
        let (store, access) = try currentStoreAndAccess(actionID: actionID, capture: capture)
        let read = try store.read(for: access)
        defer { store.releaseRead(read) }
        try store.revalidateRead(read, for: access)
        pendingForget = nil
        let deadline = try store.confirmationDeadline(for: read)
        let proposal: ScribePersistentMemoryForgetProposal
        if let fact {
            let key = ComposeMemoryFactMatch.key(fact)
            guard !key.isEmpty else { throw ComposePersistentMemoryRuntimeError.factNotFound }
            let matches = read.records.filter {
                $0.kind == .explicitUserFact && ComposeMemoryFactMatch.key($0.text) == key
            }
            guard let record = matches.first else { throw ComposePersistentMemoryRuntimeError.factNotFound }
            guard matches.count == 1 else { throw ComposePersistentMemoryRuntimeError.ambiguousFact }
            proposal = .init(token: read.token, activeFactCount: 1, selectedRecord: record,
                             confirmationDeadline: min(deadline, record.expiresAt),
                             reviewedRecordIDs: [record.id])
        } else {
            proposal = .init(token: read.token, activeFactCount: read.records.count,
                             confirmationDeadline: min(deadline, read.records.map(\.expiresAt).min() ?? deadline),
                             reviewedRecordIDs: Set(read.records.map(\.id)))
        }
        pendingForget = proposal
        return proposal
    }

    func confirmForgetCurrentDocument(
        _ proposal: ScribePersistentMemoryForgetProposal,
        actionID: UUID, capture: ScribeContextSnapshot
    ) throws {
        let (store, access) = try currentStoreAndAccess(actionID: actionID, capture: capture)
        guard proposal.token.scopeKey == access.conversation.memoryKey else {
            throw ScribePersistentMemoryError.scopeMismatch
        }
        guard pendingForget == proposal, let deadline = proposal.confirmationDeadline,
              deadline > now(), proposal.activeFactCount > 0 else { throw ScribePersistentMemoryError.staleToken }
        pendingForget = nil
        if let selected = proposal.selectedRecord {
            try store.forgetFact(selected, expectedRevision: proposal.token) {
                self.scope.isCurrent(access) && self.now() < deadline
            }
        } else {
            try store.forget(scopeKey: access.conversation.memoryKey, expectedRevision: proposal.token,
                             reviewedRecordIDs: proposal.reviewedRecordIDs) {
                self.scope.isCurrent(access) && self.now() < deadline
            }
        }
        if held?.key == access.conversation.memoryKey { discardHeldDraft() }
        clear(actionID: actionID)
    }

    func forgetCurrentDocument(actionID: UUID, capture: ScribeContextSnapshot) throws {
        let (store, access) = try currentStoreAndAccess(actionID: actionID, capture: capture)
        try store.forget(scopeKey: access.conversation.memoryKey) { self.scope.isCurrent(access) }
        if held?.key == access.conversation.memoryKey { discardHeldDraft() }
        // Forget also ends this action's authority. A delayed callback from
        // the same recording must not create a new proposal after deletion.
        clear(actionID: actionID)
    }

    /// Settings can erase every local record even after retention is disabled.
    /// A missing domain is absence, never a reason to create a key or store.
    @discardableResult
    func forgetAll(authority: ComposePersistentMemoryDeletionAuthority) throws -> Bool {
        guard authority == .confirmedByUser else {
            throw ComposePersistentMemoryRuntimeError.confirmationRequired
        }
        // Retire the old read authority before touching the disk or Keychain.
        // Even a missing domain or a failed deletion must not leave a paused
        // result or pending proposal available under the previous generation.
        discardHeldDraft()
        clear()
        let driverWillInvalidate = maintenance?.isRunning == true
        stopMaintenance()
        store = nil
        if !driverWillInvalidate { onInvalidated() }
        guard let domain = try domainStore.load() else { return false }
        let keys = try domainStore.makeKeyStore(for: domain, backend: securityBackend)
        _ = try keys.keyData()
        let deletionStore = makeStore(domain: domain, keys: keys)
        try deletionStore.forgetAll()
        // The deletion has committed. Reopening is a separate operation and
        // its failure must never prompt the user to repeat the deletion.
        if consent.policy.isEnabled {
            do { try openStore(domain: domain, keys: keys) }
            catch { store = nil }
        }
        return true
    }

    func clear(actionID: UUID? = nil) {
        if let actionID, activeActionID != actionID { return }
        scope.clear(actionID: actionID)
        pendingForget = nil
        activeActionID = nil
        store?.invalidateOperations()
    }

    func updatePreferences(_ preferences: ComposePersistentMemoryPreferences) {
        guard consent.preferences != preferences else { return }
        discardHeldDraft()
        clear()
        consent.updatePreferences(preferences)
        if !consent.policy.isEnabled {
            stopMaintenance()
            store = nil
        }
        onInvalidated()
    }

    private func currentStoreAndAccess(
        actionID: UUID, capture: ScribeContextSnapshot
    ) throws -> (ScribePersistentMemoryStore, ScribeSessionMemoryAccess) {
        guard isOpen, let store else {
            throw ComposePersistentMemoryRuntimeError.unavailable
        }
        guard let access = scope.currentAccess(actionID: actionID, capture: capture) else {
            store.invalidateOperations()
            throw ComposePersistentMemoryRuntimeError.noCurrentAction
        }
        return (store, access)
    }

    private func makeStore(
        domain: ScribePersistentMemoryDomain,
        keys: KeychainScribePersistentMemoryKeyStore
    ) -> ScribePersistentMemoryStore {
        ScribePersistentMemoryStore(
            url: domain.storeURL, keyProvider: keys,
            identityResolver: scope.identityResolver,
            policy: { [consent] in consent.policy }, permissions: permissions,
            clock: now
        )
    }

    private func openStore(
        domain: ScribePersistentMemoryDomain,
        keys: KeychainScribePersistentMemoryKeyStore
    ) throws {
        stopMaintenance()
        store?.invalidateOperations()
        let newStore = makeStore(domain: domain, keys: keys)
        store = newStore
        let driver = ScribePersistentMemoryMaintenance(
            store: newStore,
            isAuthorized: { [weak self] in
                self?.consent.policy.isEnabled == true && self?.store === newStore
            },
            onInvalidated: { [weak self] in
                guard let self, self.store === newStore else { return }
                self.discardHeldDraft()
                self.onInvalidated()
                if self.maintenance?.lastFailure == .unavailable {
                    self.onMaintenanceUnavailable?()
                }
            }
        )
        maintenance = driver
        driver.start()
        guard driver.isRunning else {
            store = nil
            throw ComposePersistentMemoryRuntimeError.unavailable
        }
    }

    private func stopMaintenance() {
        _ = maintenance?.stop()
        maintenance = nil
    }
}
