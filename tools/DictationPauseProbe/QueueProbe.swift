import Foundation
@testable import Cadence

private final class Burst: AudioCaptureServing {
    let chunks: [AudioChunk]
    let expected: [Float]

    init(count: Int) {
        chunks = (0..<count).map { index in
            AudioChunk(samples: Array(repeating: Float(index + 1) / 256, count: 320),
                       frameCount: 320, sampleRate: 16_000)
        }
        expected = chunks.flatMap(\.samples)
    }

    func startCapture(chunkHandler: @escaping @Sendable (AudioChunk, Double) -> Void) throws {
        for chunk in chunks { chunkHandler(chunk, 0.5) }
    }

    func stopCapture() -> AudioCaptureSessionMetrics {
        .init(duration: Double(expected.count) / 16_000, frameCount: expected.count, sampleRate: 16_000,
              speechDetected: true, speechFrameCount: expected.count, peakLevel: 1)
    }
}

@main
private struct QueueProbe {
    @MainActor
    static func measure(_ burst: Burst, previous: Bool) async throws -> Double {
        let expected = burst.expected
        let engine = WhisperKitTranscriptionEngine { samples in
            precondition(samples == expected)
            return "Complete"
        }
        try await engine.updateConfiguration(.init(trimSilence: false, normalizeAudio: false))
        try await engine.startSession()
        let start = DispatchTime.now().uptimeNanoseconds
        let complete: Bool
        if previous {
            let stream = OldStream(engine: engine) { _, _ in }
            try stream.start(burst) { _ in preconditionFailure() }
            complete = await stream.close(cancel: false).value
        } else {
            let stream = SpeechAudioStream(engine: engine) { _, _ in }
            try stream.start(burst) { _ in preconditionFailure() }
            complete = await stream.close(cancel: false).value
        }
        let elapsed = DispatchTime.now().uptimeNanoseconds - start
        precondition(complete)
        let result = try await engine.finishSession(metrics: burst.stopCapture())
        precondition(result.cleanedText == "Complete")
        return Double(elapsed) / 1000
    }

    static func summary(_ values: [Double]) -> String {
        let sorted = values.sorted()
        return String(format: "median %.1f µs, p95 %.1f µs", (sorted[49] + sorted[50]) / 2, sorted[94])
    }

    static func main() async throws {
        for count in [1, 32, 192] {
            let burst = Burst(count: count)
            var old = [Double](), new = [Double]()
            for i in 0...100 {
                let previous = i.isMultiple(of: 2)
                let a = try await measure(burst, previous: previous)
                let b = try await measure(burst, previous: !previous)
                if i == 0 { continue }
                old.append(previous ? a : b)
                new.append(previous ? b : a)
            }
            print(count, "buffers, 100 matching pairs", summary(old), "→", summary(new))
        }
    }
}
