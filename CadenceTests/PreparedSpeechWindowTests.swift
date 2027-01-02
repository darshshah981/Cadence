import Foundation
import Testing
@preconcurrency import WhisperKit
@testable import Cadence

struct PreparedSpeechWindowTests {
    private let settings = TranscriptionConfiguration(
        model: .largeV3, decodingMode: .beamSearch,
        livePreviewEnabled: false, prepareLargeSpeechDuringPauses: true
    )

    private func result(_ text: String = "Local result", retries: Double = 0) -> TranscriptionResult {
        var timings = TranscriptionTimings()
        timings.totalDecodingFallbacks = retries
        return TranscriptionResult(text: text, segments: [], language: "en", timings: timings)
    }

    @Test
    func onlyTheSameBytesInTheSameTaskCanConsumeAWindow() async throws {
        let input: [Float] = [0, 0.25, 0.25, 0.75]
        let prepared = try #require(PreparedSpeechWindow(input: input, results: [result()]))
        #expect(PreparedSpeechWindow.take(matching: input) == nil)
        await PreparedSpeechWindow.$available.withValue([prepared]) {
            #expect(PreparedSpeechWindow.take(matching: [-Float.zero, 0.25, 0.25, 0.75]) == nil)
            #expect(PreparedSpeechWindow.take(matching: [0, 0.25, 0.25]) == nil)
            #expect(PreparedSpeechWindow.take(matching: [0, 0.25, 0.25, 0.7501]) == nil)
            let separate = await Task.detached { PreparedSpeechWindow.take(matching: input) }.value
            #expect(separate == nil)
            #expect(!prepared.wasUsed)
            let uses = await withTaskGroup(of: Bool.self, returning: Int.self) { group in
                for _ in 0..<8 {
                    group.addTask { PreparedSpeechWindow.take(matching: input)?.first?.text == "Local result" }
                }
                var count = 0
                for await used in group where used { count += 1 }
                return count
            }
            #expect(uses == 1)
            #expect(prepared.wasUsed)
        }
        #expect(PreparedSpeechWindow.available.isEmpty)
    }

    private actor Turns {
        var predictions = 0

        func decode(_ input: [Float]) -> String {
            predictions += 1
            guard input.count > PreparedSpeechWindow.windowSize else { return "Unfinished" }
            let prefix = Array(input.prefix(PreparedSpeechWindow.windowSize))
            return PreparedSpeechWindow.take(matching: prefix) == nil ? "Full turn" : "With prepared window"
        }
    }

    @Test(arguments: ["dictation", "compose", "cancel", "disable", "newPeak", "noSpeech"])
    func aLongTurnMayReuseOnlyItsOwnUnchangedInput(_ scenario: String) async throws {
        let turns = Turns()
        let source = WhisperKitTranscriptionEngine(startup: .dictation) { await turns.decode($0) }
        try await source.updateConfiguration(settings)
        let engine = scenario == "compose"
            ? WhisperKitTranscriptionEngine(isComposeEngine: true, dictationSource: source)
            : source
        try await engine.updateConfiguration(settings)
        try await engine.startSession()
        let count = 32 * 16_000
        await engine.appendAudio(.init(samples: [Float](repeating: 0.2, count: count), frameCount: count, sampleRate: 16_000))
        let deadline = ContinuousClock.now.advanced(by: .seconds(3))
        while await turns.predictions == 0, ContinuousClock.now < deadline { await Task.yield() }
        try #require(await turns.predictions == 1)
        #expect(await engine.previewTranscript() == nil)
        if scenario == "disable" || scenario == "cancel" {
            if scenario == "cancel" { await engine.cancelSession() }
            var off = settings
            off.speechPauseBehavior = .wait
            try await engine.updateConfiguration(off)
            if scenario == "cancel" {
                try await engine.startSession()
                let same = [Float](repeating: 0.2, count: count)
                await engine.appendAudio(.init(samples: same, frameCount: count, sampleRate: 16_000))
            }
        }
        let extra = scenario == "newPeak" ? 320 : 0
        if extra > 0 {
            await engine.appendAudio(.init(samples: [Float](repeating: 0.95, count: extra), frameCount: extra, sampleRate: 16_000))
        }
        let metrics = AudioCaptureSessionMetrics(
            duration: Double(count + extra) / 16_000, frameCount: count + extra, sampleRate: 16_000,
            speechDetected: scenario != "noSpeech", speechFrameCount: scenario == "noSpeech" ? 0 : count, peakLevel: 0.95
        )
        if scenario == "noSpeech" {
            do {
                _ = try await engine.finishSession(metrics: metrics)
                Issue.record("A prepared window escaped the final speech check")
            } catch WhisperEngineError.emptyAudio {}
            #expect(await turns.predictions == 1)
            return
        }
        let final = try await engine.finishSession(metrics: metrics)
        let eligible = scenario == "dictation" || scenario == "compose"
        #expect(final.cleanedText == (eligible ? "With prepared window" : "Full turn"))
        #expect(!final.reusedPreview)
        #expect(await turns.predictions == 2)
    }

