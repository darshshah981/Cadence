import Foundation
@testable import Cadence

// Wall-clock checks stay out of the default unit suite. Every input is synthetic.
// This executable has no real destination, microphone, editor or keychain backend.
private enum Failure: Error { case request, route, setup, clock, generation, mutation, arguments }

private func elapsed(_ start: ContinuousClock.Instant, _ end: ContinuousClock.Instant = .now) -> Double {
    let parts = start.duration(to: end).components
    return (Double(parts.seconds) * 1_000_000 + Double(parts.attoseconds) / 1e12).rounded() / 1_000
}

private actor VolatileVault: ScribeCredentialVaulting {
    private var entries: [ScribeStoredCredentialReference: String] = [:]
    func stageCandidate(_ credential: String) -> ScribeStoredCredentialReference {
        let ref = ScribeStoredCredentialReference(domain: .candidate, opaqueReference: .init(rawValue: UUID().uuidString))
        entries[ref] = credential
        return ref
    }
    func load(_ reference: ScribeStoredCredentialReference) -> String? { entries[reference] }
    func delete(_ reference: ScribeStoredCredentialReference) { entries[reference] = nil }
    func candidateReferences() -> Set<ScribeStoredCredentialReference> { Set(entries.keys) }
}

private enum Scenario: String, Codable {
    case success, unauthorized, malformed, limited, unavailable, timeout

    var expectedFailure: ScribeProviderFailureCategory? {
        switch self {
        case .success: nil
        case .unauthorized: .credentialRejected
        case .malformed: .invalidResponse
        case .limited: .rateLimited
        case .unavailable: .providerUnavailable
        case .timeout: .timedOut
        }
    }
}

// A custom scheme with no network fallback. An unanswered task must be retired
// by the actual ScribeHTTPTransport timer and URLSession cancellation path.
private final class LocalProtocol: URLProtocol, @unchecked Sendable {
    override class func canInit(with request: URLRequest) -> Bool { request.url?.scheme == "cadencefixture" }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func startLoading() {
        guard let url = request.url, let scenario = Scenario(rawValue: url.lastPathComponent) else {
            client?.urlProtocol(self, didFailWithError: Failure.route)
            return
        }
        let status: Int
        switch scenario {
        case .timeout: return
        case .success, .malformed: status = 200
        case .unauthorized: status = 401
        case .limited: status = 429
        case .unavailable: status = 503
        }
        let response = HTTPURLResponse(url: url, statusCode: status, httpVersion: "HTTP/1.1",
                                       headerFields: ["Content-Type": "application/json"])!
        let body = scenario == .success
            ? #"{"model":"deepseek-v4-flash","choices":[{"index":0,"finish_reason":"stop","message":{"content":"OK"}}]}"#
            : "{}"
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: Data(body.utf8))
        client?.urlProtocolDidFinishLoading(self)
    }
    override func stopLoading() {}
}

private actor LocalWire: ScribeHTTPTransporting {
    let scenario: Scenario
    let transport: ScribeHTTPTransport
    private(set) var sends = 0
    private(set) var expired = false

    init(_ scenario: Scenario) {
        self.scenario = scenario
        let config = ScribeHTTPTransport.ephemeralConfiguration()
        config.protocolClasses = [LocalProtocol.self]
        transport = .init(configuration: config)
    }

    func send(_ request: URLRequest, deadline: Duration) async throws -> ScribeHTTPResponse {
        guard sends == 0, request.httpMethod == "POST",
              request.url == ScribeProviderCatalog.releaseOne.deepSeekEntries.first?.endpoint,
              let data = request.httpBody, let body = try JSONSerialization.jsonObject(with: data) as? [String: Any],
              body["model"] as? String == "deepseek-v4-flash", body["stream"] as? Bool == false,
              body["max_tokens"] as? Int == 8,
              body["messages"] as? [[String: String]] == [
                ["role": "system", "content": "Return only OK."],
                ["role": "user", "content": "Cadence provider compatibility check."]
              ], deadline > .zero, deadline <= .seconds(15) else { throw Failure.request }
        sends += 1
        // Construct a new request. Neither the body nor the synthetic credential is forwarded.
        let fixture = URLRequest(url: URL(string: "cadencefixture://local/\(scenario.rawValue)")!)
        do { return try await transport.send(fixture, deadline: deadline) }
        catch ScribeHTTPTransportError.timedOut { expired = true; throw ScribeHTTPTransportError.timedOut }
    }
}

private struct Setup: Codable {
    let scenario: Scenario
    let elapsedMS: Double
    let connected: Bool
    let failure: ScribeProviderFailureCategory?
    let storedReferences: Int
}

