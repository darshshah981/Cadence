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

    @Test
    func briefRepliesRecoverQuietStartsWithoutOpeningTheFilterDuringPauses() throws {
        // The first 20 ms of each weak burst overlap a steady tone at the
        // same frequency. Total energy alone would count the hum as speech.
        func tone(_ i: Int, _ hz: Float) -> Float {
            sin(2 * Float.pi * Float(i) / 16_000 * hz)
        }
        let samples = (0..<64_001).map { i -> Float in
            let steady = 0.018 * tone(i, 290) + 0.008 * tone(i, 1_260)
            if i < 600 || (21_600..<22_200).contains(i) { return steady + 0.02 * tone(i, 1_260) }
            if i > 6_000 && i % 8_000 < 4_500 { return steady + 0.08 * tone(i, 800) + 0.025 * tone(i, 1_260) }
            return steady
        }
        // Measure the speech-band component independently of the lower tone.
        func amplitude(_ input: [Float], _ range: Range<Int>) -> Float {
            var real: Float = 0
            var imaginary: Float = 0
            for i in range {
                let phase = Float(i) * 2 * Float.pi * 1_260 / 16_000
                real += input[i] * cos(phase)
                imaginary += input[i] * sin(phase)
            }
            return sqrt(real * real + imaginary * imaginary)
        }
        let short = try #require(SpokenNoiseReduction.reduced(Array(samples.dropLast())))
        let long = try #require(SpokenNoiseReduction.reduced(samples))
        try #require(short.count == 64_000 && long.count == samples.count)
        for burst in [0..<320, 21_600..<21_920] {
            #expect(amplitude(short, burst) > 0.75 * amplitude(samples, burst))
            #expect(amplitude(long, burst) > 0.6 * amplitude(samples, burst))
        }
        let pause = 1_900..<3_800
        for output in [short, long] {
            #expect(amplitude(output, pause) < 0.6 * amplitude(samples, pause))
        }
    }

    @Test
    func onlyClearEarlySpeechGetsDecoderContextWithoutLosingAnySamples() {
        func burst(_ count: Int, start: Int, level: Float = 0.12) -> [Float] {
            (0..<count).map { frame in
                guard frame >= start, frame < start + 9_600 else { return 0 }
                return level * sin(2 * Float.pi * Float(frame) * 380 / 16_000)
            }
        }
        for count in [16_001, 24_000, 32_000] {
            let input = burst(count, start: 16 * 160)
            let prepared = SpokenNoiseReduction.decoderInput(input)
            #expect(prepared.count == input.count + 5_120)
            #expect(prepared.prefix(5_120).allSatisfy { $0 == 0 })
            #expect(prepared.dropFirst(5_120).elementsEqual(input))
        }
        for input in [
            [], burst(16_000, start: 0), burst(32_001, start: 0),
            burst(20_000, start: 17 * 160), burst(20_000, start: 0, level: 0.001),
            [Float](repeating: 0, count: 22_000), [Float](repeating: 0.02, count: 22_000)
        ] {
            #expect(SpokenNoiseReduction.decoderInput(input) == input)
        }
        var malformed = burst(20_000, start: 0)
        malformed[32] = .nan
        let unchanged = SpokenNoiseReduction.decoderInput(malformed)
        #expect(unchanged.count == malformed.count && unchanged[32].isNaN)
    }

    @Test(arguments: [false, true])
    func onePredictionAdaptsOnlyNormalizedBaseSpeech(early: Bool) async throws {
        actor Predictions {
            private(set) var count = 0
            func record() { count += 1 }
        }
        let audio = early ? Array(signal(hum: 0).prefix(22_000)) : signal(hum: 0.018)
        typealias Startup = WhisperKitTranscriptionEngine.Startup
        let cases: [(startup: Startup, compose: Bool, model: WhisperModelOption, normalize: Bool, filter: Bool)] = [
            (.dictation, false, .baseEnglish, true, true),
            (.standard, true, .baseEnglish, true, true),
            (.dictation, false, .baseEnglish, false, false),
            (.dictation, false, .smallEnglish, true, false),
            (.liveMeeting, false, .baseEnglish, true, false),
            (.savedMeeting, false, .baseEnglish, true, false)
        ]
        for item in cases {
            let settings = TranscriptionConfiguration(
                model: item.model, trimSilence: false, normalizeAudio: item.normalize, livePreviewEnabled: false
            )
            let prepared = TranscriptionAudioPreprocessor.preprocess(audio, configuration: settings)
            let expected: [Float]
            if item.filter && early {
                expected = [Float](repeating: 0, count: 5_120) + prepared
            } else if item.filter {
                expected = try #require(SpokenNoiseReduction.reduced(prepared))
                #expect(expected != prepared)
            } else {
                expected = prepared
            }
            let predictions = Predictions()
            let engine = WhisperKitTranscriptionEngine(isComposeEngine: item.compose, startup: item.startup) { samples in
                await predictions.record()
                return samples == expected ? "Right input" : "Unexpected input"
            }
            try await engine.updateConfiguration(settings)
            try await engine.startSession()
            await engine.appendAudio(.init(samples: audio, frameCount: audio.count, sampleRate: 16_000))
            let result = try await engine.finishSession(metrics: .init(
                duration: Double(audio.count) / 16_000, frameCount: audio.count, sampleRate: 16_000,
                speechDetected: true, speechFrameCount: audio.count, peakLevel: 0.7
            ))
            #expect(result.cleanedText == "Right input")
            #expect(await predictions.count == 1)
        }
    }
}
