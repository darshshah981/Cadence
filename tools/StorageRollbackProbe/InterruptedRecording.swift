import AVFoundation
import Darwin
import Foundation
import MachO
@testable import Cadence

/// The writer disposes only of itself. _exit skips ARC teardown and the
/// normal close path. The reader starts independently with no shared state.
@main
private enum InterruptedRecording {
    enum Failure: Error { case scope, library, preexisting, acceptance, ownership, length, content, format }
    static let recordingID = UUID(uuidString: "68482B57-4D43-4731-82B7-FBC7B01188E4")!
    static let chunkSize = 320

    static func main() async {
        do { try await run() }
        catch let failure as Failure { print("recording check failed", failure); exit(1) }
        catch { print("recording check error", (error as NSError).domain, (error as NSError).code); exit(1) }
    }

    static func run() async throws {
        let args = CommandLine.arguments
        let root = URL(fileURLWithPath: FileManager.default.currentDirectoryPath,
                       isDirectory: true).resolvingSymlinksInPath()
        let scratch = URL(fileURLWithPath: "/private/tmp", isDirectory: true).resolvingSymlinksInPath()
        let parent = root.deletingLastPathComponent()
        guard args.count == 5, ["write", "recover"].contains(args[1]),
              let nonce = UUID(uuidString: args[2]), root.lastPathComponent == "case-" + nonce.uuidString,
              parent.deletingLastPathComponent().path == scratch.path,
              parent.lastPathComponent.hasPrefix("cadence-recording-"),
              try Data(contentsOf: root.appendingPathComponent(".fixture")) == Data(nonce.uuidString.utf8),
              let chunks = Int(args[4]), [1, 17, 600].contains(chunks) else { throw Failure.scope }
        let loaded = (0..<_dyld_image_count()).compactMap { index -> String? in
            guard let name = _dyld_get_image_name(index) else { return nil }
            let url = URL(fileURLWithPath: String(cString: name)).resolvingSymlinksInPath()
            return url.lastPathComponent == "Cadence Debug.debug.dylib" ? url.path : nil
        }
        guard loaded == [URL(fileURLWithPath: args[3]).resolvingSymlinksInPath().path] else { throw Failure.library }
        let notes = try MeetingStore(directoryURL: root.appendingPathComponent("notes", isDirectory: true))
        let audio = try MeetingAudioStore(directoryURL: root.appendingPathComponent("audio", isDirectory: true))
        let name = MeetingAudioStore.recordingFileName(noteID: nonce, recordingID: recordingID)
        if args[1] == "write" {
            guard try notes.loadNotes().isEmpty else { throw Failure.preexisting }
            let link = MeetingAudioRecordingMetadata(id: recordingID, fileName: name,
                                                      source: .systemAudio, state: .recording)
            try notes.save(MeetingNote(id: nonce, transcriptState: .liveDraft, audioRecordings: [link]))
            let writer = try audio.makeRecorder(noteID: nonce, recordingID: recordingID, source: .systemAudio)
            for index in 0..<chunks {
                let start = index * chunkSize
                let values = (start..<(start + chunkSize)).map(sample)
                let chunk = AudioChunk(samples: values, frameCount: chunkSize, sampleRate: 16_000)
                guard try await writer.append(chunk, level: 0.5) else { throw Failure.acceptance }
            }
            withExtendedLifetime(writer) { _exit(77) }
        }

        let result = audio.recover(notes: try notes.loadNotes())
        guard result.inventoryComplete, result.recoverableOrphans.isEmpty, result.conflictingRecordingIDs.isEmpty,
              result.notes.count == 1, let note = result.notes.first, note.id == nonce,
              note.effectiveAudioRecordings.count == 1, let file = note.effectiveAudioRecordings.first,
              file.id == recordingID, file.fileName == name, file.effectiveState == .finalizationFailed else {
            throw Failure.ownership
        }
        let input = try AVAudioFile(forReading: audio.fileURL(for: file))
        let format = input.processingFormat
        let expected = chunks * chunkSize
        print("expected_frames=\(expected) reopened_frames=\(input.length)")
        guard format.sampleRate == 16_000, format.channelCount == 1,
              let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: 4_096) else { throw Failure.format }
        guard input.length == Int64(expected), audio.hasUsableAudio(for: file) else { throw Failure.length }
        var offset = 0
        while offset < expected {
            try input.read(into: buffer, frameCount: AVAudioFrameCount(min(4_096, expected - offset)))
            guard buffer.frameLength > 0, let data = buffer.floatChannelData?[0] else { throw Failure.length }
            for i in 0..<Int(buffer.frameLength) {
                guard data[i] == sample(offset + i) else { throw Failure.content }
            }
            offset += Int(buffer.frameLength)
        }
        try notes.save(note)
        let second = audio.recover(notes: try notes.loadNotes())
        guard second.inventoryComplete, second.notes.count == 1, second.notes.first?.id == nonce,
              second.notes.first?.effectiveAudioRecordings == [file],
              second.recoverableOrphans.isEmpty, second.conflictingRecordingIDs.isEmpty else { throw Failure.ownership }
        print("sample_matches=\(offset) owners=1 durable_links=1")
    }

    static func sample(_ position: Int) -> Float {
        Float(((position * 73) % 4_093) - 2_046) / 4_096
    }
}
