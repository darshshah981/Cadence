import AppKit
import Foundation
import Testing
@testable import Cadence

/// Called only by the opt-in signed host after it verifies the process,
/// isolated directory, phase and random suffix supplied by the driver.
@MainActor
enum SignedProductRelaunchChecks {
    static func run(phase: String, suffix: String, directory: URL) async throws {
        let suite = "com.example.CadenceSignedProduct." + suffix
        let defaults = try #require(UserDefaults(suiteName: suite))
        var keepForSecondLaunch = false
        defer { if !keepForSecondLaunch { defaults.removePersistentDomain(forName: suite) } }
        let historyKey = "transcripts"
        let savedText = "Edited result — Zoë ☕️"
        let original = "Please write an update about the cyclamen."
        let removed = "Removed before restart"
        let temporary = "This must disappear with its owner"
        let hidden = "Superseded private revision"
        let board = NSPasteboard.withUniqueName()
        defer { board.releaseGlobally() }
        let writer = SystemTextPasteboardWriter(pasteboard: board)
        let other = NSPasteboard(name: board.name)

        let vault = U5Vault()
        let transport = U4RecordingTransport(results: [])
        let local = MockScribeProvider(responses: [.failure(.unavailable), .success("Local retry")])
        let library = ScribeProviderLibraryStore(defaults: defaults)
        let runtime = ScribeProviderRuntime(
            libraryStore: library, legacyStore: U5LegacyStore(), ledgerStore: U5LedgerStore(),
            vault: vault, transport: transport, legacyLocalProvider: local, inheritedAccessibilityAccepted: true
        )
        let control = runtime.controller
        if phase == "save" {
            try #require(defaults.object(forKey: historyKey) == nil && library.load() == .absent)
            let fixture = try U5ConnectionDoubles(securityAccepted: true)
            func candidate() async -> ScribeProviderConnectionCandidate {
                let receipt = await runtime.consentAuthority.issueEphemeral(
                    providerKind: .advanced, recipientOrigin: "https://custom.example",
                    routingPolicy: .providerControlledSingleModel, retentionPolicy: .providerControlled,
                    dataPolicy: .providerControlled
                )
                return fixture.candidate(receipt: receipt)
            }
            let cloud = try await runtime.manager.connect(
                candidate: candidate(), credential: "fixture"
            ) { _, _ in }
            let pending = await candidate()
            let gate = ReplacementValidation()
            let stale = Task {
                try await runtime.manager.connect(candidate: pending, credential: "obsolete") { _, _ in
                    await gate.pause()
                }
            }
            let deadline = ContinuousClock.now.advanced(by: .seconds(4))
            while await !gate.waiting, ContinuousClock.now < deadline { await Task.yield() }
            guard await gate.waiting else {
                await gate.release()
                stale.cancel()
                Issue.record("Replacement did not reach validation")
                return
            }
            do { try await control.selectOnDevice(activeAction: nil) }
            catch { await gate.release(); throw error }
            await gate.release()
            await #expect(throws: ScribeProviderConnectionError.staleAttempt) { try await stale.value }
            try #require(await vault.staged == [cloud.storedCredentialReference])
            _ = try await control.setEnabled(configurationID: cloud.id, enabled: false,
                                             activeAction: nil, confirmed: true, cancelActiveAction: {})
            try #require(control.configuredKind == .legacyLocal)
            defaults.set(control.activeConfigurationID?.uuidString, forKey: "selected")

            var retention = TranscriptHistoryRetention(enabled: true)
            let request = UUID()
            var archive = TranscriptHistoryArchive(items: [])
            let deleted = TranscriptHistoryItem(text: removed)
            archive.prepend(deleted)
            let superseded = TranscriptHistoryItem(id: request, text: hidden, composeOriginalText: original)
            archive.upsert(superseded)
            archive.upsert(TranscriptHistoryItem(id: request, text: savedText, composeOriginalText: original))
            let initial = try #require(archive.data)
            func commit(_ data: Data, replacing baseline: Data?) -> TranscriptHistoryCommit.Result {
                TranscriptHistoryCommit.save(data, replacing: baseline, in: directory,
                    read: { defaults.object(forKey: historyKey) }, write: { defaults.set($0, forKey: historyKey) })
            }
            try #require(commit(initial, replacing: nil) == .saved)
            archive = try #require(archive.removing(deleted))
            let final = try #require(archive.data)
            try #require(commit(final, replacing: initial) == .saved)
            retention.setEnabled(false)
            let start = ContinuousClock.now
            let canSave = retention.route(temporary, permit: nil, now: start)
            try #require(!canSave)
            let id = try #require(retention.temporary?.id)
            let copied = TranscriptCopyCommit.copyResolved(using: writer) {
                retention.words(for: id, now: start + .seconds(119))
            }
            try #require(copied && other.string(forType: .string) == temporary)
            let afterExpiry = TranscriptCopyCommit.copyResolved(using: writer) {
                retention.words(for: id, now: start + .seconds(120))
            }
            try #require(!afterExpiry)
            try #require(defaults.data(forKey: historyKey) == final)
        } else {
            try #require(phase == "reopen")
            try await control.reconcileAtStartup()
            try #require(control.configuredKind == .legacyLocal)
            try #require(control.activeConfigurationID?.uuidString == defaults.string(forKey: "selected"))
            let bytes = try #require(defaults.data(forKey: historyKey))
            let archive = TranscriptHistoryArchive(data: bytes)
            try #require(!archive.unreadable && archive.items.count == 1)
            let saved = try #require(archive.items.first)
            try #require(saved.text.utf8.elementsEqual(savedText.utf8) && saved.composeOriginalText == original)
            let query = TranscriptHistorySearch(text: "cyclamen", scope: .all, revision: UUID())
            let result = try query.find(in: archive.items)
            try #require(result.map(\.id) == [saved.id] && result.first?.inOriginal == true)
            let copied = TranscriptCopyCommit.copyCurrent(saved.text, using: writer) { archive.containsCurrent(saved) }
            try #require(copied && other.string(forType: .string)?.utf8.elementsEqual(savedText.utf8) == true)
            let export = TranscriptHistoryMarkdownFormatter.markdown(for: archive.items, includeOriginals: false)
            try #require(export.contains(savedText) && !export.contains(original))
            let serialized = String(decoding: bytes, as: UTF8.self)
            for excluded in [hidden, removed, temporary] {
                try #require(!serialized.contains(excluded) && !export.contains(excluded))
            }
            let offline = ChangingAvailability()
            let disconnected = ScribeProviderRuntime(
                libraryStore: library, legacyStore: U5LegacyStore(), ledgerStore: U5LedgerStore(), vault: vault,
                transport: transport, legacyLocalProvider: offline
            )
            try await disconnected.controller.reconcileAtStartup()
            try #require(disconnected.controller.readiness == .temporarilyUnavailable(.legacyLocal))
            await #expect(throws: ScribeProviderFailure.self) {
                try await disconnected.controller.actionForNewRequest()
            }
        }
        let action = try await control.actionForNewRequest()
        try #require(action.destination == .legacyLocal)
        try #require(await control.authorizeDispatch(action.actionIdentity))
        let input = ScribeProviderRequest(id: UUID(), input: .init(systemMessage: "Write", userMessage: "An update"))
        await #expect(throws: ScribeProviderError.unavailable) { try await action.provider.generate(input) }
        let retry = try await control.actionForNewRequest()
        try #require(retry.destination == .legacyLocal)
        try #require(await control.authorizeDispatch(retry.actionIdentity))
        let result = try await retry.provider.generate(input)
        try #require(result.text == "Local retry")
        try #require(await transport.requests.isEmpty)
        try #require(await local.generationCount == 2)
        try #require(control.configuredKind == .legacyLocal)
        keepForSecondLaunch = phase == "save"
        print("Signed product checks \(phase) passed. Local retry, zero cloud requests, exact History ownership.")
    }
}

private struct ChangingAvailability: ScribeProvider {
    let capabilities: ScribeProviderCapabilities = []
    func generate(_ request: ScribeProviderRequest) async throws -> ScribeResult {
        throw ScribeProviderError.unavailable
    }
}

private actor ReplacementValidation {
    private var gate: CheckedContinuation<Void, Never>?
    private var finished = false
    var waiting: Bool { gate != nil }
    func pause() async {
        guard !finished else { return }
        await withCheckedContinuation { gate = $0 }
    }
    func release() {
        finished = true
        gate?.resume()
        gate = nil
    }
}