@MainActor
private func runSetup(_ scenario: Scenario) async throws -> Setup {
    let suite = "com.example.Cadence.Deadline." + UUID().uuidString
    guard let defaults = UserDefaults(suiteName: suite) else { throw Failure.setup }
    defer { defaults.removePersistentDomain(forName: suite) }
    let vault = VolatileVault(), wire = LocalWire(scenario)
    let library = ScribeProviderLibraryStore(defaults: defaults)
    let runtime = ScribeProviderRuntime(
        libraryStore: library, legacyStore: ScribeProviderConfigurationStore(defaults: defaults),
        ledgerStore: ScribeCredentialCleanupLedgerStore(defaults: defaults), vault: vault, transport: wire
    )
    try await runtime.controller.reconcileAtStartup()
    await runtime.switchSetupProvider(to: .deepSeek)
    let origin = "https://api.deepseek.com"
    let receipt = await runtime.consentAuthority.issueEphemeral(
        providerKind: .deepSeek, recipientOrigin: origin,
        routingPolicy: .providerControlledSingleModel, retentionPolicy: .providerControlled, dataPolicy: .providerControlled
    )
    guard await runtime.setupSession.authorizeDisclosure(receipt),
          let entry = ScribeProviderCatalog.releaseOne.deepSeekEntries.first else { throw Failure.setup }
    let candidate = ScribeProviderConnectionCandidate(
        id: UUID(), kind: .deepSeek, displayName: "DeepSeek", normalizedOrigin: origin, baseURL: URL(string: origin)!,
        requestURL: entry.endpoint, selectedModelID: entry.modelID, catalogID: entry.catalogID,
        consentReceipt: receipt, acceptedAt: receipt.acceptedAt
    )
    let credential = UUID().uuidString
    let start = ContinuousClock.now
    let deadline = start.advanced(by: ScribeValidationBudget.duration)
    let connected = try await ScribeValidationBudget.$deadline.withValue(deadline) {
        let revision = runtime.setupSession.prepareAttempt(providerKind: .deepSeek, credential: credential)
        defer { runtime.setupSession.completeAttempt(revision: revision) }
        do {
            _ = try await runtime.manager.connect(
                candidate: candidate, credential: credential,
                attemptFence: { await runtime.setupSession.acceptsCallback(revision: revision) }
            ) { _, key in
                try await DeepSeekScribeProvider(credentialLoader: { key }, transport: wire).validateConnection()
            }
            return true
        } catch let error as ScribeProviderFailure {
            guard error.phase == .validation, error.category == scenario.expectedFailure else {
                throw Failure.setup
            }
            return false
        }
    }
    let duration = elapsed(start)
    let count = await vault.candidateReferences().count
    guard await wire.sends == 1, await wire.expired == (scenario == .timeout),
          connected == (scenario == .success), count == (connected ? 1 : 0),
          runtime.controller.activeConfigurationID == (connected ? candidate.id : nil) else { throw Failure.setup }
    if connected {
        guard case let .valid(value) = library.load(), value.activeConfigurationID == candidate.id else { throw Failure.mutation }
    } else if case .absent = library.load() {
        // Expected. No credential or configuration survived a failed check.
    } else { throw Failure.mutation }
    return .init(scenario: scenario, elapsedMS: duration, connected: connected,
                 failure: scenario.expectedFailure, storedReferences: count)
}

@MainActor
private final class Surface: ScribeContextServing {
    private(set) var writes = 0
    func prepareTarget() async throws {}
    func capture() throws -> ScribeContextSnapshot {
        let bundle = "com.example.Cadence.Deadline"
        let target = ApplicationTargetCapture(
            process: .init(processIdentifier: 42, bundleIdentifier: bundle,
                           bundleURL: URL(fileURLWithPath: "/Applications/Fixture.app"),
                           incarnation: UUID(), launchDate: Date(timeIntervalSince1970: 1)),
            identityRevision: 1, captureRevision: 1, source: .scribeAccessibility, displayName: "Fixture"
        )
        return .init(id: target.id, target: .init(processIdentifier: 42, bundleIdentifier: bundle),
                     scope: .none, selectedText: "", applicationTarget: target)
    }
    func verifyTarget(for capture: ScribeContextSnapshot) throws -> Bool { true }
    func insert(_ text: String, for capture: ScribeContextSnapshot) async throws -> Bool {
        writes += 1
        throw Failure.mutation
    }
    func clear(_ capture: ScribeContextSnapshot) {}
    func discardPreparedTarget() {}
}

