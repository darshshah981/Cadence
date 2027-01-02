import Foundation
@testable import Cadence

/// Replays only the digest-checked public clips prepared by turbo.sh. No microphone or text delivery.
@main
private enum Turbo {
    private enum Failure: Error { case input, warmup, differentModel, timing, accuracy }
    private struct Label: Decodable { let source: String; let reference: String }

    private enum Arm: String, CaseIterable {
        case base, stock, tuned
        var model: WhisperModelOption { self == .base ? .baseEnglish : .largeV3 }
    }

    private struct Route {
        let dictation: WhisperKitTranscriptionEngine
        let compose: WhisperKitTranscriptionEngine
        let id: ObjectIdentifier
    }

    private struct Sample {
        let arm: Arm
        let compose: Bool
        let source: String
        let words: Int
        let edits: Int
        let firstMiss: Bool
        let empty: Bool
        let milliseconds: Double
        let reused: Bool
    }

    static func main() async {
        do { try await run() }
        catch Failure.accuracy {
            FileHandle.standardError.write(Data("Turbo missed a speech quality check. Review the group counts or long-turn comparison.\n".utf8))
            exit(2)
        } catch {
            FileHandle.standardError.write(Data("Public speech comparison stopped. Check the fixtures and installed models.\n".utf8))
            exit(1)
        }
    }

    private static func words(_ text: String) -> [String] {
        text.lowercased().replacingOccurrences(of: "’", with: "'")
            .split { !$0.isLetter && !$0.isNumber && $0 != "'" }.map(String.init)
    }

    private static func distance(_ reference: [String], _ heard: [String]) -> Int {
        var row = Array(0...heard.count)
        for (i, word) in reference.enumerated() {
            var next = [i + 1]
            for (j, token) in heard.enumerated() {
                next.append(min(next[j] + 1, row[j + 1] + 1, row[j] + (word == token ? 0 : 1)))
            }
            row = next
        }
        return row.last ?? reference.count
    }

    private static func warm(_ arm: Arm, in folder: URL) async throws -> Route {
        // The reference directory links to the installed originals and excludes any optional caches.
        let folderOverride = arm == .stock ? folder.appendingPathComponent("reference") : nil
        let source = WhisperKitTranscriptionEngine(startup: .dictation, modelStoreOverride: folderOverride)
        let borrower = WhisperKitTranscriptionEngine(isComposeEngine: true, dictationSource: source)
        let settings = TranscriptionConfiguration(
            model: arm.model, decodingMode: .beamSearch, livePreviewEnabled: false,
            prepareLargeSpeechDuringPauses: arm == .tuned, currentVocabularyEnabled: arm != .stock
        )
        try await source.updateConfiguration(settings)
        try await borrower.updateConfiguration(settings)
        try await source.prepare()
        #if arch(arm64)
        let original = await source.preparedModelID
        let deadline = ContinuousClock.now.advanced(by: .seconds(600))
        while await source.preparedModelID == original {
            guard ContinuousClock.now < deadline else { throw Failure.warmup }
            try await Task.sleep(for: .milliseconds(100))
        }
        #endif
        guard let id = await source.preparedModelID,
              await source.statusSummary().contains(arm.model.shortLabel),
              await source.hasRecognitionHints else { throw Failure.warmup }
        let tiled = await source.usesTiledEncoder
        let requireTiled = ProcessInfo.processInfo.environment["CADENCE_REQUIRE_TILED_TURBO"] == "1"
        guard arm == .tuned ? (!requireTiled || tiled) : !tiled else { throw Failure.differentModel }
        print("ready=\(arm.rawValue) compactBase=\(await source.usesCompactDecoder) tiledEncoder=\(tiled)")
        fflush(stdout)
        return Route(dictation: source, compose: borrower, id: id)
    }

    private enum Delivery: String { case direct, replay, stream, long }

    private static func feed(_ audio: [Float], to engine: WhisperKitTranscriptionEngine,
                             delivery: Delivery) async throws {
        let split: Int
        switch delivery {
        case .direct: split = audio.count
        case .replay: split = max(0, audio.count - 28_800)
        case .stream: split = 0
        case .long: split = min(audio.count, 29 * 16_000)
        }
        if split > 0 {
            await engine.appendAudio(.init(samples: Array(audio.prefix(split)), frameCount: split, sampleRate: 16_000))
        }
        let epoch = ContinuousClock.now
        for i in stride(from: split, to: audio.count, by: 320) {
            let end = min(i + 320, audio.count)
            let deadline = epoch.advanced(by: .microseconds((end - split) * 1_000_000 / 16_000))
            try await Task.sleep(until: deadline, clock: .continuous)
            let chunk = AudioChunk(samples: Array(audio[i..<end]), frameCount: end - i, sampleRate: 16_000)
            await engine.appendAudio(chunk)
        }
    }

