// Synthetic, offline trace of the actual Compose compiler, provider and review.
// No transcript from outside the digest-pinned corpus enters this tool.
import CryptoKit
import Darwin
import Foundation
import FoundationModels
import MachO
@testable import Cadence

private enum ProbeError: Error {
    case input, framework, unavailable, route, binding, preparation, output, unchanged
}

private struct Example: Decodable {
    let id, speech, expected: String
    let coding, retry: Bool?
    let base: String?
    let facts, screen: [String]?
}

private func digest(_ data: Data) -> String {
    SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
}

@available(macOS 26.0, *)
@MainActor
private struct Study {
    let local = FoundationModelsScribeProvider()
    struct Plan {
        let id: UUID
        let route: String
        let input: ProviderSafeScribeInput
        let review: @MainActor (String) throws -> String
    }

    func compile(_ item: Example, id: UUID, retry: Bool) throws -> Plan {
        let normalized = ScribeLiteralNormalizer.normalize(item.base ?? item.speech,
                                                           environmentID: item.coding == true ? .claudeCode : .global)
        guard normalized.parseStatus == .clean else { throw ProbeError.input }
        let literals = ScribeRequestPolicy.directCodingLiterals(in: normalized.text, existing: normalized.exactLiterals)
        let request = ScribeRequest.directDictation(id: id, processedDictation: normalized.text, exactLiterals: literals)
        if let screen = item.screen {
            let compilation = try boundedScreen(request: request, lines: screen)
            guard !compilation.permitsAutomaticInsertion else { throw ProbeError.route }
            return Plan(id: id, route: "screen-copy-only", input: compilation.input) { result in
                try ComposeScreenTextDraftCompiler.validateOutput(result, request: request, compilation: compilation)
            }
        }
        if let base = item.base {
            let origin = ScribeDraftRevisionOrigin(
                actionID: id, captureID: UUID(), target: .init(processIdentifier: 42, bundleIdentifier: "test.editor"),
                providerActionIdentity: .init(configurationID: UUID(), libraryRevision: 1, selectedModelID: "synthetic-local"))
            let history = ScribeDraftRevisionStore()
            let session = history.start(origin: origin, originalSpokenRequest: base, initialDraft: base)
            let instruction = ScribeLiteralNormalizer.normalize(item.speech, environmentID: .global)
            guard instruction.parseStatus == .clean else { throw ProbeError.input }
            let token = try history.beginRevision(sessionID: session.id, origin: origin,
                                                  baseVersionID: session.currentVersion.id, revisionUtterance: instruction.text)
            let edit = try ScribeDraftRefinementPolicy.request(token: token, session: session, originalRequest: request,
                                                              instructionLiterals: literals + instruction.exactLiterals)
            let input = try ScribeDraftRefinementPolicy.providerSafeInput(for: edit, destination: .legacyLocal)
            return Plan(id: id, route: "edit", input: input) { result in
                let normalized = ScribeDraftRefinementPolicy.reviseUnchangedOutput(
                    try ScribeOutputPolicy.normalizedOutput(result), for: edit)
                guard !normalized.utf8.elementsEqual(edit.baseDraft.utf8) else { throw ProbeError.unchanged }
                let reviewed = try ScribeDraftRefinementPolicy.validateOutput(normalized, for: edit)
                let updated = try history.completeRevision(token, refinedDraft: reviewed)
                return updated.currentVersion.text
            }
        }
        let facts = item.facts ?? []
        let input = try ScribeRequestPolicy.providerSafeInput(for: request, destination: .legacyLocal,
                                                              memoryFacts: facts, retryCorrection: retry)
        let review = ScribeRequestPolicy.DirectDraftReview(request: request, facts: facts)
        return Plan(id: id, route: facts.isEmpty ? "direct" : "document-facts", input: input) {
            try review.validate($0)
        }
    }

