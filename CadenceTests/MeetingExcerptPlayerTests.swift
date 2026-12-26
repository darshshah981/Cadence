import AVFoundation
import Foundation
import Testing
@testable import Cadence

@MainActor
struct MeetingExcerptPlayerTests {
    private enum Change: CaseIterable { case revokeRead, remove, replace, rewrite }

    private func withClip(
        _ body: (MeetingExcerptPlayer, MeetingFollowUpSource, MeetingNote, URL, Output) async throws -> Void
    ) async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let store = try MeetingAudioStore(directoryURL: root)
        let noteID = UUID()
        let recorder = try store.makeRecorder(noteID: noteID, recordingID: UUID(), source: .systemAudio)
        let samples = [Float](repeating: 0, count: 64_000)
        try await recorder.append(.init(samples: samples, frameCount: samples.count, sampleRate: 16_000), level: 0)
        let recording = await recorder.finish(fallbackMetrics: nil)
        var segment = TranscriptSegment(text: "First. Second.", startTime: 0, endTime: 4,
                                        origin: .final, recordingID: recording.id)
        segment.audioWindows = TranscriptAudioWindow.index(
            chunks: [("First.", 0), ("Second.", 2)], cleaned: segment.text,
            leadingFrames: 0, processedFrames: samples.count, sampleRate: 16_000
        )
        let note = MeetingNote(id: noteID, transcriptSegments: [segment], audioRecordings: [recording])
        let source = try #require(MeetingFollowUpSource(note: note, segmentID: segment.id))
        let output = Output()
        let player = MeetingExcerptPlayer(store: store, arbiter: VoiceSessionArbiter()) { file, frames, done in
            #expect(file.length == 64_000)
            output.spans.append(frames)
            output.callbacks.append(done)
            return { output.stops += 1 }
        }
        defer { player.stop() }
        try await body(player, source, note, store.fileURL(for: recording), output)
    }

    private final class Output {
        var spans: [Range<Int64>] = []
        var callbacks: [@Sendable () -> Void] = []
        var stops = 0
    }

    @Test
    func seeksStayInsideTheSelectedCitationAndIgnoreRetiredControls() async throws {
        try await withClip { player, source, note, _, output in
            let owner = UUID()
            try player.play(source, index: 1, note: note, owner: owner)
            let initial = player.playbackID
            @MainActor func seek(_ value: Double) throws {
                try player.seek(to: value, source: source, index: 1, note: note, owner: owner, playbackID: initial)
            }
            try seek(-12)
            try seek(1.5)
            try seek(1.99999)
            #expect(output.spans == [32_000..<64_000, 32_000..<64_000, 56_000..<64_000, 63_999..<64_000])
            try seek(2)
            #expect(player.owner == nil && output.stops == 4)
            try player.play(source, index: 0, note: note, owner: owner)
            let current = player.playbackID
            try seek(0.4)
            for done in output.callbacks.dropLast() { done() }
            await Task.yield()
            #expect(current != initial && player.playbackID == current && player.owner == owner)
            #expect(output.spans.last == 0..<32_000 && output.spans.count == 5)
            try player.seek(to: 12, source: source, index: 0, note: note, owner: owner, playbackID: current)
            #expect(player.owner == nil && output.stops == 5)
        }
    }

    @Test
    func sessionSuspensionStopsPlaybackAndRetiredCallbacksStayInert() async throws {
        try await withClip { player, source, note, _, output in
            let owner = UUID()
            try player.play(source, index: 0, note: note, owner: owner)
            let session = player.playbackID
            player.suspend()
            player.suspend()
            #expect(player.owner == nil && output.stops == 1)
            #expect(player.interruption?.owner == owner && player.interruption?.reason == .suspended)
            try player.seek(to: 0.1, source: source, index: 0, note: note, owner: owner, playbackID: session)
            #expect(output.spans.count == 1)
            try player.play(source, index: 1, note: note, owner: owner)
            output.callbacks[0]()
            await Task.yield()
            #expect(player.owner == owner && player.interruption == nil && output.stops == 1)
        }
    }

    @Test
    func fileAccessChangesRetirePlaybackWithoutWaitingForAnotherClick() async throws {
        for change in Change.allCases {
            try await withClip { player, source, note, url, output in
                let owner = UUID()
                try player.play(source, index: 0, note: note, owner: owner)
                let id = player.playbackID
                let fs = FileManager.default
                switch change {
                case .revokeRead:
                    try fs.setAttributes([.posixPermissions: 0o000], ofItemAtPath: url.path)
                    try #require(!fs.isReadableFile(atPath: url.path))
                case .remove:
                    try fs.removeItem(at: url)
                case .replace:
                    try Data(contentsOf: url).write(to: url, options: .atomic)
                case .rewrite:
                    let file = try FileHandle(forWritingTo: url)
                    try file.seekToEnd()
                    try file.write(contentsOf: Data([0, 0]))
                    try file.close()
                }
                let deadline = ContinuousClock.now + .seconds(2)
                while player.owner != nil, ContinuousClock.now < deadline {
                    try await Task.sleep(for: .milliseconds(20))
                }
                #expect(player.owner == nil && output.stops == 1, "Changed source: \(String(describing: change))")
                #expect(player.interruption?.owner == owner && player.interruption?.reason == .source)
                try player.seek(to: 0.5, source: source, index: 0, note: note, owner: owner, playbackID: id)
                #expect(output.spans.count == 1)
                if change == .revokeRead {
                    try fs.setAttributes([.posixPermissions: 0o600], ofItemAtPath: url.path)
                    try player.play(source, index: 1, note: note, owner: owner)
                    output.callbacks[0]()
                    try await Task.sleep(for: .milliseconds(60))
                    #expect(player.owner == owner && player.playbackID != id)
                    player.stop()
                    #expect(output.stops == 2)
                }
            }
        }
    }
}