    private actor StalledSection {
        var started = false
        var cancelled = false

        func decode(_ audio: [Float]) async throws -> String {
            guard audio.count <= PreparedSpeechWindow.windowSize else { return "Final recording" }
            started = true
            do {
                try await Task.sleep(for: .seconds(5))
                return "Old level"
            } catch is CancellationError {
                cancelled = true
                throw CancellationError()
            }
        }
    }

    @Test
    func releaseCancelsPendingWorkWhenTheLastSoundChangesEarlierSamples() async throws {
        let work = StalledSection()
        let engine = WhisperKitTranscriptionEngine(startup: .dictation) { try await work.decode($0) }
        try await engine.updateConfiguration(settings)
        try await engine.startSession()
        let count = 32 * 16_000
        await engine.appendAudio(.init(samples: [Float](repeating: 0.2, count: count), frameCount: count, sampleRate: 16_000))
        let deadline = ContinuousClock.now.advanced(by: .seconds(3))
        while await !work.started, ContinuousClock.now < deadline { await Task.yield() }
        try #require(await work.started)
        await engine.appendAudio(.init(samples: [Float](repeating: 0.99, count: 320), frameCount: 320, sampleRate: 16_000))
        let result = try await engine.finishSession(metrics: .init(
            duration: 32.02, frameCount: count + 320, sampleRate: 16_000,
            speechDetected: true, speechFrameCount: count + 320, peakLevel: 0.99
        ))
        #expect(await work.cancelled)
        #expect(result.cleanedText == "Final recording")
    }

