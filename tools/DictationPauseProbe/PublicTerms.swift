import Foundation
@testable import Cadence

/// Compare the same prepared speech model with both dictionary settings.
/// Only the public benchmark accepted by public-terms.sh reaches this program.
@main
private enum PublicTerms {
    private enum Failure: Error { case input, emptyDictionary, warmup, modelChanged }

    private struct Term: Codable {
        let text: String
        let category: String
    }

    private struct Score {
        var total = 0
        var raw = 0
        var written = 0
    }

    static func main() async {
        do { try await compare() }
        catch let failure as Failure {
            FileHandle.standardError.write(Data("Public comparison stopped (\(failure)).\n".utf8))
            exit(1)
        } catch {
            FileHandle.standardError.write(Data("Could not complete the public vocabulary comparison.\n".utf8))
            exit(1)
        }
    }

    static func compare() async throws {
        let args = CommandLine.arguments
        guard args.count == 2 || (args.count == 3 && args[2] == "--turbo") else { throw Failure.input }
        let model: WhisperModelOption = args.count == 3 ? .largeV3 : .baseEnglish
        let directory = URL(fileURLWithPath: CommandLine.arguments[1], isDirectory: true)
        let labels = try JSONDecoder().decode([[Term]].self, from: Data(
            contentsOf: directory.appendingPathComponent("labels.json")
        ))
        let total = labels.reduce(0) { $0 + $1.count }
        guard (labels.count == 12 && total == 64) || (labels.count == 681 && total == 884) else {
            throw Failure.input
        }
        guard !CurrentSpeechVocabulary.shared.terms.isEmpty else { throw Failure.emptyDictionary }
        let engine = WhisperKitTranscriptionEngine(startup: .dictation)
        let compose = WhisperKitTranscriptionEngine(isComposeEngine: true, dictationSource: engine)
        var config = TranscriptionConfiguration(model: model, decodingMode: .beamSearch, livePreviewEnabled: false)
        try await engine.updateConfiguration(config)
        try await engine.prepare()
        #if arch(arm64)
        let initial = await engine.preparedModelID
        let limit = ContinuousClock.now.advanced(by: .seconds(model == .largeV3 ? 600 : 300))
        while await engine.preparedModelID == initial {
            guard ContinuousClock.now < limit else { throw Failure.warmup }
            try await Task.sleep(for: .milliseconds(100))
        }
        #endif
        guard let expected = await engine.preparedModelID, await engine.hasRecognitionHints,
              await engine.statusSummary().contains(model.shortLabel) else { throw Failure.warmup }
        var scores: [Bool: [String: Score]] = [:]
        for (index, entities) in labels.enumerated() {
            if index.isMultiple(of: 100) {
                let progress = "Compared \(index) of \(labels.count) public clips.\n"
                FileHandle.standardError.write(Data(progress.utf8))
            }
            let bytes = try Data(contentsOf: directory.appendingPathComponent("\(index).pcm"))
            guard !bytes.isEmpty, bytes.count.isMultiple(of: 2), bytes.count <= 960_000 else { throw Failure.input }
            let samples = bytes.withUnsafeBytes { $0.bindMemory(to: Int16.self).map { Float($0) / 32_768 } }
            // Prefer a complete product over its company prefix. One occurrence
            // of “Apple Watch” cannot also satisfy a separate “Apple” label.
            let names = Dictionary(grouping: entities, by: \.text)
            let alternatives = names.keys.sorted { $0.utf16.count > $1.utf16.count }
                .map { NSRegularExpression.escapedPattern(for: $0) }.joined(separator: "|")
            let pattern = #"(?<!\w)(?:"# + alternatives + #")(?!\w)"#
            let match = try NSRegularExpression(pattern: pattern)
            func occurrences(_ text: String) -> [String: Int] {
                var result: [String: Int] = [:]
                for hit in match.matches(in: text, range: NSRange(text.startIndex..., in: text)) {
                    if let range = Range(hit.range, in: text) {
                        result[String(text[range]), default: 0] += 1
                    }
                }
                return result
            }
            for enabled in (index.isMultiple(of: 2) ? [true, false] : [false, true]) {
                config.currentVocabularyEnabled = enabled
                try await engine.updateConfiguration(config)
                let route = model == .largeV3 && !index.isMultiple(of: 2) ? compose : engine
                if route === compose { try await compose.updateConfiguration(config) }
                try await route.startSession()
                guard await route.preparedModelID == expected else { throw Failure.modelChanged }
                await route.appendAudio(.init(samples: samples, frameCount: samples.count, sampleRate: 16_000))
                let result = try await route.finishSession(metrics: .init(
                    duration: Double(samples.count) / 16_000, frameCount: samples.count, sampleRate: 16_000,
                    speechDetected: true, speechFrameCount: samples.count, peakLevel: 0.5
                ))
                guard await engine.preparedModelID == expected else { throw Failure.modelChanged }
                let raw = result.cleanedText
                let written = VocabularyPostProcessor.apply(to: raw, configuration: config)
                let heard = occurrences(raw)
                let delivered = occurrences(written)
                for (name, items) in names {
                    guard let category = items.first?.category, !name.isEmpty else { throw Failure.input }
                    let dataset = category.hasPrefix("earnings-") ? "earnings" : "ai-terms"
                    for group in [dataset, category] {
                        var score = scores[enabled]?[group] ?? Score()
                        score.total += items.count
                        score.raw += min(items.count, heard[name, default: 0])
                        score.written += min(items.count, delivered[name, default: 0])
                        scores[enabled, default: [:]][group] = score
                    }
                }
            }
        }
        print("clips=\(labels.count) compact=\(await engine.usesCompactDecoder) same_model=true model=\(model.displayName) tiledEncoder=\(await engine.usesTiledEncoder)")
        for enabled in [false, true] {
            for (group, score) in (scores[enabled] ?? [:]).sorted(by: { $0.key < $1.key }) {
                print("vocabulary=\(enabled) category=\(group) mentions=\(score.total) raw=\(score.raw) written=\(score.written)")
            }
        }
    }
}