    private static func samples(_ index: Int, in folder: URL) throws -> [Float] {
        let bytes = try Data(contentsOf: folder.appendingPathComponent("\(index).pcm"))
        guard !bytes.isEmpty, bytes.count.isMultiple(of: 4) else { throw Failure.input }
        var audio = [Float](repeating: 0, count: bytes.count / 4)
        _ = audio.withUnsafeMutableBytes { bytes.copyBytes(to: $0) }
        return audio
    }

    /// Join whole public utterances. The reference gets the same samples
    /// and model. It has no work to do during capture, so only the candidate
    /// needs a paced feed after the first window can close.
    private static func longTurns(_ labels: [Label], in folder: URL) async throws {
        let route = try await warm(.tuned, in: folder)
        var next = ["clean": 0, "other": 0]
        var hits = 0
        for (i, target) in [0, 36, 39, 64, 67].enumerated() {
            let source = (i == 2 || i == 3) ? "other" : "clean"
            var audio = [Float]()
            var expected = [String]()
            repeat {
                guard let n = labels.indices.first(where: { $0 >= next[source, default: 0] && labels[$0].source == source })
                else { throw Failure.input }
                audio += try samples(n, in: folder)
                expected += words(labels[n].reference)
                if i > 0 { next[source] = n + 1 }
            } while audio.count < target * 16_000
            let engine = i.isMultiple(of: 2) ? route.compose : route.dictation
            let metrics = AudioCaptureSessionMetrics(
                duration: Double(audio.count) / 16_000, frameCount: audio.count, sampleRate: 16_000,
                speechDetected: true, speechFrameCount: audio.count, peakLevel: 0.5
            )
            var text: [Bool: String] = [:]
            for early in i.isMultiple(of: 2) ? [true, false] : [false, true] {
                let config = TranscriptionConfiguration(
                    model: .largeV3, decodingMode: .beamSearch, livePreviewEnabled: false,
                    prepareLargeSpeechDuringPauses: early
                )
                try await route.dictation.updateConfiguration(config)
                try await route.compose.updateConfiguration(config)
                try await engine.startSession()
                guard await engine.preparedModelID == route.id else { throw Failure.differentModel }
                try await feed(audio, to: engine, delivery: early && i > 0 ? .long : .direct)
                let stop = ProcessInfo.processInfo.systemUptime
                let result = try await engine.finishSession(metrics: metrics)
                let ms = (ProcessInfo.processInfo.systemUptime - stop) * 1_000
                let reused = await engine.lastReusedWindowCount
                let refreshed = await engine.lastRefreshCount
                guard !result.cleanedText.isEmpty, await route.dictation.preparedModelID == route.id,
                      early || (reused == 0 && refreshed == 0) else { throw Failure.differentModel }
                text[early] = result.cleanedText
                if i > 0 {
                    hits += reused
                    print("long=\(i) compose=\(i.isMultiple(of: 2)) quiet=\(early) seconds=\(Int(metrics.duration))" +
                          " ms=\(Int(ms.rounded())) windows=\(reused) refreshes=\(refreshed) edits=\(distance(expected, words(result.cleanedText)))/\(expected.count)")
                    fflush(stdout)
                }
            }
            guard let stock = text[false], let tuned = text[true],
                  stock.utf8.elementsEqual(tuned.utf8) else { throw Failure.accuracy }
        }
        guard hits > 0 else { throw Failure.timing }
        print("long_turns=4 text_changes=0 reused_windows=\(hits)")
    }

