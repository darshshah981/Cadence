import Foundation
import Security
@testable import Cadence

private enum Failure: Error {
    case arguments, keychain, invalidQuery, unexpectedWire, consent, rollback, ownership, cleanup, redirect, mutation
}

/// Measure only the requested operation, excluding setup, waits and assertion time.
private final class Timings: @unchecked Sendable {
    private let lock = NSLock()
    private var events = [(String, Duration)]()
    func record(_ key: String, _ start: ContinuousClock.Instant) {
        let duration = start.duration(to: .now)
        lock.lock()
        defer { lock.unlock() }
        events.append((key, duration))
    }
    func snapshot() -> [(String, Duration)] {
        lock.lock()
        defer { lock.unlock() }
        return events
    }
}

private final class ObservedLibrary: ScribeProviderLibraryPersisting {
    let backing: ScribeProviderLibraryStore
    let timings: Timings
    init(_ backing: ScribeProviderLibraryStore, _ timings: Timings) {
        self.backing = backing
        self.timings = timings
    }
    func load() -> ScribeProviderLibraryLoadResult { backing.load() }
    func referencedCredentials() -> ScribeCredentialReferenceSet { backing.referencedCredentials() }
    func save(_ library: ScribeProviderLibrary) throws {
        let start = ContinuousClock.now
        try backing.save(library)
        timings.record("library_save", start)
    }
}

/// Restrict Keychain operations to a disposable file and a private namespace.
/// A mismatched query fails before reaching Security.framework. No credential
/// is read from the login keychain, supplied by the user or sent to a vendor.
private final class DisposableItems: ScribeSecurityItemBackend, @unchecked Sendable {
    let timings = Timings()
    private let chain: SecKeychain
    private let namespace = "com.example.Cadence.Verification." + UUID().uuidString
    private let backend = SystemScribeSecurityItemBackend()

    init() throws {
        let path = FileManager.default.temporaryDirectory
            .appendingPathComponent(UUID().uuidString + ".keychain").path
        let password = Array(UUID().uuidString.utf8)
        var created: SecKeychain?
        let status = password.withUnsafeBytes { data in
            SecKeychainCreate(path, UInt32(data.count), data.baseAddress, false, nil, &created)
        }
        guard status == errSecSuccess, let created else { throw Failure.keychain }
        chain = created
    }

    func retire() throws {
        guard SecKeychainDelete(chain) == errSecSuccess else { throw Failure.cleanup }
    }

    private func isolated(_ input: [String: Any], adding: Bool) throws -> [String: Any] {
        guard input[kSecAttrService as String] as? String == KeychainScribeCredentialVault.candidateService,
              input[kSecAttrSynchronizable as String] as? Bool == false,
              input[kSecClass as String] as? String == kSecClassGenericPassword as String else {
            throw Failure.invalidQuery
        }
        var query = input
        query[kSecAttrService as String] = namespace
        if adding {
            guard input[kSecAttrAccessible as String] as? String == kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly as String,
                  let account = input[kSecAttrAccount as String] as? String, UUID(uuidString: account) != nil else {
                throw Failure.invalidQuery
            }
            query[kSecUseKeychain as String] = chain
        } else {
            query[kSecMatchSearchList as String] = [chain]
        }
        return query
    }
    func add(_ attributes: [String: Any]) throws {
        let start = ContinuousClock.now
        try backend.add(isolated(attributes, adding: true))
        timings.record("key_add", start)
    }
    func copy(_ query: [String: Any]) throws -> Any? { try backend.copy(isolated(query, adding: false)) }
    func delete(_ query: [String: Any]) throws {
        guard let account = query[kSecAttrAccount as String] as? String, UUID(uuidString: account) != nil else {
            throw Failure.invalidQuery
        }
        let start = ContinuousClock.now
        try backend.delete(isolated(query, adding: false))
        timings.record("key_delete", start)
    }
}