    private func boundedScreen(request: ScribeRequest, lines: [String]) throws -> ComposeScreenTextDraftCompilation {
        // Synthetic OCR lines only. No window lookup, capture or OS permission request.
        let now = Date(timeIntervalSinceReferenceDate: 100)
        let identity = ApplicationProcessIdentity(processIdentifier: 42, bundleIdentifier: "test.editor",
            bundleURL: URL(fileURLWithPath: "/Applications/Test.app"), incarnation: UUID(), launchDate: now)
        let action = ScribeContextActionBinding(actionID: request.id, captureID: UUID(),
            target: .init(processIdentifier: 42, bundleIdentifier: "test.editor"), opaqueSurfaceID: nil, eligibility: .eligible)
        let window = ComposeScreenWindowIdentity(windowID: 7, processIdentifier: 42, bundleIdentifier: "test.editor",
            processIdentity: identity, expectedFrame: .init(x: 5, y: 5, width: 100, height: 40))
        let destination = ScribeEgressDestination.legacyLocal
        let binding = ScribeContextProviderBinding(
            actionIdentity: .init(configurationID: UUID(), libraryRevision: 1, selectedModelID: "synthetic-local"),
            recipientOrigin: destination.recipientOrigin, providerDisclosureRevision: destination.disclosureVersion)
        let grant = ScribeContextCaptureGrant(id: UUID(), scope: .application(bundleIdentifier: "test.editor"),
            categories: [.screenshot, .screenText], window: .init(acceptedAt: now.addingTimeInterval(-1),
            expiresAt: now.addingTimeInterval(180)), invocation: action)
        let policy = ScribeContextPolicySnapshot(isEnabled: true, captureGrants: [grant],
            transmissionGrants: [.init(id: UUID(), scope: .application(bundleIdentifier: "test.editor"),
                provider: binding, categories: [.screenText],
                contextDisclosureRevision: ScribeContextTransmissionGrant.currentContextDisclosureRevision, window: grant.window)])
        let permissions = ScribeContextPlatformPermissions(screenRecording: true)
        let auth = try ScribeContextPolicy.authorize(.init(action: action, operation: .capture(.screenText)),
                                                     using: policy, permissions: permissions, at: now)
        let snapshot = ComposeScreenContextSnapshot(id: UUID(), target: .init(action: action, window: window),
            screenText: lines.joined(separator: "\n"),
            lines: lines.map { .init(text: $0, confidence: 0.95, boundingBox: .init(x: 0, y: 0, width: 1, height: 1)) },
            capturedAt: now, authorization: auth, limitations: [])
        return try ComposeScreenTextDraftCompiler.compile(request: request, snapshot: snapshot, provider: binding,
            destination: destination, policy: policy, permissions: permissions, now: now)
    }

    func observe(_ item: Example, _ plan: Plan, mode: String, sequence: Int, directory: URL) async throws {
        let input = mode == "challenge" ? ProviderSafeScribeInput(systemMessage: plan.input.systemMessage,
                                                                 userMessage: plan.input.userMessage) : plan.input
        let generated = input.preparedDraft == nil
        let binding = ScribeProviderResultBinding(requestID: plan.id, actionRevision: 1, attemptRevision: sequence,
            providerKind: .legacyLocal, modelID: nil)
        let call = ScribeProviderRequest(id: plan.id, input: input, resultBinding: binding)
        var bytes = Data(input.systemMessage.utf8) + Data([0]) + Data(input.userMessage.utf8)
        if let draft = input.preparedDraft { bytes += Data("\0preparedDraft\0".utf8) + Data(draft.utf8) }
        var row: [String: Any] = [
            "id": item.id, "mode": mode, "sequence": sequence, "route": plan.route,
            "provider": String(reflecting: type(of: local)), "model": generated ? "SystemLanguageModel.default" : "none",
            "execution": generated ? "generation" : "prepared", "promptSHA256": digest(bytes),
            "system": input.systemMessage, "user": input.userMessage, "providerFallback": false,
            "manualEdit": false, "retry": mode == "correction-retry"
        ]
        if let draft = input.preparedDraft { row["prepared"] = draft }
        let started = DispatchTime.now().uptimeNanoseconds
        do {
            let result = try await local.generate(call)
            guard result.requestID == call.id, result.binding == binding else { throw ProbeError.binding }
            if let draft = input.preparedDraft {
                guard result.text.utf8.elementsEqual(try ScribeOutputPolicy.normalizedOutput(draft).utf8)
                else { throw ProbeError.preparation }
            }
            row["raw"] = result.text
            do {
                let final = try plan.review(result.text)
                row["final"] = final
                row["reviewChanged"] = !final.utf8.elementsEqual(result.text.utf8)
                row["matchesSpeech"] = final.utf8.elementsEqual(item.speech.utf8)
                row["outcome"] = "reviewed"
            } catch ProbeError.unchanged {
                row["outcome"] = "unchanged"
            } catch {
                row["outcome"] = "rejected"
                row["failure"] = String(reflecting: type(of: error))
            }
        } catch let error as ScribeProviderError {
            row["outcome"] = "provider-error"
            row["failure"] = String(reflecting: type(of: error))
        }
        row["elapsedMs"] = Int((DispatchTime.now().uptimeNanoseconds - started) / 1_000_000)
        let output = directory.appendingPathComponent(item.id + "." + mode + ".json")
        try JSONSerialization.data(withJSONObject: row, options: [.prettyPrinted, .sortedKeys]).write(to: output, options: .withoutOverwriting)
        print(item.id, mode, row["execution"]!, row["outcome"]!)
        fflush(stdout)
    }