    private static func run() async throws {
        let args = CommandLine.arguments
        guard args.count == 3, let delivery = Delivery(rawValue: args[2]) else { throw Failure.input }
        let folder = URL(fileURLWithPath: args[1], isDirectory: true)
        let labels = try JSONDecoder().decode([Label].self, from: Data(contentsOf: folder.appendingPathComponent("labels.json")))
        guard [24, 93, 190].contains(labels.count), !CurrentSpeechVocabulary.shared.terms.isEmpty else { throw Failure.input }
        if delivery == .long { return try await longTurns(labels, in: folder) }
        var routes: [Arm: Route] = [:]
        for arm in Arm.allCases { routes[arm] = try await warm(arm, in: folder) }
        var results = [Sample]()
        var differences = 0
        for index in -2..<labels.count {
            let file = max(index, 0)
            let label = labels[file]
            let reference = words(label.reference)
            guard !reference.isEmpty else { throw Failure.input }
            let audio = try samples(file, in: folder)
            let metrics = AudioCaptureSessionMetrics(
                duration: Double(audio.count) / 16_000, frameCount: audio.count, sampleRate: 16_000,
                speechDetected: true, speechFrameCount: audio.count, peakLevel: 0.5
            )
            let compose = !index.isMultiple(of: 2)
            var texts = [Arm: String]()
            // Reverse within both routes. No shortcut always goes first.
            let order = (index / 2).isMultiple(of: 2) ? Arm.allCases : Array(Arm.allCases.reversed())
            for arm in order {
                guard let route = routes[arm] else { throw Failure.input }
                let engine = compose ? route.compose : route.dictation
                try await engine.startSession()
                guard await engine.preparedModelID == route.id else { throw Failure.differentModel }
                try await feed(audio, to: engine, delivery: index < 0 ? .direct : delivery)
                let stop = ProcessInfo.processInfo.systemUptime
                let transcript: FinalTranscript?
                do { transcript = try await engine.finishSession(metrics: metrics) }
                catch WhisperEngineError.noTranscript { transcript = nil }
                let ms = (ProcessInfo.processInfo.systemUptime - stop) * 1_000
                guard await route.dictation.preparedModelID == route.id else { throw Failure.differentModel }
                guard ms.isFinite, ms >= 0 else { throw Failure.timing }
                if index < 0 { continue }
                let text = transcript?.cleanedText ?? ""
                texts[arm] = text
                let actual = words(text)
                results.append(Sample(
                    arm: arm, compose: compose, source: label.source, words: reference.count, edits: distance(reference, actual),
                    firstMiss: reference.first != actual.first, empty: text.isEmpty, milliseconds: ms,
                    reused: transcript?.reusedPreview == true
                ))
            }
            if index >= 0, let a = texts[.stock], let b = texts[.tuned], !a.utf8.elementsEqual(b.utf8) { differences += 1 }
            if index > 0, index.isMultiple(of: 25) {
                print("compared=\(index)/\(labels.count)")
                fflush(stdout)
            }
        }

        print("mode=\(args[2]) turbo_text_changes=\(differences)/\(labels.count)")
        let stock = results.filter { $0.arm == .stock }
        let tuned = results.filter { $0.arm == .tuned }
        guard stock.count == labels.count, tuned.count == labels.count else { throw Failure.input }
        let pairs = Array(zip(stock, tuned))
        let differencesMS = pairs.map { $0.milliseconds - $1.milliseconds }.sorted()
        let medianGain = (differencesMS[(pairs.count - 1) / 2] + differencesMS[pairs.count / 2]) / 2
        let worse = pairs.filter { $0.edits < $1.edits }
        print("paired=\(pairs.count) median_saved_ms=\(Int(medianGain.rounded()))" +
              " faster=\(differencesMS.filter { $0 > 0 }.count)" +
              " more_edits=\(worse.count) fewer_edits=\(pairs.filter { $0.edits > $1.edits }.count)")
        var accuracyHeld = worse.isEmpty
        var referenceScores = [String: (Int, Int, Int)]()
        for arm in Arm.allCases {
            let all = results.filter { $0.arm == arm }
            guard all.count == labels.count, all.contains(where: { !$0.empty }) else { throw Failure.input }
            let groups: [(String, [Sample])] = [
                ("both", all), ("dictation", all.filter { !$0.compose }), ("compose", all.filter(\.compose)),
                ("clean", all.filter { $0.source == "clean" }), ("other", all.filter { $0.source == "other" }),
                ("short", all.filter { $0.words <= 6 })
            ]
            for (name, subset) in groups {
                guard !subset.isEmpty else { throw Failure.input }
                let score = (subset.map(\.edits).reduce(0, +), subset.filter(\.firstMiss).count, subset.filter(\.empty).count)
                if arm == .stock { referenceScores[name] = score }
                if arm == .tuned {
                    guard let ref = referenceScores[name] else { throw Failure.input }
                    if score.0 > ref.0 || score.1 > ref.1 || score.2 > ref.2 { accuracyHeld = false }
                }
                let ms = subset.map(\.milliseconds).sorted()
                let p50 = (ms[(ms.count - 1) / 2] + ms[ms.count / 2]) * 0.5
                let p95 = ms[Int(ceil(Double(ms.count) * 0.95)) - 1]
                print("arm=\(arm.rawValue) group=\(name) n=\(ms.count) median_ms=\(Int(p50.rounded())) p95_ms=\(Int(p95.rounded()))" +
                      " edits=\(score.0)/\(subset.map(\.words).reduce(0, +))" +
                      " first_miss=\(score.1) empty=\(score.2) reused=\(subset.filter(\.reused).count)")
            }
        }
        guard accuracyHeld else { throw Failure.accuracy }
    }
}
