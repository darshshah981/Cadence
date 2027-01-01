import Foundation
import Testing
@testable import Cadence

struct SpokenNoiseReductionTests {
    /// A repeatable two-tone burst with a quiet gap and an optional
    /// steady hum. The final burst ends on a partial analysis window.
    private func signal(hum: Float, speech: Bool = true) -> [Float] {
        (0..<32_243).map { index -> Float in
            let phase = 2 * Float.pi * Float(index) / 16_000
            let background = hum * sin(290 * phase)
            guard speech, index % 8_000 < 4_500 else { return background }
            let burst: Float = 0.08 * sin(800 * phase) + 0.025 * sin(1_260 * phase)
            return background + burst
        }
    }

    @Test
    func bypassesShortLongCleanFlatAndInvalidAudio() {
        #expect(SpokenNoiseReduction.reduced([]) == nil)
        #expect(SpokenNoiseReduction.reduced([Float](repeating: 0, count: 24_000)) == nil)
        #expect(SpokenNoiseReduction.reduced([Float](repeating: 0.01, count: 480_001)) == nil)
        #expect(SpokenNoiseReduction.reduced(signal(hum: 0)) == nil)
        #expect(SpokenNoiseReduction.reduced(signal(hum: 0.0001)) == nil)
        #expect(SpokenNoiseReduction.reduced(signal(hum: 0.018, speech: false)) == nil)
        var interrupted = signal(hum: 0.018)
        for index in 5_000..<5_800 { interrupted[index] = 0 }
        #expect(SpokenNoiseReduction.reduced(interrupted) == nil)
        var invalid = signal(hum: 0.018)
        invalid[800] = .nan
        #expect(SpokenNoiseReduction.reduced(invalid) == nil)
        invalid[800] = 1.01
        #expect(SpokenNoiseReduction.reduced(invalid) == nil)
    }

    @Test
    func reducesSteadyHumAndRetainsFirstAndLastBurstsWithoutChangingLength() throws {
        let source = signal(hum: 0.018)
        let output = try #require(SpokenNoiseReduction.reduced(source))
        try #require(output.count == source.count)
        #expect(output.allSatisfy { $0.isFinite && abs($0) <= 0.98 })
        func energy(_ samples: [Float], _ range: Range<Int>) -> Float {
            samples[range].reduce(Float.zero) { $0 + $1 * $1 }
        }
        let pause = 6_500..<7_500
        #expect(energy(output, pause) < 0.65 * energy(source, pause))
        let first = 0..<200
        let last = (source.count - 200)..<source.count
        #expect(energy(output, first) > 0.55 * energy(source, first))
        #expect(energy(output, last) > 0.55 * energy(source, last))
        #expect(SpokenNoiseReduction.reduced(source) == output)
    }
}
