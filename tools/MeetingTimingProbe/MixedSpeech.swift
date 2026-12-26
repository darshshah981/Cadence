import Foundation
@testable import Cadence

/// Test material comes only from the pinned public package fixtures described
/// in mixed.py. Never export a transcript, play the mix or assign a speaker.
@main
struct MixedSpeech {
    enum Failure: Error { case setup, source, unsafeAttribution, inconsistentBounds }
    struct Anchor: Decodable {
        let token: String
        let start: Int
        let end: Int
    }
    struct Observation: Encodable {
        let slot: Int
        let matches: Int
        let start: Int
        let end: Int
        var displayedStart: Int?
        var displayedEnd: Int?
        var firstFrame: Int?
        var endFrame: Int?
        var coversSource = false
    }
    struct Run: Encodable {
        let route: String
        let frameCount: Int
        let windowCount: Int
        let finalizationMilliseconds: Int
        let observations: [Observation]
    }

    @MainActor static func main() async {
        do {
            let root = URL(fileURLWithPath: FileManager.default.currentDirectoryPath).resolvingSymlinksInPath()
            let parent = URL(fileURLWithPath: "/private/tmp", isDirectory: true).resolvingSymlinksInPath()
            guard root.deletingLastPathComponent().path == parent.path,
                  root.lastPathComponent.hasPrefix("cadence-mixed-"), CommandLine.arguments.count == 1 else {
                throw Failure.setup
            }
            var runs: [Run] = []
            for route in ["spaced", "overlap", "noise"] {
                runs.append(try await measure(root: root, route: route))
            }
            try JSONEncoder().encode(runs).write(to: root.appendingPathComponent("measured.json"), options: .withoutOverwriting)
        } catch {
            print("Failed mixed timing check", (error as? Failure).map(String.init(describing:)) ?? "platform")
            exit(1)
        }
    }

    @MainActor
    static func measure(root: URL, route: String) async throws -> Run {
        let anchors = try JSONDecoder().decode([Anchor].self, from: Data(contentsOf: root.appendingPathComponent(route + ".json")))
        let data = try Data(contentsOf: root.appendingPathComponent(route + ".pcm"), options: .mappedIfSafe)
        let pcm = data.withUnsafeBytes { $0.bindMemory(to: Int16.self).map { Float($0) / 32768 } }
        guard (480_000...1_920_000).contains(pcm.count),
              anchors.count == 7, anchors.allSatisfy({ 0 <= $0.start && $0.start < $0.end && $0.end <= pcm.count }) else {
            throw Failure.setup
        }
        let store = try MeetingAudioStore(directoryURL: root.appendingPathComponent("audio"))
        let id = UUID()
        let recorder = try store.makeRecorder(noteID: id, recordingID: UUID(), source: .systemAudio)
        for first in stride(from: 0, to: pcm.count, by: 16_000) {
            let chunk = Array(pcm[first..<min(first + 16_000, pcm.count)])
            try await recorder.append(.init(samples: chunk, frameCount: chunk.count, sampleRate: 16_000), level: 0.4)
        }
        let recording = await recorder.finish(fallbackMetrics: nil)
        let service = MeetingFinalTranscriptionService(audioStore: store, makeEngine: {
            WhisperKitTranscriptionEngine(startup: .savedMeeting, modelStoreOverride: root.appendingPathComponent("cache"))
        })
        let start = DispatchTime.now().uptimeNanoseconds
        let segments = try await service.transcribe(recording: recording,
            configuration: AppModel.meetingCaptureTranscriptionConfiguration(from: .init()))
        let elapsed = Int((DispatchTime.now().uptimeNanoseconds - start) / 1_000_000)
        guard segments.count == 1, let segment = segments.first else { throw Failure.source }
        let note = MeetingNote(id: id, transcriptSegments: segments, audioRecordings: [recording])
        let loaded = try JSONDecoder().decode(MeetingNote.self, from: JSONEncoder().encode(note))
        guard let source = MeetingFollowUpSource(note: loaded, segmentID: segment.id),
              source.speakerName == nil, source.attribution == "speaker unconfirmed" else {
            throw Failure.unsafeAttribution
        }
        let stamp = try NSRegularExpression(pattern: #"(?:audio window|block) (\d+):(\d+)–(\d+):(\d+)"#)
        let observations = try anchors.enumerated().map { index, anchor -> Observation in
            let matches = source.passages.indices.filter {
                source.passages[$0].lowercased().split(whereSeparator: { !$0.isLetter }).contains(Substring(anchor.token))
            }
            var row = Observation(slot: index, matches: matches.count, start: anchor.start, end: anchor.end)
            guard matches.count == 1, let i = matches.first else { return row }
            guard let draft = source.draft(at: i, in: loaded),
                  let excerpt = source.excerpt(at: i, in: loaded),
                  let match = stamp.firstMatch(in: draft, range: NSRange(draft.startIndex..., in: draft)) else {
                throw Failure.source
            }
            let parts = try (1...4).map { index -> Int in
                guard let number = Int((draft as NSString).substring(with: match.range(at: index))) else { throw Failure.source }
                return number
            }
            let lo = parts[0] * 60 + parts[1], hi = parts[2] * 60 + parts[3]
            let (_, span) = try excerpt.open(in: store, note: loaded)
            let start = Int(span.lowerBound), end = Int(span.upperBound)
            guard lo >= 0, lo * 16_000 <= start, start < end, end <= hi * 16_000,
                  end <= pcm.count else { throw Failure.inconsistentBounds }
            row.displayedStart = lo
            row.displayedEnd = hi
            row.firstFrame = start
            row.endFrame = end
            row.coversSource = start <= anchor.start && end >= anchor.end
            return row
        }
        print(route, "anchors", observations.count, "covered", observations.filter(\.coversSource).count)
        return .init(route: route, frameCount: pcm.count, windowCount: segment.audioWindows?.count ?? 0,
                     finalizationMilliseconds: elapsed, observations: observations)
    }
}
