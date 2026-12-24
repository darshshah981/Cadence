import Foundation
@testable import Cadence

/// Synthetic-only evaluation of the real saved-recording and local decoder path.
@main
struct MeetingTimingProbe {
    enum Failure: Error { case setup, source, coverage }
    struct Anchor {
        let token: String
        let start: Double
        let end: Double
    }

    static func main() async {
        do { try await run() }
        catch {
            print("status=failed category=\(error is Failure ? String(describing: error) : String(describing: type(of: error)))")
            exit(1)
        }
    }

    @MainActor
    private static func run() async throws {
        guard CommandLine.arguments.count == 2 else { throw Failure.setup }
        let dir = URL(fileURLWithPath: CommandLine.arguments[1])
        let store = try MeetingAudioStore(directoryURL: dir)
        let noteID = UUID()
        let id = UUID()
        let recorder = try store.makeRecorder(noteID: noteID, recordingID: id, source: .systemAudio)
        let rate = 16_000
        let tokens = ["orchard", "budget", "museum", "river", "garden", "library", "bridge", "winter"]
        var anchors: [Anchor] = []
        var frames = 0
        for (index, token) in tokens.enumerated() {
            let start = (4 + index * 9) * rate
            guard start > frames else { throw Failure.setup }
            let silence = [Float](repeating: 0, count: start - frames)
            try await recorder.append(.init(samples: silence, frameCount: silence.count, sampleRate: Double(rate)), level: 0)
            let data = try Data(contentsOf: dir.appendingPathComponent("\(index).pcm"))
            let audio = data.withUnsafeBytes { $0.bindMemory(to: Int16.self).map { Float($0) / 32768 } }
            guard let first = audio.firstIndex(where: { abs($0) > 0.01 }),
                  let last = audio.lastIndex(where: { abs($0) > 0.01 }) else { throw Failure.setup }
            anchors.append(Anchor(token: token, start: Double(start + first) / Double(rate),
                                  end: Double(start + last + 1) / Double(rate)))
            try await recorder.append(.init(samples: audio, frameCount: audio.count, sampleRate: Double(rate)), level: 0.5)
            frames = start + audio.count
        }
        let recording = await recorder.finish(fallbackMetrics: nil)
        let service = MeetingFinalTranscriptionService(audioStore: store)
        let start = Date()
        let segments = try await service.transcribe(
            recording: recording, configuration: AppModel.meetingCaptureTranscriptionConfiguration(from: .init())
        )
        let elapsed = Date().timeIntervalSince(start)
        guard segments.count == 1, let segment = segments.first else { throw Failure.source }
        let note = MeetingNote(id: noteID, transcriptSegments: segments, audioRecordings: [recording])
        let loaded = try JSONDecoder().decode(MeetingNote.self, from: JSONEncoder().encode(note))
        guard let source = MeetingFollowUpSource(note: loaded, segmentID: segment.id) else { throw Failure.source }
        let time = try NSRegularExpression(pattern: #"audio window (\d+):(\d+)–(\d+):(\d+)"#)
        var widths = [Int]()
        for (index, anchor) in anchors.enumerated() {
            let matches = source.passages.indices.filter { source.passages[$0].localizedCaseInsensitiveContains(anchor.token) }
            guard matches.count == 1, let passage = matches.first,
                  let draft = source.draft(at: passage, in: loaded),
                  let excerpt = source.excerpt(at: passage, in: loaded),
                  let match = time.firstMatch(in: draft, range: NSRange(draft.startIndex..., in: draft)) else {
                print("anchor=\(index) matches=\(matches.count) window=unavailable")
                continue
            }
            let parts = (1...4).map { Int((draft as NSString).substring(with: match.range(at: $0)))! }
            let lo = parts[0] * 60 + parts[1], hi = parts[2] * 60 + parts[3]
            let (_, frames) = try excerpt.open(in: store, note: loaded)
            let covered = Double(lo) <= anchor.start && Double(hi) >= anchor.end
                && Double(frames.lowerBound) / Double(rate) <= anchor.start
                && Double(frames.upperBound) / Double(rate) >= anchor.end
            print("anchor=\(index) expected=\(Int(anchor.start))-\(Int(ceil(anchor.end))) cited=\(lo)-\(hi) covered=\(covered)")
            if covered { widths.append(hi - lo) }
        }
        let median = widths.isEmpty ? 0 : widths.sorted()[widths.count / 2]
        print("anchors=\(anchors.count) covered=\(widths.count) windows=\(segment.audioWindows?.count ?? 0) duration_s=\(Int(ceil(recording.duration))) median_window_s=\(median) replay_ms=\(Int(elapsed * 1000))")
        guard widths.count == anchors.count, Double(median) < recording.duration / 2 else { throw Failure.coverage }
        print("status=passed")
    }
}
