import Foundation
@testable import Cadence

// Run the active-dictation route with generated speech in a network-denied home.
@main
private enum FirstUse {
    enum Failure: Error { case fixture, incomplete, mismatch, stale }
    static func main() async {
        setbuf(stdout, nil)
        do { try await run() }
        catch let error as Failure { print("first_use_failure=\(error)"); exit(1) }
        catch { print("first_use_failure=\(String(describing: type(of: error)))"); exit(1) }
    }

    static func run() async throws {
        let folder = URL(fileURLWithPath: FileManager.default.currentDirectoryPath)
        let model = CommandLine.arguments.last == "large" ? WhisperModelOption.largeV3 : .baseEnglish
        let engine = WhisperKitTranscriptionEngine(isDictationEngine: true,
            modelStoreOverride: folder.appendingPathComponent("cache"))
        let settings = TranscriptionConfiguration(model: model, decodingMode: .beamSearch)
        try await engine.updateConfiguration(settings)
        let data = try Data(contentsOf: folder.appendingPathComponent("ordinary.pcm"))
        guard (3 * 32_000 ... 10 * 32_000).contains(data.count), data.count.isMultiple(of: 2),
              !(await engine.isPrepared()) else { throw Failure.fixture }
        let audio = data.withUnsafeBytes { $0.bindMemory(to: Int16.self).map { Float($0) / 32768 } }
        let metrics = AudioCaptureSessionMetrics(duration: Double(audio.count) / 16000, frameCount: audio.count,
            sampleRate: 16000, speechDetected: true, speechFrameCount: audio.count, peakLevel: 0.5)
        let expectation = "please move the design review to thursday afternoon and send the updated notes"
        let start = DispatchTime.now().uptimeNanoseconds
        func elapsed(_ from: UInt64) -> Int { Int((DispatchTime.now().uptimeNanoseconds - from) / 1000000) }
        let warming = Task { try await engine.prepare() }
        try await Task.sleep(for: .milliseconds(90))
        for pass in 1...5 {
            // Issue a third request while the optimized model is loading.
            // Hold the fourth open across its arrival. An early replacement
            // or a failed background load must not pass this check.
            if pass == 3 { try await Task.sleep(for: .milliseconds(2200)) }
            try await engine.startSession()
            await engine.appendAudio(.init(samples: audio, frameCount: audio.count, sampleRate: 16000))
            if pass == 4 {
                let limit = ContinuousClock.now.advanced(by: .seconds(480))
                while !(await engine.hasDeferredAcceleration) {
                    guard ContinuousClock.now < limit else { throw Failure.incomplete }
                    try await Task.sleep(for: .milliseconds(100))
                }
                print("deferred_while_recording=true")
            }
            let beforeStop = DispatchTime.now().uptimeNanoseconds
            let result = try await engine.finishSession(metrics: metrics)
            let words = result.cleanedText.lowercased().split { !$0.isLetter }.joined(separator: " ")
            print("model=\(model.shortLabel) pass=\(pass) release_to_text_ms=\(elapsed(beforeStop)) " +
                  "total_ms=\(elapsed(start)) exact_words=\(words == expectation)")
            guard words == expectation else { throw Failure.mismatch }
            try await warming.value
            guard await engine.isPrepared() else { throw Failure.incomplete }
            if pass == 4, await engine.hasDeferredAcceleration { throw Failure.stale }
        }
        try await engine.startSession()
        await engine.appendAudio(.init(samples: audio, frameCount: audio.count, sampleRate: 16000))
        await engine.cancelSession()
        do { _ = try await engine.finishSession(metrics: metrics); throw Failure.stale }
        catch WhisperEngineError.emptyAudio {}
        print("cancelled_recording_rejected=true")
    }
}