private actor InterceptedWire: ScribeHTTPTransporting {
    enum Response { case ok, reject, wait }
    private var mode = Response.ok
    private var held: CheckedContinuation<Void, Never>?
    private var attempted = 0
    private(set) var invalid = false
    private(set) var phases = [String]()
    private let timings: Timings
    private let port: UInt16
    private let key: String
    init(_ timings: Timings, _ port: UInt16, key: String) {
        self.key = key
        self.timings = timings
        self.port = port
    }
    func configure(_ next: Response) { mode = next }
    var waiting: Bool { held != nil }
    func release() { held?.resume(); held = nil }
    var count: Int { attempted }

    func send(_ request: URLRequest, deadline: Duration) async throws -> ScribeHTTPResponse {
        attempted += 1
        guard let url = request.url, url.scheme == "https",
              request.value(forHTTPHeaderField: "Authorization")?.hasPrefix("Bearer " + key) == true,
              deadline > .zero else { invalid = true; throw Failure.unexpectedWire }
        let result: String
        switch (url.absoluteString, request.httpMethod) {
        case ("https://api.openai.com/v1/models", "GET"):
            guard request.httpBody == nil else { invalid = true; throw Failure.unexpectedWire }
            phases.append("catalog")
            result = #"{"data":[{"id":"gpt-exact"}]}"#
        case ("https://api.openai.com/v1/responses", "POST"):
            guard let body = request.httpBody,
                  String(decoding: body, as: UTF8.self) == #"{"input":"Cadence provider compatibility check.","instructions":"Return only OK.","max_output_tokens":16,"model":"gpt-exact","store":false,"stream":false}"# else {
                invalid = true
                throw Failure.unexpectedWire
            }
            phases.append("validation")
            result = #"{"status":"completed","output":[{"type":"message","status":"completed","role":"assistant","content":[{"type":"output_text","text":"OK"}]}]}"#
        case ("https://openrouter.ai/api/v1/models/user", "GET"):
            guard request.httpBody == nil else { invalid = true; throw Failure.unexpectedWire }
            phases.append("routerCatalog")
            result = #"{"data":[{"id":"vendor/text-model","architecture":{"output_modalities":["text"]}}]}"#
        case ("https://openrouter.ai/api/v1/endpoints/zdr", "GET"):
            guard request.httpBody == nil else { invalid = true; throw Failure.unexpectedWire }
            phases.append("routerEligibility")
            result = #"{"data":[{"model_id":"vendor/text-model"}]}"#
        case ("https://openrouter.ai/api/v1/chat/completions", "POST"):
            guard let body = request.httpBody,
                  String(decoding: body, as: UTF8.self) == #"{"max_completion_tokens":8,"messages":[{"content":"Return only OK.","role":"system"},{"content":"Cadence provider compatibility check.","role":"user"}],"model":"vendor/text-model","provider":{"data_collection":"deny","zdr":true},"stream":false}"# else {
                invalid = true
                throw Failure.unexpectedWire
            }
            phases.append("routerValidation")
            result = #"{"model":"vendor/text-model","choices":[{"index":0,"finish_reason":"stop","message":{"role":"assistant","content":"OK"}}]}"#
        default:
            invalid = true
            throw Failure.unexpectedWire
        }
        // URL, authentication and body were checked above. Only the approved phase,
        // fixed test header and synthetic body can go to the loopback fixture.
        guard let phase = phases.last else { throw Failure.unexpectedWire }
        var local = URLRequest(url: URL(string: "http://127.0.0.1:\(port)/\(phase)")!)
        local.httpMethod = request.httpMethod
        local.httpBody = request.httpBody
        local.setValue("Bearer disposable-setup-fixture", forHTTPHeaderField: "Authorization")
        if local.httpBody != nil { local.setValue("application/json", forHTTPHeaderField: "Content-Type") }
        let start = ContinuousClock.now
        let reply = try await ScribeHTTPTransport().send(local, deadline: deadline)
        timings.record(phase, start)
        guard reply.response.statusCode == 200, reply.data == Data(result.utf8) else {
            invalid = true
            throw Failure.unexpectedWire
        }
        if phase == "validation" {
            if mode == .wait { await withCheckedContinuation { held = $0 } }
            if mode == .reject { throw ScribeHTTPTransportError.timedOut }
        }
        guard let response = HTTPURLResponse(url: url, statusCode: 200, httpVersion: "HTTP/1.1",
                                             headerFields: ["Content-Type": "application/json"]) else {
            throw Failure.unexpectedWire
        }
        return .init(data: reply.data, response: response)
    }
}

