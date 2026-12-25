import Foundation
@testable import Cadence

/// Measures decoder work around a simulated release. Uses only generated audio.
@main
struct DictationPauseProbe {
    static func main() async {
        do { try await run() }
        catch {
            print("Pause probe failed: \(type(of: error))")
            exit(1)
        }
    }

    static func run() async throws {
        let directory = URL(fileURLWithPath: CommandLine.arguments[1])
        guard let count = Int(CommandLine.arguments[2]), (1...1000).contains(count) else { exit(2) }
        func samples(_ file: String) throws -> [Float] {
            try Data(contentsOf: directory.appendingPathComponent(file)).withUnsafeBytes {
                $0.bindMemory(to: Int16.self).map { Float($0) / 32768 }
            }
        }
        let first = try samples("start.pcm") + [Float](repeating: 0, count: 8_000)
        let long = CommandLine.arguments.last == "long"
        if long && !(192_001...480_000).contains(first.count) { exit(2) }
        let last = try samples("end.pcm")
        let compose = CommandLine.arguments.last == "compose"
        let engine = WhisperKitTranscriptionEngine(isComposeEngine: compose)
        let clock = ContinuousClock()
        func milliseconds(since start: ContinuousClock.Instant) -> Double {
            let elapsed = start.duration(to: clock.now).components
            return Double(elapsed.seconds) * 1_000 + Double(elapsed.attoseconds) / 1e15
        }
        if let mode = CommandLine.arguments.last, ["cold", "overlap"].contains(mode) {
            // Each mode runs in a fresh process. No explicit prepare call and
            // no preview decoding. Check readiness before the simulated stop.
            let engine = WhisperKitTranscriptionEngine(isComposeEngine: mode == "overlap")
            try await engine.startSession()
            let start = clock.now
            let head = Array(first.prefix(320))
            await engine.appendAudio(.init(samples: head, frameCount: head.count, sampleRate: 16_000))
            let appendTime = milliseconds(since: start)
            try await Task.sleep(for: .seconds(Double(first.count - head.count) / 16_000))
            let rest = Array(first.dropFirst(head.count))
            await engine.appendAudio(.init(samples: rest, frameCount: rest.count, sampleRate: 16_000))
            let ready = await engine.isPrepared()
            let release = clock.now
            let result = try await engine.finishSession(metrics: .init(
                duration: Double(first.count) / 16_000, frameCount: first.count, sampleRate: 16_000,
                speechDetected: true, speechFrameCount: first.count - 8_000, peakLevel: 0.5
            ))
            print("mode=\(mode) append_ms=\(appendTime) ready=\(ready) release_ms=\(milliseconds(since: release))")
            print("synthetic=\(result.cleanedText)")
            guard ready == (mode == "overlap"), !result.reusedPreview,
                  result.cleanedText.lowercased().contains("thursday") else { exit(1) }
            return
        }
        let load = clock.now
        try await engine.prepare()
        print("prepare_ms=\(milliseconds(since: load)) first_seconds=\(Double(first.count) / 16_000)")
        func trial(early: Bool, correction: Bool) async throws -> (FinalTranscript, Double, Double) {
            try await engine.updateConfiguration(.init(livePreviewEnabled: early))
            try await engine.startSession()
            let start: ContinuousClock.Instant
            if compose {
                start = clock.now
                // Exercise the actual pause detector without manually calling
                // previewTranscript or waiting for an inference to finish.
                for offset in stride(from: 0, to: first.count, by: 320) {
                    let frame = Array(first[offset..<min(offset + 320, first.count)])
                    await engine.appendAudio(.init(samples: frame, frameCount: frame.count, sampleRate: 16_000))
                }
                try await Task.sleep(for: .milliseconds(180))
            } else {
                await engine.appendAudio(.init(samples: first, frameCount: first.count, sampleRate: 16_000))
                start = clock.now
                if early { _ = await engine.previewTranscript() }
            }
            let tail = correction ? last : Array(repeating: Float.zero, count: 1_600)
            await engine.appendAudio(.init(samples: tail, frameCount: tail.count, sampleRate: 16_000))
            let frames = first.count + tail.count
            let release = clock.now
            let result = try await engine.finishSession(metrics: .init(
                duration: Double(frames) / 16_000, frameCount: frames, sampleRate: 16_000,
                speechDetected: true, speechFrameCount: frames - 8_000, peakLevel: 0.5
            ))
            return (result, milliseconds(since: release), milliseconds(since: start))
        }
        // Detected arms do not receive the join offset. Keep the fixed
        // boundary arms for comparison with earlier measurements.
        if let mode = CommandLine.arguments.last,
           ["tail", "repeat-tail", "detect-tail", "detect-repeat-tail"].contains(mode) {
            let recording = first + last
            let detected = mode.hasPrefix("detect-")
            let prefixAudio: [Float]
            let suffixAudio: [Float]
            if detected {
                var tracker = TranscriptionAudioPreprocessor.PauseTracker()
                tracker.advance(in: recording)
                guard let gap = tracker.longestInternalPause else {
                    print("No internal pause with resumed speech. Full recognition required.")
                    exit(2)
                }
                let cut = gap.lowerBound + gap.count / 2
                guard cut >= 16_000, recording.count - cut >= 8_000 else { exit(2) }
                prefixAudio = Array(recording[..<cut])
                suffixAudio = Array(recording[cut...])
                print("quietFrames=\(gap.count) prefixFrames=\(cut) suffixFrames=\(suffixAudio.count)")
            } else {
                prefixAudio = first
                suffixAudio = last
            }

            func previewPrefix() async throws -> PreviewTranscript {
                try await engine.updateConfiguration(.init(livePreviewEnabled: true))
                try await engine.startSession()
                let partial = prefixAudio.count / 2
                var previous = PreviewTranscript(confirmedText: "", unconfirmedText: "")
                for range in [0..<partial, partial..<prefixAudio.count] {
                    let audio = Array(prefixAudio[range])
                    await engine.appendAudio(.init(samples: audio, frameCount: audio.count, sampleRate: 16_000))
                    guard let preview = await engine.previewTranscript(), !preview.isExcerpt,
                          !preview.composedText.isEmpty else {
                        await engine.cancelSession()
                        throw WhisperEngineError.noTranscript
                    }
                    previous = previous.updating(with: preview.composedText, hypothesisID: preview.hypothesisID)
                }
                await engine.cancelSession()
                return previous
            }
            func decode(_ samples: [Float]) async throws -> String {
                try await engine.updateConfiguration(.init(livePreviewEnabled: false))
                try await engine.startSession()
                await engine.appendAudio(.init(samples: samples, frameCount: samples.count, sampleRate: 16_000))
                let result = try await engine.finishSession(metrics: .init(
                    duration: Double(samples.count) / 16_000, frameCount: samples.count, sampleRate: 16_000,
                    speechDetected: true, speechFrameCount: samples.count, peakLevel: 0.5
                ))
                guard !result.reusedPreview, !result.cleanedText.isEmpty else { exit(2) }
                return result.cleanedText
            }
            var differences = 0
            var changedPrefixes = 0
            var missingPrefixes = 0
            for round in 0..<count {
                let prefixStart = clock.now
                let preview: PreviewTranscript?
                let head: String
                if detected {
                    let current = try await previewPrefix()
                    preview = current
                    head = current.composedText
                } else {
                    preview = nil
                    head = try await decode(prefixAudio)
                }
                print("round=\(round) prefix_ms=\(milliseconds(since: prefixStart))")
                var full = "", tail = ""
                for split in [round.isMultiple(of: 2), !round.isMultiple(of: 2)] {
                    let start = clock.now
                    let text = try await decode(split ? suffixAudio : recording)
                    print("round=\(round) arm=\(split ? "tail" : "full") decode_ms=\(milliseconds(since: start))")
                    if split { tail = text } else { full = text }
                }
                let joined = head + " " + tail
                let words = joined.lowercased().split { !$0.isLetter }
                let reference = full.lowercased().split { !$0.isLetter }
                let exact = joined.utf8.elementsEqual(full.utf8)
                let expectedTail = mode.hasSuffix("repeat-tail") ? "thursday afternoon actually make that friday morning" : "actually make that friday morning"
                let expected = ("please schedule the project review for thursday afternoon " + expectedTail).split(separator: " ")
                print("exact=\(exact) first=\(words.first == reference.first) last=\(words.last == reference.last) splitWords=\(words == expected) fullWords=\(reference == expected)")
                if let preview {
                    let retained = preview.retainedPrefix(in: full)
                    if retained == nil { missingPrefixes += 1 }
                    if retained == false { changedPrefixes += 1 }
                    let stable = retained.map { $0 ? "retained" : "changed" } ?? "unavailable"
                    print("stablePrefix=\(stable) stableWords=\(preview.confirmedText.split(whereSeparator: \.isWhitespace).count)")
                }
                if !exact || words != expected || reference != expected { differences += 1 }
            }
            print("differences=\(differences) of \(count)")
            if detected {
                print("prefixChanged=\(changedPrefixes) prefixUnavailable=\(missingPrefixes) of \(count)")
            }
            if differences > 0 || changedPrefixes > 0 { exit(1) }
            if missingPrefixes > 0 { exit(2) }
            return
        }
        var mismatches = 0
        for correction in [false, true] {
            var timings = [[Double](), [Double]()]
            var total = timings
            var hits = 0
            for round in 0...count {
                var pair = [String]()
                for index in [round % 2, 1 - round % 2] {
                    let (result, elapsed, work) = try await trial(early: index == 1, correction: correction)
                    pair.append(result.cleanedText)
                    if round == 0 {
                        print("warmup correction=\(correction) early=\(index) release_ms=\(elapsed) synthetic=\(result.cleanedText)")
                    } else {
                        timings[index].append(elapsed)
                        total[index].append(work)
                        if result.reusedPreview { hits += 1 }
                        if result.reusedPreview != (index == 1 && !correction) { mismatches += 1 }
                    }
                }
                let text = pair[0].lowercased()
                if pair[0] != pair[1] || (compose && !text.contains("thursday")) || (correction && !text.contains("friday"))
                    || (long && (!text.contains("budget") || !text.contains("thursday"))) { mismatches += 1 }
            }
            for index in 0...1 {
                let sorted = timings[index].sorted()
                let p95 = Int(ceil(Double(count) * 0.95)) - 1
                print("correction=\(correction) early=\(index) n=\(count) release_p50_ms=\(sorted[(count-1)/2]) release_p95_ms=\(sorted[p95]) total_p95_ms=\(total[index].sorted()[p95])")
            }
            print("early_hits=\(hits) mismatches=\(mismatches)")
            if hits != (correction ? 0 : count) { mismatches += 1 }
        }
        if mismatches > 0 { exit(1) }
    }
}
