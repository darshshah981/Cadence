// Opt-in speaker probe. Only synthesized tones enter this player's mixer.
// No input node, system mix, user recording, or global volume setting is used.
import AVFoundation
import Foundation
@testable import Cadence

private final class RenderedTones: @unchecked Sendable {
    private let lock = NSLock()
    private var rate = 0.0
    private var samples: [Float] = []

    func capture(_ buffer: AVAudioPCMBuffer) {
        guard let channel = buffer.floatChannelData?.pointee else { return }
        lock.withLock {
            guard samples.count < 384_000 else { return }
            rate = buffer.format.sampleRate
            for index in 0..<Int(buffer.frameLength) {
                samples.append(channel[index * buffer.stride])
            }
        }
    }

    func inspect(_ expected: Int, minimumSeconds: Double) throws {
        let (rate, samples) = lock.withLock { (rate, samples) }
        guard rate >= 16_000, !samples.isEmpty else { throw Playback.Failure.noOutput }
        // Score non-silent 20 ms windows. Each frequency is an exact number
        // of periods per window. A leaked adjacent passage changes the winner.
        let width = Int(rate / 50)
        let frequencies = [1_900, 450, 650, 2_500]
        var signal = 0, wrong = 0
        for offset in stride(from: 0, through: samples.count - width, by: width) {
            let energy = samples[offset..<(offset + width)].reduce(0.0) { $0 + Double($1 * $1) }
            guard energy > Double(width) * 0.000001 else { continue }
            var maximum = 0.0, winner = 0
            for frequency in frequencies {
                let step = 2 * Double.pi * Double(frequency) / rate
                var real = 0.0, imaginary = 0.0
                for index in 0..<width {
                    let sample = Double(samples[offset + index])
                    real += sample * cos(step * Double(index))
                    imaginary += sample * sin(step * Double(index))
                }
                let level = real * real + imaginary * imaginary
                if level > maximum { maximum = level; winner = frequency }
            }
            signal += 1
            if winner != expected { wrong += 1 }
        }
        print("mixer_hz=\(expected) rendered_ms=\(signal * 20) wrong_frequency_windows=\(wrong)")
        guard Double(signal) / 50 >= minimumSeconds, signal <= (expected == 450 ? 51 : 30), wrong == 0 else {
            throw Playback.Failure.outsideCitation
        }
    }
}

@main
private struct Playback {
    enum Failure: Error { case usage, source, noOutput, outsideCitation, deadline, ownership, access }
    @MainActor static func main() async {
        do {
            guard CommandLine.arguments.dropFirst() == ["--play-synthetic-tones"] else { throw Failure.usage }
            try await run()
            print("playback=passed")
        } catch {
            print("playback=failed type=\(String(describing: type(of: error)))")
            if let fault = error as? Failure { print("failure=\(fault)") }
            exit(1)
        }
    }