@main
@MainActor
private struct ProviderProbe {
    private static var stage = "setup"

    static func main() async {
        do {
            let args = CommandLine.arguments
            guard args.count == 3 else { throw Failure.arguments }
            if args[1] == "redirect", let port = UInt16(args[2]), port >= 1024 {
                try await redirect(port)
            } else if args[1] == "lifecycle" {
                let folder = URL(fileURLWithPath: args[2], isDirectory: true)
                guard folder.lastPathComponent.hasPrefix("run."),
                      folder.deletingLastPathComponent().lastPathComponent == "provider-verification",
                      !(try folder.resourceValues(forKeys: [.isSymbolicLinkKey]).isSymbolicLink ?? true) else {
                    throw Failure.arguments
                }
                let items = try DisposableItems()
                do { try await lifecycle(folder, items: items) }
                catch { try items.retire(); throw error }
                try items.retire()
                print("temporary_keychain_removed=true")
            } else { throw Failure.arguments }
        } catch {
            print("provider_check_failed stage=\(stage) kind=\(type(of: error))")
            exit(1)
        }
    }

    private static func redirect(_ port: UInt16) async throws {
        stage = "redirect"
        let transport = ScribeHTTPTransport()
        for status in [301, 302, 303, 307, 308] {
            var request = URLRequest(url: URL(string: "http://127.0.0.1:\(port)/\(status)")!)
            request.httpMethod = "POST"
            request.httpBody = Data("Synthetic compatibility check".utf8)
            request.setValue("Bearer disposable-redirect-fixture", forHTTPHeaderField: "Authorization")
            do {
                _ = try await transport.send(request, deadline: .seconds(4))
                throw Failure.redirect
            } catch ScribeHTTPTransportError.redirected {}
        }
        print("redirect_refused=5")
    }