    @Test
    func aLaterPeakCanRefreshTheSameSectionWithoutReusingItsOldGain() async throws {
        var schedule = PreparedSpeechWindow.Schedule()
        var audio = [Float](repeating: 0.2, count: 32 * 16_000)
        let initial = schedule.shouldPrepare(audio, normalize: true)
        #expect(initial)
        let planned = try await schedule.plan(in: audio, settings: settings)
        let first = try #require(planned)
        schedule.reserve(first, sampleCount: audio.count)
        schedule.store(try #require(PreparedSpeechWindow(input: first.input, results: [result("old")])), for: first)
        audio += [Float](repeating: 0.3, count: 16_000)
        let tooSoon = schedule.shouldPrepare(audio, normalize: true)
        #expect(!tooSoon)

        for gain: Float in [0.4, 0.6] {
            audio += [Float](repeating: gain, count: 5 * 16_000)
            let needsUpdate = schedule.shouldPrepare(audio, normalize: true)
            #expect(needsUpdate)
            let changed = try await schedule.plan(in: audio, settings: settings)
            let replacement = try #require(changed)
            #expect(replacement.index == first.index)
            #expect(replacement.input != first.input)
            schedule.reserve(replacement, sampleCount: audio.count)
            #expect(schedule.predictions.isEmpty)
            let prepared = try #require(PreparedSpeechWindow(input: replacement.input, results: [result("new")]))
            schedule.store(prepared, for: replacement)
        }
        // Changes to the normalized prefix can trigger at most two refreshes.
        audio += [Float](repeating: 0.9, count: 5 * 16_000)
        let outOfBudget = schedule.shouldPrepare(audio, normalize: true)
        #expect(!outOfBudget)
        let final = TranscriptionAudioPreprocessor.preprocessWithOffset(
            audio, configuration: settings, preserveOpening: true
        )
        let full = Array(final.samples.prefix(first.input.count))
        #expect(first.stillPossible(in: first.input))
        #expect(!first.stillPossible(in: final.samples))
        #expect(!first.stillPossible(in: Array(first.input.dropLast())))
        PreparedSpeechWindow.$available.withValue(schedule.predictions) {
            #expect(PreparedSpeechWindow.take(matching: first.input) == nil)
            #expect(PreparedSpeechWindow.take(matching: full) == nil)
        }
    }

    @Test
    func noRetryForUnchangedGainOrFailedClosedSections() async throws {
        var schedule = PreparedSpeechWindow.Schedule()
        var audio = [Float](repeating: 0.86, count: 32 * 16_000)
        let initial = schedule.shouldPrepare(audio, normalize: true)
        #expect(initial)
        let planned = try await schedule.plan(in: audio, settings: settings)
        let first = try #require(planned)
        schedule.reserve(first, sampleCount: audio.count)
        audio += [Float](repeating: 0.97, count: 6 * 16_000)
        let unchanged = schedule.shouldPrepare(audio, normalize: true)
        #expect(!unchanged)
        let retry = try await schedule.plan(in: audio, settings: settings)
        #expect(retry == nil)
        audio += [Float](repeating: 0.6, count: 24 * 16_000)
        let secondWindow = schedule.shouldPrepare(audio, normalize: true)
        #expect(secondWindow)
        let next = try await schedule.plan(in: audio, settings: settings)
        #expect(next?.index == 1)
    }

    @Test
    func invalidOrUncertainPredictionsCannotSupplyAnyPieceOfARecording() {
        let audio: [Float] = [0.125, 0.75]
        #expect(PreparedSpeechWindow(input: [], results: [result()]) == nil)
        #expect(PreparedSpeechWindow(input: [0, .nan], results: [result()]) == nil)
        #expect(PreparedSpeechWindow(input: audio, results: []) == nil)
        #expect(PreparedSpeechWindow(input: audio, results: [result(" ")]) == nil)
        #expect(PreparedSpeechWindow(input: audio, results: [result(), result("[BLANK_AUDIO]")]) == nil)
        #expect(PreparedSpeechWindow(input: audio, results: [result(retries: 1)]) == nil)
    }

    @Test
    func onlyCompleteWindowsArePreparedAndLaterGainChangesInvalidateThem() async throws {
        var audio = [Float](repeating: 0.2, count: PreparedSpeechWindow.windowSize)
        let incomplete = try await PreparedSpeechWindow.next(in: audio, after: [], settings: settings)
        #expect(incomplete == nil)
        audio += [Float](repeating: 0.2, count: 32_000)
        let first = try await PreparedSpeechWindow.next(in: audio, after: [], settings: settings)
        let chunk = try #require(first)
        #expect(chunk.input.count == PreparedSpeechWindow.windowSize)
        let tail = try await PreparedSpeechWindow.next(in: audio, after: [nil], settings: settings)
        #expect(tail == nil)
        let prepared = try #require(PreparedSpeechWindow(input: chunk.input, results: [result()]))
        audio += [Float](repeating: 0.9, count: 32_000)
        let later = try await PreparedSpeechWindow.next(in: audio, after: [prepared], settings: settings)
        let changed = try #require(later)
        #expect(changed.input.count == chunk.input.count)
        PreparedSpeechWindow.$available.withValue([prepared]) {
            #expect(PreparedSpeechWindow.take(matching: changed.input) == nil)
            #expect(!prepared.wasUsed)
        }
    }
}
