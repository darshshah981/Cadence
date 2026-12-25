import Foundation
@testable import Cadence

/// Explicit, disposable macOS Trash exercise. Never enumerate Trash or open the user's library.
@main
struct MeetingRecoveryProbe {
    struct Failure: Error, CustomStringConvertible {
        let description: String
        init(_ reason: String) { description = reason }
    }

    static func check(_ condition: @autoclosure () throws -> Bool, _ step: String) throws {
        guard try condition() else { throw Failure(step) }
    }

    static func main() async {
        do { try await inspect() }
        catch {
            print("Recording recovery failed: \(error)")
            exit(1)
        }
    }

    static func inspect() async throws {
        let fm = FileManager.default
        let root = fm.temporaryDirectory.appendingPathComponent("meeting-recovery-\(UUID())", isDirectory: true)
        try fm.createDirectory(at: root, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
        let folder = root.appendingPathComponent("Audio", isDirectory: true)
        defer {
            try? fm.setAttributes([.posixPermissions: 0o700], ofItemAtPath: folder.path)
            try? fm.removeItem(at: root)
        }
        let audio = try MeetingAudioStore(directoryURL: folder)
        let noteID = UUID(), recordingID = UUID()
        let recorder = try audio.makeRecorder(noteID: noteID, recordingID: recordingID, source: .microphone)
        try await recorder.append(AudioChunk(samples: Array(repeating: 0.1, count: 1_600),
                                             frameCount: 1_600, sampleRate: 16_000), level: 0.1)
        var recording = await recorder.finish(fallbackMetrics: nil)
        recording.state = .recording
        let note = MeetingNote(id: noteID, transcriptState: .liveDraft, audioRecordings: [recording])
        let url = audio.fileURL(for: recording)
        let bytes = try Data(contentsOf: url)
        guard let orphan = MeetingAudioStore.parseRecordingFileName(recording.fileName) else {
            throw Failure("Malformed fixture")
        }
        func review() throws -> MeetingAudioStore.RecoveryFile {
            guard let file = audio.recoveryFile(for: orphan) else { throw Failure("Missing review identity") }
            return file
        }
        func setAccess(_ mode: Int) throws {
            try fm.setAttributes([.posixPermissions: mode], ofItemAtPath: folder.path)
        }
        func refused(_ reviewed: MeetingAudioStore.RecoveryFile, expected: Data) throws {
            let result = Result { try audio.trashReviewedRecording(reviewed) }
            if case .success(let location) = result {
                try setAccess(0o700)
                if let location, try Data(contentsOf: location) == expected, !fm.fileExists(atPath: url.path) {
                    try fm.moveItem(at: location, to: url)
                }
                throw Failure("Unexpected Trash success")
            }
            try check(try Data(contentsOf: url) == expected, "Failed Trash lost the original")
        }
        try check(audio.hasUsableAudio(for: recording), "Unplayable initial recording")
        let unavailable = MeetingAudioStore(deferredDirectory: root.appendingPathComponent("Absent")).recover(notes: [note])
        try check(!unavailable.inventoryComplete && unavailable.notes == [note], "Missing directory detached a recording")
        try setAccess(0o000)
        let denied = audio.recover(notes: [note])
        try setAccess(0o700)
        try check(!denied.inventoryComplete && denied.notes == [note], "Access denial detached a recording")
        let aside = root.appendingPathComponent("aside.caf")
        try fm.moveItem(at: url, to: aside)
        let absent = audio.recover(notes: [note])
        try check(absent.inventoryComplete && absent.notes.first?.effectiveAudioRecordings.isEmpty == true,
                  "A missing file looked like a missing directory")
        try fm.moveItem(at: aside, to: url)
        let truncated = Data(bytes.prefix(3))
        try truncated.write(to: url)
        let broken = audio.recover(notes: [note])
        try check(!audio.hasUsableAudio(for: recording) && broken.inventoryComplete
                  && broken.notes.first?.effectiveAudioRecordings.first?.id == recordingID
                  && broken.notes.first?.transcriptStatusMessage?.contains("could not be opened") == true,
                  "Unreadable audio lost its owner")
        try bytes.write(to: url, options: .atomic)
        print("Passed missing directory, denied directory, missing file and truncated audio.")

        let notes = root.appendingPathComponent("Notes", isDirectory: true)
        let first = try MeetingStore(directoryURL: notes), other = try MeetingStore(directoryURL: notes)
        _ = try first.loadNotes()
        _ = try other.loadNotes()
        try first.withCurrentInventory {
            let attempt = Result { try other.save(note) }
            if case .success = attempt { throw Failure("Concurrent claim crossed the removal lock") }
        }
        let initiallyOrphaned = try review()
        try other.save(note)
        var reachedMove = false
        let stale = Result {
            try first.withCurrentInventory {
                reachedMove = true
                _ = try audio.trashReviewedRecording(initiallyOrphaned)
            }
        }
        if case .success = stale { throw Failure("The stale inventory was accepted") }
        try check(!reachedMove && !first.inventoryIsCurrent(), "Relink was missed")
        let saved = try first.loadNotes()
        try check(audio.recover(notes: saved).recoverableOrphans.isEmpty, "Relinked file was offered for removal")
        let deletion = audio.reviewDeletion(of: note)
        try check(audio.deleteReviewedRecordings(deletion, preserving: [recording.fileName], protectedIDs: []), "Shared audio removal")
        try check(try Data(contentsOf: url) == bytes, "Claimed audio changed")
        try first.delete(id: noteID)
        try check(try other.loadNotes().isEmpty, "Fixture was still claimed")
        print("Passed competing writer, stale inventory, reclaimed recording and shared reference.")

        let replaced = try review()
        try bytes.write(to: url, options: .atomic)
        try refused(replaced, expected: bytes)
        let linked = try review()
        let sibling = root.appendingPathComponent("linked.caf")
        try fm.linkItem(at: url, to: sibling)
        try check(audio.recoveryFile(for: orphan) == nil, "Hard-linked audio received removal authority")
        try refused(linked, expected: bytes)
        try fm.removeItem(at: sibling)
        // Use an exactly representable stamp, avoiding filesystem date rounding on round-trip.
        try fm.setAttributes([.modificationDate: Date(timeIntervalSince1970: 1_700_000_000)], ofItemAtPath: url.path)
        let rewritten = try review()
        var changed = bytes
        changed[changed.endIndex - 1] ^= 1
        let handle = try FileHandle(forWritingTo: url)
        try handle.seek(toOffset: UInt64(bytes.count - 1))
        try handle.write(contentsOf: changed.suffix(1))
        try handle.close()
        try fm.setAttributes([.modificationDate: rewritten.modified], ofItemAtPath: url.path)
        let updated = try review()
        try check(updated.inode == rewritten.inode && updated.bytes == rewritten.bytes
                  && updated.modified == rewritten.modified && updated != rewritten, "Restored date hid an edit")
        try refused(rewritten, expected: changed)
        try bytes.write(to: url, options: .atomic)
        print("Passed replacement, hard link and in-place rewrite with restored modification date.")

        let locked = try review()
        try setAccess(0o500)
        try refused(locked, expected: bytes)
        try setAccess(0o700)
        let accepted = try review()
        let destination = try first.withCurrentInventory { try audio.trashReviewedRecording(accepted) }
        guard let destination, !fm.fileExists(atPath: url.path), try Data(contentsOf: destination) == bytes else {
            throw Failure("Trash did not return the original synthetic file")
        }
        try fm.moveItem(at: destination, to: url)
        try check(try Data(contentsOf: url) == bytes && audio.hasUsableAudio(for: recording),
                  "Restored recording differs")
        try check(audio.recover(notes: []).recoverableOrphans == [orphan], "Restored recording was not discovered")
        print("Passed failed Trash, real Trash, exact restoration and rediscovery.")
    }
}