    private static func lifecycle(_ folder: URL, items: DisposableItems) async throws {
        let suite = "com.example.Cadence.ProviderFixture." + UUID().uuidString
        guard let defaults = UserDefaults(suiteName: suite) else { throw Failure.arguments }
        defer { defaults.removePersistentDomain(forName: suite) }
        guard let raw = ProcessInfo.processInfo.environment["CADENCE_FIXTURE_PORT"],
              let port = UInt16(raw), port >= 1024 else { throw Failure.arguments }
        let library = ObservedLibrary(ScribeProviderLibraryStore(defaults: defaults), items.timings)
        // The runner supplies these synthetic markers over a private pipe.
        // Literal secrets in a binary can enter Xcode's diagnostic string tables.
        guard let key = readLine(), key.hasPrefix("SCRIBE_KEY_CANARY_"),
              let modelQuery = readLine(), modelQuery.hasPrefix("SCRIBE_MODEL_CANARY_"),
              readLine() == nil else { throw Failure.arguments }
        let transport = InterceptedWire(items.timings, port, key: key)
        let vault = KeychainScribeCredentialVault(executor: ScribeSecurityItemExecutor(backend: items))
        let runtime = ScribeProviderRuntime(
            libraryStore: library, legacyStore: ScribeProviderConfigurationStore(defaults: defaults),
            ledgerStore: ScribeCredentialCleanupLedgerStore(defaults: defaults), vault: vault, transport: transport
        )
        let a = UUID(), b = UUID()
        func candidate(_ id: UUID) async -> ScribeProviderConnectionCandidate {
            if id == b {
                await runtime.switchSetupProvider(to: .openRouter)
                let receipt = await runtime.consentAuthority.issueEphemeral(
                    providerKind: .openRouter, recipientOrigin: "https://openrouter.ai",
                    routingPolicy: .zeroDataRetentionSingleModel, retentionPolicy: .zeroDataRetentionRequired,
                    dataPolicy: .collectionDenied
                )
                return .init(id: id, kind: .openRouter, displayName: "Test router",
                             normalizedOrigin: "https://openrouter.ai", baseURL: URL(string: "https://openrouter.ai")!,
                             requestURL: URL(string: "https://openrouter.ai/api/v1/chat/completions")!,
                             selectedModelID: "vendor/text-model", catalogID: nil, consentReceipt: receipt, acceptedAt: receipt.acceptedAt)
            }
            await runtime.switchSetupProvider(to: .openAIDirect)
            let receipt = await runtime.consentAuthority.issueEphemeral(
                providerKind: .openAIDirect, recipientOrigin: "https://api.openai.com",
                routingPolicy: .directSingleModel, retentionPolicy: .requestStorageDisabled,
                dataPolicy: .providerPolicyApplies
            )
            return .init(id: id, kind: .openAIDirect, displayName: "Test writer",
                         normalizedOrigin: "https://api.openai.com", baseURL: URL(string: "https://api.openai.com")!,
                         requestURL: URL(string: "https://api.openai.com/v1/responses")!,
                         selectedModelID: "gpt-exact", catalogID: nil, consentReceipt: receipt, acceptedAt: receipt.acceptedAt)
        }
        func connect(_ id: UUID, _ suffix: String) async throws -> ScribeProviderLibraryConfiguration {
            let approved = await candidate(id)
            return try await runtime.connectCatalogValidated(candidate: approved, credential: key + suffix)
        }
        func current() throws -> ScribeProviderLibrary {
            guard case let .valid(value) = library.load() else { throw Failure.ownership }
            return value
        }
        func assertEmpty() async throws {
            guard case .absent = library.load(), try await vault.candidateReferences().isEmpty else { throw Failure.rollback }
        }
        stage = "noConsent"
        try await runtime.controller.reconcileAtStartup()
        for kind in [ScribeProviderKind.deepSeek, .advanced, .openRouter, .openAIDirect] {
            await runtime.switchSetupProvider(to: kind)
            runtime.setupSession.setModelSearchQuery(modelQuery)
            await runtime.dismissSetup()
        }
        guard await transport.count == 0 else { throw Failure.consent }
        try await assertEmpty()
        guard runtime.controller.activeConfigurationID == nil else { throw Failure.consent }
        print("fresh_setup_requests=0 auto_selected=false")
        stage = "refused"
        await transport.configure(.reject)
        do { _ = try await connect(a, "-denied"); throw Failure.rollback }
        catch is ScribeProviderConnectionError {}
        try await assertEmpty()
        stage = "cancelled"
        await transport.configure(.wait)
        let pending = Task { try await connect(a, "-cancelled") }
        for _ in 0..<400 {
            if await transport.waiting { break }
            try await Task.sleep(for: .milliseconds(5))
        }
        guard await transport.waiting else { throw Failure.consent }
        await runtime.dismissSetup()
        await transport.release()
        guard case .failure = await pending.result else { throw Failure.rollback }
        try await assertEmpty()
        guard runtime.setupSession.credentialBuffer.isEmpty else { throw Failure.cleanup }
        print("failed_empty=true dismissed_late_success_rejected=true")
        stage = "accepted"
        await transport.configure(.ok)
        let active = try await connect(a, "-one")
        guard try current().activeConfigurationID == a,
              try await vault.candidateReferences() == [active.storedCredentialReference],
              try await vault.load(active.storedCredentialReference) == key + "-one" else { throw Failure.ownership }
        print("one_non_synchronizing_candidate=true")
        stage = "replacementFailure"
        let prior = try current()
        await transport.configure(.reject)
        do { _ = try await connect(a, "-bad"); throw Failure.rollback }
        catch is ScribeProviderConnectionError {}
        guard try current() == prior, try await vault.load(active.storedCredentialReference) == key + "-one",
              try await vault.candidateReferences() == [active.storedCredentialReference] else { throw Failure.rollback }
        stage = "replacement"
        await transport.configure(.ok)
        let before = items.timings.snapshot().count
        let next = try await connect(a, "-two")
        let replacement = items.timings.snapshot().dropFirst(before).map(\.0)
        guard replacement == ["catalog", "validation", "key_add", "library_save", "key_delete"] else {
            throw Failure.ownership
        }
        guard next.storedCredentialReference != active.storedCredentialReference,
              try await vault.load(active.storedCredentialReference) == nil,
              try await vault.load(next.storedCredentialReference) == key + "-two" else { throw Failure.ownership }
        print("failed_replacement_preserved=true validated_replacement=true retired_old=true")
        stage = "disableEnable"
        let other = try await connect(b, "-other")
        let control = runtime.controller
        for enabled in [false, true] {
            _ = try await control.setEnabled(configurationID: a, enabled: enabled, activeAction: nil,
                                             confirmed: true, cancelActiveAction: {})
            guard try current().configurations.first(where: { $0.id == a })?.isEnabled == enabled,
                  try await vault.load(next.storedCredentialReference) == key + "-two",
                  try await vault.load(other.storedCredentialReference) == key + "-other" else { throw Failure.mutation }
        }
        stage = "snapshots"
        let domain = defaults.persistentDomain(forName: suite) ?? [:]
        guard !domain.isEmpty, let libraryBytes = defaults.data(forKey: ScribeProviderLibraryStore.defaultKey) else {
            throw Failure.ownership
        }
        try PropertyListSerialization.data(fromPropertyList: domain, format: .xml, options: 0)
            .write(to: folder.appendingPathComponent("settings.plist"), options: .withoutOverwriting)
        try libraryBytes.write(to: folder.appendingPathComponent("application-data.json"), options: .withoutOverwriting)
        let service = ScribeDiagnosticsService(storage: FileScribeDiagnosticsStorage(
            fileURL: folder.appendingPathComponent("diagnostics/events.json")))
        await service.record(.init(kind: .validationCompleted, phase: .validation, provider: .openAIDirect, outcome: .success))
        await service.flush()
        let export = try await ScribeDiagnosticsExportService.makeExport(
            events: service.events(), generatedAt: Date(), appVersion: "1.0", build: "1",
            macOSMajorVersion: 26, readiness: .ready,
            permissions: .init(microphone: false, accessibility: false, inputMonitoring: false),
            provider: .openAIDirect, appAdaptationEnabled: false)
        try export.write(to: folder.appendingPathComponent("diagnostics/export.json"), options: .withoutOverwriting)
        stage = "remove"
        _ = try await control.remove(configurationID: a, activeAction: nil, confirmed: true, cancelActiveAction: {})
        guard try current().configurations.map(\.id) == [b],
              try await vault.load(next.storedCredentialReference) == nil,
              try await vault.candidateReferences() == [other.storedCredentialReference] else { throw Failure.mutation }
        _ = try await control.remove(configurationID: b, activeAction: nil, confirmed: true, cancelActiveAction: {})
        guard try current().configurations.isEmpty, try await vault.candidateReferences().isEmpty,
              await !transport.invalid, await transport.phases == Array(repeating: ["catalog", "validation"], count: 5).flatMap({ $0 })
                  + ["routerCatalog", "routerEligibility", "routerValidation"] else {
            throw Failure.cleanup
        }
        let log = items.timings.snapshot()
        for key in Set(log.map(\.0)).sorted() {
            let entries = log.filter { $0.0 == key }
            let seconds = entries.reduce(Duration.zero) { $0 + $1.1 }.components
            let us = seconds.seconds * 1_000_000 + seconds.attoseconds / 1_000_000_000_000
            print("phase=\(key) calls=\(entries.count) total_us=\(us)")
        }
        print("disabled=true enabled=true isolated_removal=true candidates_left=0 validation_allowlist=true")
    }
}