private actor IgnoringCancellation: ScribeProvider {
    nonisolated let capabilities: ScribeProviderCapabilities = [.semanticGeneration, .cancellation]
    private(set) var calls = 0
    private(set) var returnedAt: ContinuousClock.Instant?
    private(set) var wasCancelled = false
    func generate(_ request: ScribeProviderRequest) async throws -> ScribeResult {
        calls += 1
        // This intentionally independent wait delivers a valid reply after the
        // deadline even if the coordinator cancels the provider task.
        let reply = ContinuousClock.now.advanced(by: .milliseconds(30_600))
        try await Task.detached { try await ContinuousClock().sleep(until: reply, tolerance: .zero) }.value
        returnedAt = .now
        wasCancelled = Task.isCancelled
        return .init(requestID: request.id, text: "Late draft", binding: request.resultBinding)
    }
}

private struct Generation: Codable {
    let slowIndicationMS, timedOutMS, lateReplyMS: Double
    let cancellationObserved, lateReplyRejected, literalPreserved: Bool
    let insertions: Int
}

@MainActor
private func runGeneration() async throws -> Generation {
    let provider = IgnoringCancellation()
    let surface = Surface()
    let engine = DictationEngineFake()
    let coordinator = ScribeCoordinator(
        audioCaptureService: DictationAudioFake(), recordingPermissions: DictationPermissionsFake(),
        transcriptionEngine: engine, provider: provider, contextService: surface, sessionArbiter: VoiceSessionArbiter()
    )
    var started: ContinuousClock.Instant?
    var slow: ContinuousClock.Instant?
    var failed: ContinuousClock.Instant?
    var reviews = 0
    coordinator.onStateChange = { [weak coordinator] state in
        let now = ContinuousClock.now
        switch state {
        case .generating: started = now
        case .generatingSlow:
            let presentation = ScribeNotchPresentation.project(
                state: state, literalTranscript: coordinator?.literalTranscript, failureMessage: nil
            )
            if case .typingTranscript(let transcript, isSlow: true) = presentation.content,
               transcript == engine.transcript { slow = now }
        case .failed(_, .timedOut): failed = now
        case .reviewing: reviews += 1
        default: break
        }
    }
    try await coordinator.beginDirectDictation(captureSelectedText: false, mode: .writing)
    await coordinator.finishRecording()
    guard let started, let slow, let failed, coordinator.failure == .provider(.timedOut),
          coordinator.reviewedResult == nil else { throw Failure.generation }
    let revision = coordinator.presentationRevision
    try await ContinuousClock().sleep(until: started.advanced(by: .seconds(32)), tolerance: .zero)
    let returned = await provider.returnedAt
    let cancelled = await provider.wasCancelled
    let calls = await provider.calls
    guard let late = returned, cancelled, calls == 1,
          late > failed, reviews == 0, revision == coordinator.presentationRevision, coordinator.reviewedResult == nil,
          coordinator.literalRecoveryTranscript == engine.transcript, surface.writes == 0 else { throw Failure.mutation }
    await coordinator.cancel()
    return .init(slowIndicationMS: elapsed(started, slow), timedOutMS: elapsed(started, failed),
                 lateReplyMS: elapsed(started, late), cancellationObserved: cancelled,
                 lateReplyRejected: true, literalPreserved: true, insertions: surface.writes)
}

private struct Receipt: Encodable {
    let generation: Generation
    let setup: [Setup]
    let liveRequests = 0
    let scope = "offline-local-protocol-and-synthetic-provider"
}

@main
private struct Deadlines {
    @MainActor static func main() async {
        do {
            guard Array(CommandLine.arguments.dropFirst()) == ["--offline"] else { throw Failure.arguments }
            async let generation = runGeneration()
            var rows: [Setup] = []
            for scenario in [Scenario.success, .unauthorized, .malformed, .success, .limited,
                             .unavailable, .success, .timeout, .malformed, .success] {
                rows.append(try await runSetup(scenario))
            }
            if let stalled = rows.first(where: { $0.scenario == .timeout }) {
                FileHandle.standardError.write(Data("Unanswered setup returned in \(stalled.elapsedMS) ms\n".utf8))
            }
            let timing = try await generation
            let encoder = JSONEncoder()
            encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
            print(String(decoding: try encoder.encode(Receipt(generation: timing, setup: rows)), as: UTF8.self))
            guard (8_000...8_250).contains(timing.slowIndicationMS),
                  (30_000...30_250).contains(timing.timedOutMS),
                  rows.count == 10, rows.allSatisfy({ $0.elapsedMS <= 15_000 }) else { throw Failure.clock }
        } catch {
            let reason = (error as? Failure).map { String(describing: $0) } ?? "unexpected"
            FileHandle.standardError.write(Data("Offline provider check failed (\(reason))\n".utf8))
            exit(1)
        }
    }
}
