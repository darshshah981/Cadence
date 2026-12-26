import Foundation
import MachO
@testable import Cadence

// Linked to each revision separately. Only run inside the driver's disposable copies.
@main @MainActor
struct RollbackProbe {
    enum Fault: Error { case scope, feature, preferences, history, note, audio, upgrade }

    static let noteID = UUID(uuidString: "064BA553-8763-4D01-89E4-8482D9391D4B")!
    static let clipID = UUID(uuidString: "C222A90C-70FC-42BA-A619-46C608F44727")!
    static let sent = "This part was attempted. "
    static let unsent = "Check Friday’s café plan."
    static let original = "Keep the original words."
    static let final = "A short review draft."
    static let recordingText = "Review the pending change."
    static let date = Date(timeIntervalSince1970: 1_720_000_000)

    static func main() async {
        do {
            try await run()
        } catch let error as Fault {
            print("rollback probe refused", error)
            exit(1)
        } catch {
            print("rollback probe refused", String(describing: type(of: error)))
            exit(1)
        }
    }

    static func run() async throws {
        let args = CommandLine.arguments
        let root = URL(fileURLWithPath: FileManager.default.currentDirectoryPath, isDirectory: true)
        guard args.count == 3, let token = UUID(uuidString: args[2]),
              try Data(contentsOf: root.appendingPathComponent(".fixture")) == Data(token.uuidString.utf8)
        else { throw Fault.scope }
        // Verify the actual library, even if another build is installed on this Mac.
        let expected = root.appendingPathComponent(
            "Cadence Debug.app/Contents/MacOS/Cadence Debug.debug.dylib"
        ).resolvingSymlinksInPath()
        let clients = (0..<_dyld_image_count()).compactMap { index -> URL? in
            guard let bytes = _dyld_get_image_name(index) else { return nil }
            let path = URL(fileURLWithPath: String(cString: bytes)).resolvingSymlinksInPath()
            return path.lastPathComponent == expected.lastPathComponent ? path : nil
        }
        guard clients.map(\.path) == [expected.path] else { throw Fault.scope }
        let operation = args[1]
        let audio = try MeetingAudioStore(directoryURL: root.appendingPathComponent("audio"))
        let meetings = try MeetingStore(directoryURL: root.appendingPathComponent("notes"))
        let historyURL = root.appendingPathComponent("history.json")
        let defaultsURL = root.appendingPathComponent("writing.json")
        let suite = "com.example.CadenceProbe." + UUID().uuidString
        guard let defaults = UserDefaults(suiteName: suite),
              defaults.persistentDomain(forName: suite) == nil else { throw Fault.scope }
        defer { defaults.removePersistentDomain(forName: suite) }
        let writing = ComposeGlobalWritingDefaultsStore(defaults: defaults, key: "fixture")
        let choice = ComposeGlobalWritingDefaults(isEnabled: true, tone: .formal, preferConcise: true)
        let keys = [CadenceFeatureFlags.scribeDefaultsKey, CadenceFeatureFlags.granolaDefaultsKey,
                    CadenceFeatureFlags.composeContextDefaultsKey, CadenceFeatureFlags.composeMemoryDefaultsKey,
                    CadenceFeatureFlags.composeAdaptersDefaultsKey, CadenceFeatureFlags.composePersistentMemoryDefaultsKey]
        for key in keys { defaults.set(true, forKey: key) }
        let enabled = CadenceFeatureFlags.resolve(defaults: defaults, environment: [:], arguments: [])
        let disabled = CadenceFeatureFlags.resolve(
            defaults: defaults, environment: [:], arguments: ["--disable-scribe", "--disable-granola"]
        )
        guard enabled.scribeEnabled, enabled.granolaEnabled, enabled.composePersistentMemoryEnabled,
              !disabled.scribeEnabled, !disabled.granolaEnabled, !disabled.composeContextEnabled,
              !disabled.composeAdaptersEnabled, !disabled.composeMemoryEnabled, !disabled.composePersistentMemoryEnabled,
              keys.allSatisfy({ defaults.bool(forKey: $0) }),
              CadenceFeatureFlags.resolve(defaults: defaults, environment: [:], arguments: []) == enabled
        else { throw Fault.feature }

        #if PREVIOUS_CADENCE
        if operation == "seed" {
            guard try meetings.loadNotes().isEmpty else { throw Fault.scope }
            let recorder = try audio.makeRecorder(noteID: noteID, recordingID: clipID, source: .microphone)
            try await recorder.append(.init(samples: Array(repeating: 0, count: 16000),
                                      frameCount: 16000, sampleRate: 16000), level: 0)
            let metadata = await recorder.finish(fallbackMetrics: nil)
            let line = TranscriptSegment(text: recordingText, startTime: 0, endTime: 1, recordingID: clipID)
            let note = MeetingNote(
                id: noteID, title: "Rollback rehearsal", userNotes: "Saved locally.",
                transcriptSegments: [line], createdAt: date, updatedAt: date, audioRecordings: [metadata],
                retainedLiveDraftByRecording: [clipID.uuidString: [line]]
            )
            try meetings.save(note)
            let items = [TranscriptHistoryItem(text: sent + unsent, createdAt: date),
                         TranscriptHistoryItem(text: final, createdAt: date, composeOriginalText: original)]
            try JSONEncoder().encode(items).write(to: historyURL, options: .withoutOverwriting)
            try writing.save(choice, replacing: .init())
            guard let data = defaults.data(forKey: "fixture") else { throw Fault.preferences }
            try data.write(to: defaultsURL, options: .withoutOverwriting)
        }
        #endif
        let config = try Data(contentsOf: defaultsURL)
        defaults.set(config, forKey: "fixture")
        guard try writing.load() == choice, defaults.data(forKey: "fixture") == config else { throw Fault.preferences }
        let history = try Data(contentsOf: historyURL)
        let list = try JSONDecoder().decode([TranscriptHistoryItem].self, from: history)
        guard list.count == 2, list[0].text == sent + unsent, list[1].text == final,
              list[1].composeOriginalText == original else { throw Fault.history }
        let loaded = try meetings.loadNotesWithDiagnostics()
        guard loaded.quarantinedFiles.isEmpty, loaded.notes.count == 1, var note = loaded.notes.first,
              note.id == noteID, note.userNotes == "Saved locally.", note.transcriptSegments.count == 1,
              note.transcriptSegments[0].text == recordingText, note.transcriptSegments[0].recordingID == clipID,
              note.retainedLiveDraftByRecording?[clipID.uuidString]?.first?.text == recordingText
        else { throw Fault.note }
        guard let clip = note.audioRecordings?.first, clip.id == clipID,
              clip.frameCount == 16000, audio.hasUsableAudio(for: clip) else { throw Fault.audio }

        #if PREVIOUS_CADENCE
        switch operation {
        case "seed", "read": break
        case "resave":
            note.title = "Edited in the older client"
            try meetings.save(note)
            try JSONEncoder().encode(list).write(to: historyURL, options: .atomic)
        default: throw Fault.scope
        }
        #else
        let archive = TranscriptHistoryArchive(data: history)
        guard !archive.unreadable, archive.items == list else { throw Fault.history }
        switch operation {
        case "upgrade":
            guard clip.hasAudioWriteGap == nil, list[0].deliveryNotice == nil else { throw Fault.upgrade }
            note.audioRecordings?[0].hasAudioWriteGap = true
            note.transcriptSegments[0].audioWindows = [
                .init(startUTF8: 0, endUTF8: 7, startTime: 0, endTime: 0.25),
                .init(startUTF8: 7, endUTF8: recordingText.utf8.count, startTime: 0.25, endTime: 1)
            ]
            try meetings.save(note)
            var updated = archive
            updated.annotate(at: 0, notice: .checkEditor, stoppedAfterUTF16: sent.utf16.count)
            guard let data = updated.data else { throw Fault.history }
            try data.write(to: historyURL, options: .atomic)
        case "read", "after-older-read", "resaved":
            let gap = clip.hasAudioWriteGap == true
            let timing = note.transcriptSegments[0].audioWindows?.count == 2
            let warning = list[0].deliveryNotice == .checkEditor
            let suffix = list[0].unsentText?.remainder == unsent
            print("gap_marker", gap, "timing_windows", timing, "check_editor", warning, "suffix_boundary", suffix)
            if operation == "read" {
                guard gap, timing, warning, suffix else { throw Fault.upgrade }
            } else if operation == "after-older-read" {
                guard warning, suffix else { throw Fault.history }
            } else {
                guard note.title == "Edited in the older client" else { throw Fault.note }
            }
        default: throw Fault.scope
        }
        #endif
        print("checked", operation, "features preferences history drafts note silent_frames", clip.frameCount)
    }
}
