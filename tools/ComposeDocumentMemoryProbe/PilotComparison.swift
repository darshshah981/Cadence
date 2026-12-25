import CryptoKit
import Foundation
@testable import Cadence

/// Compile this same source against the two products separately. Only the
/// fixed synthetic document below is accepted. No session or user store opens.
@main
private struct PilotComparison {
    static func digest(_ value: String) -> String {
        SHA256.hash(data: Data(value.utf8)).map { String(format: "%02x", $0) }.joined()
    }

    static func main() async throws {
        guard #available(macOS 26, *), CommandLine.arguments.count == 2,
              ["first", "retry"].contains(CommandLine.arguments[1]) else { exit(2) }
        let arm = CommandLine.arguments[1]
        let speech = "Draft a short update for the client. Thursday, actually Friday. Don’t promise a launch."
        let fact = "The client is Nila and the pilot is tentative."
        let request = ScribeRequest.directDictation(processedDictation: speech)
        let input = try ScribeRequestPolicy.providerSafeInput(
            for: request, destination: .legacyLocal, memoryFacts: [fact], retryCorrection: arm == "retry"
        )
        var receipt = [
            "arm": arm, "system": digest(input.systemMessage), "user": digest(input.userMessage),
            "systemBytes": String(input.systemMessage.utf8.count), "userBytes": String(input.userMessage.utf8.count),
            "path": input.preparedDraft == nil ? "generated" : "prepared",
            "includesDiscardedDay": String(input.userMessage.contains("Thursday")),
            "includesSourceFact": String(input.userMessage.contains(fact)),
        ]
        let provider = FoundationModelsScribeProvider()
        guard provider.capabilities.contains(.semanticGeneration) else { exit(3) }
        let result: ScribeResult
        do { result = try await provider.generate(.init(id: request.id, input: input)) }
        catch let error as ScribeProviderError {
            receipt["result"] = error.rawValue
            try write(receipt)
            return
        }
        receipt["draft"] = result.text
        do {
            #if HISTORICAL
            guard let corrections = ScribeSpokenCorrections(speech, protectedValues: []) else { exit(4) }
            let text = try ScribeRequestPolicy.validateOutput(
                result.text, requiredLiterals: [], spokenRequest: speech, literalMutationAuthorization: speech
            )
            try corrections.validate(text)
            try ScribeRequestPolicy.validateDirectDraftDirectionSeparation(text, spokenRequest: speech, protectedValues: [])
            try ScribeRequestPolicy.validateDirectDraftUncertainty(text, spokenRequest: speech, protectedValues: [])
            try ScribeRequestPolicy.validateDirectDraftRecipient(text, spokenRequest: speech, protectedValues: [])
            try ScribeRecipientRestrictionPolicy.validate(
                output: text, requirements: ScribeRecipientRestrictionPolicy.extract(from: speech)
            )
            #else
            let text = try ScribeRequestPolicy.DirectDraftReview(request: request, facts: [fact]).validate(result.text)
            #endif
            receipt["review"] = text
            receipt["result"] = "accepted"
        } catch { receipt["result"] = "rejected" }
        try write(receipt)
    }

    private static func write(_ receipt: [String: String]) throws {
        let data = try JSONSerialization.data(withJSONObject: receipt, options: [.sortedKeys])
        print("PILOT " + String(decoding: data, as: UTF8.self))
    }
}
