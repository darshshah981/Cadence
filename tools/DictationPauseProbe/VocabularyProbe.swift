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
        let tokens = tokenizer.encode(text: " " + hint).filter { $0 < tokenizer.specialTokens.specialTokenBegin }
        guard !tokens.isEmpty, tokens.count <= 24 else { exit(2) }
        // An explicit, scoped spelling correction is the competing local approach.
        // This alias was selected after observing the first baseline transcript.
        var scoped = settings
        scoped.vocabularyText += "\n[app=synthetic.editor] Neela: Nila"
        var empty = 0
        for (file, expected, order) in [
            ("start.pcm", "Please ask Neela to check the SwiftUI update by Friday.", [false, true]),
            ("end.pcm", "Please ask Nina to check the schedule by Thursday.", [true, false])
        ] {
            let pcm = try Data(contentsOf: root.appendingPathComponent(file)).withUnsafeBytes {
                $0.bindMemory(to: Int16.self).map { Float($0) / 32_768 }
            }
            let audio = TranscriptionAudioPreprocessor.preprocess(pcm, configuration: settings)
            for hinted in order {
                var options = WhisperKitTranscriptionEngine.decodeOptions(for: settings, sampleCount: audio.count)
                if hinted { options.promptTokens = tokens }
                let start = ContinuousClock.now
                let results = try await pipeline.transcribe(audioArray: audio, decodeOptions: options)
                let elapsed = start.duration(to: .now)
                let raw = results.map(\.text).joined(separator: " ").trimmingCharacters(in: .whitespacesAndNewlines)
                let final = VocabularyPostProcessor.apply(to: raw, configuration: settings, bundleIdentifier: app)
                guard !final.contains("UnrelatedCanary") else { exit(2) }
                if raw.isEmpty { empty += 1 }
                if !hinted {
                    let corrected = VocabularyPostProcessor.apply(to: raw, configuration: scoped, bundleIdentifier: app)
                    let unrelated = VocabularyPostProcessor.apply(to: raw, configuration: scoped, bundleIdentifier: "synthetic.unrelated")
                    guard unrelated == raw else { exit(2) }
                    print("synthetic=\(file) scopedAliasExact=\(corrected == expected) corrected=\(corrected)")
                }
                print("synthetic=\(file) tokens=\(hinted ? tokens.count : 0) decode=\(elapsed) exact=\(final == expected) raw=\(raw) final=\(final)")
            }
        }
        print("emptyDecodes=\(empty) of 4")
    }
}
