import Foundation
@preconcurrency import WhisperKit
@testable import Cadence

/// Compare the same synthetic audio and final vocabulary editor with and
/// without decoder hints. The negative control contains a similar name.
@main
struct VocabularyProbe {
    static func main() async throws {
        let root = URL(fileURLWithPath: CommandLine.arguments[1])
        let pipeline = try await WhisperKit(WhisperKitConfig(
            model: "openai_whisper-base.en", modelFolder: CommandLine.arguments[2],
            computeOptions: ModelComputeOptions(), verbose: false, logLevel: .error,
            prewarm: false, load: true, download: false, useBackgroundDownloadSession: false
        ))
        guard let tokenizer = pipeline.tokenizer else { throw WhisperEngineError.contextInitializationFailed }
        let app = "synthetic.editor"
        var settings = TranscriptionConfiguration()
        settings.model = .baseEnglish
        settings.vocabularyText = """
        Neela
        [app=synthetic.editor] SwiftUI: Swift UI
        [app=synthetic.other] UnrelatedCanary
        """
        let entries = VocabularyEntry.parseList(from: settings.vocabularyText, bundleIdentifier: app)
        let hint = entries.map(\.canonical).joined(separator: ", ")
        guard hint == "Neela, SwiftUI" else { exit(2) }
        enum Arm: String { case none, dictionary, field }
        let action = ScribeContextActionBinding(
            actionID: UUID(), captureID: UUID(), target: .init(processIdentifier: 1, bundleIdentifier: app),
            opaqueSurfaceID: "synthetic.schedule", eligibility: .eligible
        )
        let policy = ScribeContextPolicySnapshot(isEnabled: true, captureGrants: [
            .init(id: UUID(), scope: .surface(bundleIdentifier: app, opaqueSurfaceID: "synthetic.schedule"),
                  categories: [.fieldVocabulary], window: .init(acceptedAt: Date(), expiresAt: Date().addingTimeInterval(600)),
                  invocation: action),
            .init(id: UUID(), scope: .surface(bundleIdentifier: app, opaqueSurfaceID: "synthetic.schedule"),
                  categories: [.surroundingText], window: .init(acceptedAt: Date(), expiresAt: Date().addingTimeInterval(600)),
                  invocation: action)
        ])
        let permissions = ScribeContextPlatformPermissions(accessibility: true)
        // An explicit, scoped spelling correction is the competing local approach.
        // This alias was selected after observing the first baseline transcript.
        var scoped = settings
        scoped.vocabularyText += "\n[app=synthetic.editor] Neela: Nila"
        var empty = 0
        for (file, expected, order) in [
            ("start.pcm", "Please ask Neela to check the SwiftUI update by Friday.", [Arm.none, .dictionary, .field]),
            ("end.pcm", "Please ask Nina to check the schedule by Thursday.", [Arm.field, .dictionary, .none])
        ] {
            let pcm = try Data(contentsOf: root.appendingPathComponent(file)).withUnsafeBytes {
                $0.bindMemory(to: Int16.self).map { Float($0) / 32_768 }
            }
            let audio = TranscriptionAudioPreprocessor.preprocess(pcm, configuration: settings)
            for arm in order {
                let preparation = ContinuousClock.now
                var prompt = arm == .none ? "" : hint
                var captured = 0
                var hintBytes = 0
                var receipt: ScribeFieldHintApproval?
                if arm == .field {
                    let authorization = try ScribeFieldHintApproval(action: action, policy: policy, permissions: permissions, at: Date())
                    // The field fixture deliberately conflicts with Thursday in the negative control.
                    let sample = "Schedule: Friday (UnrelatedCanary)"
                    let term = try authorization.hint("Friday", from: sample, action: action, policy: policy,
                                                      permissions: permissions, at: Date())
                    receipt = authorization
                    captured = sample.utf8.count
                    hintBytes = term.utf8.count
                    prompt += ", " + term
                }
                let decoderInput = prompt.isEmpty ? "" : " " + prompt
                guard !decoderInput.localizedCaseInsensitiveContains("UnrelatedCanary") else { exit(2) }
                let tokens = decoderInput.isEmpty ? [] : tokenizer.encode(text: decoderInput).filter { $0 < tokenizer.specialTokens.specialTokenBegin }
                guard (arm == .none || !tokens.isEmpty), tokens.count <= 24 else { exit(2) }
                var options = WhisperKitTranscriptionEngine.decodeOptions(for: settings, sampleCount: audio.count)
                if !tokens.isEmpty { options.promptTokens = tokens }
                func checkReceipt() throws {
                    if let receipt {
                        try receipt.revalidate(action: action, policy: policy, permissions: permissions, at: Date())
                    }
                }
                try checkReceipt()
                let start = ContinuousClock.now
                let results = try await pipeline.transcribe(audioArray: audio, decodeOptions: options)
                let elapsed = start.duration(to: .now)
                try checkReceipt()
                let raw = results.map(\.text).joined(separator: " ").trimmingCharacters(in: .whitespacesAndNewlines)
                let final = VocabularyPostProcessor.apply(to: raw, configuration: settings, bundleIdentifier: app)
                guard !raw.localizedCaseInsensitiveContains("UnrelatedCanary"), !final.localizedCaseInsensitiveContains("UnrelatedCanary") else { exit(2) }
                if raw.isEmpty { empty += 1 }
                if arm == .none {
                    let corrected = VocabularyPostProcessor.apply(to: raw, configuration: scoped, bundleIdentifier: app)
                    let unrelated = VocabularyPostProcessor.apply(to: raw, configuration: scoped, bundleIdentifier: "synthetic.unrelated")
                    guard unrelated == raw else { exit(2) }
                    print("synthetic=\(file) scopedAliasExact=\(corrected == expected)")
                }
                let positive = file == "start.pcm"
                let wanted = positive ? ["Neela", "SwiftUI", "Friday"] : ["Nina", "Thursday"]
                let forbidden = positive ? ["Nina", "Thursday"] : ["Neela", "SwiftUI", "Friday"]
                func matches(_ text: String) -> String {
                    let words = Set(text.split { !$0.isLetter && !$0.isNumber }.map(String.init))
                    return wanted.map { "\($0)=\(words.contains($0))" }.joined(separator: ",")
                }
                func unrelatedCount(_ text: String) -> Int {
                    let blocked = Set(forbidden.map { $0.lowercased() })
                    return text.split { !$0.isLetter && !$0.isNumber }
                        .filter { blocked.contains($0.lowercased()) }.count
                }
                print("synthetic=\(file) arm=\(arm.rawValue) capturedBytes=\(captured) hintBytes=\(hintBytes) promptBytes=\(decoderInput.utf8.count) tokens=\(tokens.count) prep=\(preparation.duration(to: start)) decode=\(elapsed) rawUnrelated=\(unrelatedCount(raw)) finalUnrelated=\(unrelatedCount(final)) rawExact=\(raw == expected) exact=\(final == expected) rawSpellings=\(matches(raw)) finalSpellings=\(matches(final))")
            }
        }
        print("emptyDecodes=\(empty) of 6")
    }
}