    /// Experimental model outputs never enter the app's provider routing.
    /// Recompile each original task and reject any prompt or mode mismatch
    /// before applying the same output normalization and review as the app.
    func reviewOffline(_ cases: [Example], directory: URL) throws {
        struct Response: Decodable {
            let id, mode, text, promptSHA256, finish: String
        }
        let data = try Data(contentsOf: directory.appendingPathComponent("responses.json"))
        guard data.count < 2_000_000 else { throw ProbeError.input }
        let responses = try JSONDecoder().decode([Response].self, from: data)
        guard responses.count == cases.count else { throw ProbeError.input }
        var reviewed = [[String: String]]()
        for item in cases {
            let retry = item.retry == true
            let plan = try compile(item, id: UUID(), retry: retry)
            let mode = item.id == "list-empty" ? "missing-source-challenge" :
                retry ? "correction-retry" : plan.input.preparedDraft != nil ? "challenge" : "primary"
            let bytes = Data(plan.input.systemMessage.utf8) + Data([0]) + Data(plan.input.userMessage.utf8)
            guard let row = responses.first(where: { $0.id == item.id && $0.mode == mode }),
                  row.promptSHA256 == digest(bytes) else { throw ProbeError.binding }
            var result = ["id": item.id, "mode": mode, "promptSHA256": row.promptSHA256]
            do {
                guard row.finish == "stop" else { throw ProbeError.output }
                let normalized = try ScribeOutputPolicy.normalizedOutput(row.text)
                result["raw"] = normalized
                result["final"] = try plan.review(normalized)
                result["outcome"] = "reviewed"
            } catch ProbeError.unchanged {
                result["outcome"] = "unchanged"
            } catch {
                result["outcome"] = row.finish == "stop" ? "rejected" : "incomplete"
            }
            reviewed.append(result)
        }
        try JSONSerialization.data(withJSONObject: reviewed, options: [.prettyPrinted, .sortedKeys])
            .write(to: directory.appendingPathComponent("reviewed.json"), options: .withoutOverwriting)
    }

    func run(_ cases: [Example], directory: URL) async throws {
        guard local.capabilities.contains(.semanticGeneration) else { throw ProbeError.unavailable }
        for item in cases {
            let id = UUID()
            let normal = try compile(item, id: id, retry: false)
            if item.base == nil, item.screen == nil,
               !ScribeWritingDirectionParser.parse(item.speech).unresolvedReferences.isEmpty {
                // The coordinator checks source authority before compilation.
                // Probe that compiler only as an explicitly bypassed negative control.
                guard item.id == "list-empty" else { throw ProbeError.route }
                try await observe(item, normal, mode: "missing-source-challenge", sequence: 1, directory: directory)
                continue
            }
            try await observe(item, normal, mode: "primary", sequence: 1, directory: directory)
            if item.retry == true {
                let retry = try compile(item, id: id, retry: true)
                try await observe(item, retry, mode: "correction-retry", sequence: 2, directory: directory)
            } else if normal.input.preparedDraft != nil {
                // Explicit counterfactual only. Never credit it as normal model work.
                let challenge = try compile(item, id: id, retry: false)
                guard challenge.input == normal.input else { throw ProbeError.route }
                try await observe(item, challenge, mode: "challenge", sequence: 2, directory: directory)
            }
        }
    }
}

@main
private enum Probe {
    @MainActor
    static func main() async {
        do {
            let replay = Array(CommandLine.arguments.dropFirst(2)) == ["--review-offline"]
            guard #available(macOS 26.0, *), CommandLine.arguments.count == 2 || replay else { throw ProbeError.input }
            let loaded = (0..<_dyld_image_count()).compactMap { i -> String? in
                guard let c = _dyld_get_image_name(i) else { return nil }
                let url = URL(fileURLWithPath: String(cString: c)).resolvingSymlinksInPath()
                return url.lastPathComponent == "Cadence Debug.debug.dylib" ? url.path : nil
            }
            guard loaded == [URL(fileURLWithPath: CommandLine.arguments[1]).resolvingSymlinksInPath().path]
            else { throw ProbeError.framework }
            let data = FileHandle.standardInput.readDataToEndOfFile()
            guard digest(data) == "250c3919d6f0698f0ae670dbd2196f544aa186ac8f7e4e4d1294901a23bd0530"
            else { throw ProbeError.input }
            let cases = try JSONDecoder().decode([Example].self, from: data)
            let dir = URL(fileURLWithPath: FileManager.default.currentDirectoryPath).resolvingSymlinksInPath()
            let root = URL(fileURLWithPath: "/private/tmp", isDirectory: true).resolvingSymlinksInPath()
            guard dir.path.hasPrefix(root.path + "/"), dir.lastPathComponent.hasPrefix("compose-study."),
                  Set(cases.map(\.id)).count == 17, cases.count == 17 else { throw ProbeError.output }
            if replay {
                try Study().reviewOffline(cases, directory: dir)
            } else {
                try await Study().run(cases, directory: dir)
            }
        } catch {
            print("Study stopped", (error as? ProbeError).map(String.init(describing:)) ?? String(reflecting: type(of: error)))
            exit(1)
        }
    }
}
