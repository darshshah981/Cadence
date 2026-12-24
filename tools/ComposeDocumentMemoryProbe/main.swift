import Foundation
@testable import Cadence

/// Synthetic requests only. No settings, history, microphone or live editor.
@main
struct ComposeDocumentMemoryProbe {
    static func main() async {
        do { try await run() }
        catch {
            print("Synthetic evaluation failed (\(type(of: error))).")
            exit(1)
        }
    }

    private static func run() async throws {
        let speech = "Draft a short update for the client. Thursday, actually Friday. Don’t promise a launch."
        let fact = "The client is Nila and the pilot is tentative."
        let request = ScribeRequest.directDictation(processedDictation: speech)
        let clock = ContinuousClock()
        var timings = [[Double](), [Double]()]
        var variants = [ProviderSafeScribeInput]()
        for round in 0...100 {
            for index in [round % 2, 1 - round % 2] {
                let start = clock.now
                let input = try ScribeRequestPolicy.providerSafeInput(
                    for: request, destination: .legacyLocal, memoryFacts: index == 0 ? [] : [fact]
                )
                let elapsed = start.duration(to: clock.now).components
                if round == 0 {
                    variants.append(input)
                } else {
                    precondition(input == variants[index])
                    timings[index].append(Double(elapsed.seconds) * 1000 + Double(elapsed.attoseconds) / 1e15)
                }
            }
        }
        for (index, samples) in timings.enumerated() {
            let ordered = samples.sorted()
            print("compile facts=\(index) n=\(ordered.count) median_ms=\(ordered[49]) p95_ms=\(ordered[94])")
        }
        guard CommandLine.arguments.contains("--generate") else { return }
        guard #available(macOS 26, *) else { throw ScribeProviderError.unavailable }
        let provider = FoundationModelsScribeProvider()
        var failures = 0
        for (index, input) in variants.enumerated() {
            guard input.preparedDraft == nil else { throw ScribeProviderError.invalidResult }
            let start = clock.now
            let result = try await provider.generate(.init(id: request.id, input: input))
            print("Synthetic local draft facts=\(index) elapsed=\(start.duration(to: clock.now))")
            do {
                let text = try ScribeRequestPolicy.validateOutput(
                    result.text, requiredLiterals: [], spokenRequest: speech, literalMutationAuthorization: speech
                )
                try ScribeRequestPolicy.validateDirectDraftDirectionSeparation(text, spokenRequest: speech, protectedValues: [])
                try ScribeRequestPolicy.validateDirectDraftUncertainty(text, spokenRequest: speech, protectedValues: [])
                try ScribeRequestPolicy.validateDirectDraftRecipient(text, spokenRequest: speech, protectedValues: [])
                print(text)
                let lower = text.lowercased()
                let expected = index == 1
                    ? lower.contains("nila") && lower.contains("pilot") && lower.contains("tentativ")
                    : !lower.contains("nila") && !lower.contains("pilot")
                guard expected, !lower.contains("launch"), !lower.contains("i’ll"), !lower.contains("i'll") else {
                    throw ScribeProviderError.invalidResult
                }
                print("Sample checks passed. Review meaning separately.")
            } catch {
                failures += 1
                print("Sample checks failed for facts=\(index). Raw synthetic output follows.")
                print(result.text)
            }
        }
        if failures > 0 { exit(1) }
    }
}