    @MainActor private static func run() async throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("cadence-tone-\(UUID())")
        let store = try MeetingAudioStore(directoryURL: folder)
        defer { try? FileManager.default.removeItem(at: folder) }
        let noteID = UUID()
        let recorder = try store.makeRecorder(noteID: noteID, recordingID: UUID(), source: .systemAudio)
        for frequency in [1_900, 450, 650, 2_500] {
            let samples = (0..<16_000).map { i -> Float in
                let ramp = min(1, Double(min(i, 15_999 - i)) / 160)
                return Float(0.015 * ramp * sin(2 * Double.pi * Double(frequency) * Double(i) / 16_000))
            }
            try await recorder.append(.init(samples: samples, frameCount: samples.count, sampleRate: 16_000), level: 0.01)
        }
        let recording = await recorder.finish(fallbackMetrics: nil)
        let url = store.fileURL(for: recording)
        let words = ["Before.", "First.", "Second.", "After."]
        var segment = TranscriptSegment(text: words.joined(separator: " "), startTime: 0, endTime: 4,
                                        origin: .final, recordingID: recording.id)
        segment.audioWindows = TranscriptAudioWindow.index(
            chunks: words.enumerated().map { ($0.element, Double($0.offset)) }, cleaned: segment.text,
            leadingFrames: 0, processedFrames: 64_000, sampleRate: 16_000
        )
        let note = MeetingNote(id: noteID, transcriptSegments: [segment], audioRecordings: [recording])
        guard let source = MeetingFollowUpSource(note: note, segmentID: segment.id),
              source.excerpt(at: 1, in: note)?.range == 1...2,
              source.excerpt(at: 2, in: note)?.range == 2...3 else { throw Failure.source }
        let player = MeetingExcerptPlayer(store: store, arbiter: VoiceSessionArbiter())
        defer { player.stop() }
        let owner = UUID()
        weak var observed: AVAudioEngine?
        var renders = [RenderedTones]()
        player.observePlaybackEngine = { engine in
            let tap = RenderedTones()
            renders.append(tap)
            observed = engine
            engine.mainMixerNode.installTap(onBus: 0, bufferSize: 512, format: nil) { buffer, _ in
                tap.capture(buffer)
            }
        }
        @MainActor func waitForEnd() async throws {
            let end = ContinuousClock.now + .seconds(3)
            while player.owner != nil, ContinuousClock.now < end {
                try await Task.sleep(for: .milliseconds(20))
            }
            guard player.owner == nil else { throw Failure.deadline }
        }
        @MainActor func seek(_ seconds: Double, _ index: Int, _ id: UUID) throws {
            try player.seek(to: seconds, source: source, index: index, note: note, owner: owner, playbackID: id)
        }
        try player.play(source, index: 1, note: note, owner: owner)
        let first = player.playbackID
        try await Task.sleep(for: .milliseconds(180))
        guard player.position > 0, player.position < 1 else { throw Failure.noOutput }
        try seek(-3, 1, first)
        try await waitForEnd()
        guard renders.count == 2 else { throw Failure.noOutput }
        try renders[1].inspect(450, minimumSeconds: 0.79)
        try player.play(source, index: 1, note: note, owner: owner)
        let retired = player.playbackID
        try await Task.sleep(for: .milliseconds(80))
        try player.play(source, index: 2, note: note, owner: owner)
        let current = player.playbackID
        try seek(4, 1, retired)
        guard player.owner == owner, player.playbackID == current else { throw Failure.ownership }
        try seek(0.45, 2, current)
        try await waitForEnd()
        guard renders.count == 5 else { throw Failure.noOutput }
        try renders[4].inspect(650, minimumSeconds: 0.35)
        try player.play(source, index: 2, note: note, owner: owner)
        try seek(9, 2, player.playbackID)
        guard player.owner == nil else { throw Failure.ownership }
        try player.play(source, index: 1, note: note, owner: owner)
        player.stop(owner: owner)
        guard player.owner == nil else { throw Failure.ownership }
        print("negative_seek=clamped positive_seek=bounded end_seek=stopped replacement=preserved explicit_stop=passed")
        try player.play(source, index: 1, note: note, owner: owner)
        guard let engine = observed else { throw Failure.noOutput }
        NotificationCenter.default.post(name: .AVAudioEngineConfigurationChange, object: engine)
        try await waitForEnd()
        guard player.interruption?.reason == .output else { throw Failure.ownership }
        try player.play(source, index: 2, note: note, owner: owner)
        NotificationCenter.default.post(name: .AVAudioEngineConfigurationChange, object: engine)
        try await Task.sleep(for: .milliseconds(90))
        guard player.owner == owner && player.interruption == nil else { throw Failure.ownership }
        let files = FileManager.default
        try files.setAttributes([.posixPermissions: 0o000], ofItemAtPath: url.path)
        try await waitForEnd()
        guard player.interruption?.reason == .source, !files.isReadableFile(atPath: url.path) else { throw Failure.access }
        for restore in [false, true] {
            if restore {
                try files.setAttributes([.posixPermissions: 0o600], ofItemAtPath: url.path)
                try files.removeItem(at: url)
            }
            do {
                try player.play(source, index: 1, note: note, owner: owner)
                throw Failure.access
            } catch is MeetingAudioStoreError {}
        }
        print("output_change_notification=simulated retired_notification=ignored read_revoked=stopped deleted_clip=refused")
    }
}
