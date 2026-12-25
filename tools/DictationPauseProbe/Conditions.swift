import Foundation
@testable import Cadence

/// Feed identical 16 kHz samples to late-only and pause-enabled recognition.
/// Measure the actual final result even when the engine declines reuse.
@main
struct PauseConditions {
    private struct Trial {
        let text: String
        let reused: Bool
        let release: Double
        let total: Double
    }

    static func main() async {
        do { try await run() }
        catch { print("conditions_error=\(type(of: error))"); exit(2) }
    }

    private static func run() async throws {
        guard CommandLine.arguments.count == 4,
              let rounds = Int(CommandLine.arguments[2]), (2...100).contains(rounds),
              !TranscriptionConfiguration().livePreviewEnabled else { exit(2) }
        let root = URL(fileURLWithPath: CommandLine.arguments[1])
        func load(_ name: String) throws -> [Float] {
            let bytes = try Data(contentsOf: root.appendingPathComponent(name + ".pcm"))
            guard !bytes.isEmpty, bytes.count.isMultiple(of: 2), bytes.count <= 16_000 * 2 * 12 else { exit(2) }
            return bytes.withUnsafeBytes { $0.bindMemory(to: Int16.self).map { Float($0) / 32768 } }
        }
        func noise(_ samples: [Float], seed: UInt64) -> [Float] {
            var state = seed
            return samples.map { sample in
                state = state &* 6364136223846793005 &+ 1442695040888963407
                let amplitude = Float(state >> 40) / 8_388_608 - 1
                return min(1, max(-1, sample + 0.008 * amplitude))
            }
        }
        let prefix = try load("start") + [Float](repeating: 0, count: 8_000)
        let correction = try load("end")
        let quiet = [Float](repeating: 0, count: 1_600)
        let long = [Float](repeating: 0, count: 64_000)
        let engine = WhisperKitTranscriptionEngine()
        try await engine.prepare()
        let clock = ContinuousClock()
        func ms(_ start: ContinuousClock.Instant, _ end: ContinuousClock.Instant) -> Double {
            let t = start.duration(to: end).components
            return Double(t.seconds) * 1_000 + Double(t.attoseconds) / 1e15
        }
        func trial(_ first: [Float], _ last: [Float], early: Bool) async throws -> Trial {
            try await engine.updateConfiguration(.init(livePreviewEnabled: early))
            try await engine.startSession()
            let start = clock.now
            await engine.appendAudio(.init(samples: first, frameCount: first.count, sampleRate: 16_000))
            if early { _ = await engine.previewTranscript() }
            await engine.appendAudio(.init(samples: last, frameCount: last.count, sampleRate: 16_000))
            let frames = first.count + last.count
            let release = clock.now
            let final = try await engine.finishSession(metrics: .init(
                duration: Double(frames) / 16_000, frameCount: frames, sampleRate: 16_000,
                speechDetected: true, speechFrameCount: first.count - 8_000, peakLevel: 0.5
            ))
            let end = clock.now
            return Trial(text: final.cleanedText, reused: final.reusedPreview,
                         release: ms(release, end), total: ms(start, end))
        }
        func median(_ samples: [Double]) -> String {
            let sorted = samples.sorted()
            let value = (sorted[(sorted.count - 1) / 2] + sorted[sorted.count / 2]) / 2
            return String(format: "%.2f", value)
        }
        let conditions: [(String, [Float], [Float], Bool)] = [
            ("quiet", prefix, quiet, false),
            ("noise", noise(prefix, seed: 17), noise(quiet, seed: 19), false),
            ("longPause", prefix, long, false),
            ("correction", prefix, correction, true),
            ("delayedCorrection", prefix, long + correction, true),
            ("noisyCorrection", noise(prefix, seed: 23), noise(correction, seed: 29), true)
        ]
        var failures = 0
        for (name, first, last, changed) in conditions {
            var results = [[Trial](), [Trial]()]
            var disagreement = 0, wrong = 0, unsafeReuse = 0
            for round in 0...rounds {
                var current = [Int: Trial]()
                for index in [round % 2, 1 - round % 2] {
                    let r = try await trial(first, last, early: index == 1)
                    current[index] = r
                    if round > 0 { results[index].append(r) }
                    if r.reused && (index == 0 || changed) { unsafeReuse += 1 }
                    let words = r.text.lowercased().split { !$0.isLetter }.map(String.init)
                    let expected = ["please", "schedule", "the", "project", "review", "for", "thursday"]
                        + (changed ? ["actually", "friday", "after", "the", "budget", "meeting"] : [])
                    if words != expected { wrong += 1 }
                }
                guard let off = current[0], let on = current[1] else { exit(2) }
                if !off.text.utf8.elementsEqual(on.text.utf8) { disagreement += 1 }
                if round == 0 { print("warmup=\(name) off=\(off.text) on=\(on.text)") }
            }
            let hits = results[1].filter(\.reused).count
            print("condition=\(name) pairs=\(rounds) reused=\(hits)"
                  + " release_off_ms=\(median(results[0].map(\.release))) release_on_ms=\(median(results[1].map(\.release)))"
                  + " total_off_ms=\(median(results[0].map(\.total))) total_on_ms=\(median(results[1].map(\.total)))"
                  + " mismatched_pairs=\(disagreement) wrong_transcripts=\(wrong) unsafe_reuse=\(unsafeReuse)")
            failures += disagreement + wrong + unsafeReuse
        }
        guard failures == 0 else { exit(1) }
    }
}
