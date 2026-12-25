// Only the opt-in wrapper creates this disposable root and capacity-limited volume.
import AVFoundation
import Darwin
import Foundation
@testable import Cadence

@main
private struct Durability {
    enum Failure: Error { case root, volume, write, inventory, unusable, prefix, unexpectedGap, retention }
    static let frames = 16_000
    static func main() async {
        do {
            let args = CommandLine.arguments
            guard args.count == 3 else { throw Failure.root }
            let root = URL(fileURLWithPath: args[2]).standardizedFileURL.resolvingSymlinksInPath()
            guard root.lastPathComponent.hasPrefix("cadence-durable-"),
                  FileManager.default.fileExists(atPath: root.appendingPathComponent(".disposable").path)
            else { throw Failure.root }
            switch args[1] {
            case "crash", "interrupt", "full": try await write(args[1], root: root)
            case "inspect-crash", "inspect-interrupt", "inspect-full":
                try read(String(args[1].dropFirst(8)), root: root)
            default: throw Failure.root
            }
        } catch {
            print("durability_failed=\((error as? Failure).map { String(describing: $0) } ?? "system")")
            exit(1)
        }
    }

    static func folder(_ mode: String, _ root: URL) throws -> URL {
        let folder = root.appendingPathComponent(mode)
        if mode == "full" {
            var parent = stat(), mounted = stat(), fs = statfs()
            guard lstat(root.path, &parent) == 0, lstat(folder.path, &mounted) == 0,
                  mounted.st_mode & S_IFMT == S_IFDIR, parent.st_dev != mounted.st_dev,
                  statfs(folder.path, &fs) == 0, fs.f_blocks > 0, fs.f_bsize > 0,
                  UInt64(fs.f_bsize) * fs.f_blocks <= 64 * 1024 * 1024,
                  FileManager.default.fileExists(atPath: folder.appendingPathComponent(".disposable-volume").path)
            else { throw Failure.volume }
        }
        return folder.appendingPathComponent("Audio", isDirectory: true)
    }

    static func samples() -> [Float] { (0..<frames).map { Float(($0 % 256) - 128) / 512 } }

    static func write(_ mode: String, root: URL) async throws {
        let path = try folder(mode, root)
        let store = try MeetingAudioStore(directoryURL: path)
        let recorder = try store.makeRecorder(noteID: UUID(), recordingID: UUID(), source: .microphone)
        let chunk = AudioChunk(samples: samples(), frameCount: frames, sampleRate: 16_000)
        for _ in 0..<3 {
            guard try await recorder.append(chunk, level: 0.12) else { throw Failure.write }
        }
        if mode == "crash" {
            // No close, metadata finalization, user defaults or deinitializers.
            withExtendedLifetime(recorder) { _exit(72) }
        }
        var accepted = 3
        if mode == "full" {
            var rejected = false
            for _ in 0..<1100 {
                do {
                    guard try await recorder.append(chunk, level: 0.12) else { throw Failure.write }
                    accepted += 1
                } catch MeetingAudioStoreError.incompleteRecording {
                    rejected = true
                    break
                }
            }
            var info = statfs()
            guard rejected, statfs(path.path, &info) == 0,
                  info.f_bavail * UInt64(info.f_bsize) < 512 * 1024 else { throw Failure.volume }
            print("capacity_failure=true bytes_available=\(info.f_bavail * UInt64(info.f_bsize))")
        } else {
            await recorder.markWriteInterrupted()
        }
        guard try await !recorder.append(chunk, level: 0.12) else { throw Failure.unexpectedGap }
        let metadata = await recorder.finish(fallbackMetrics: nil)
        guard metadata.state == .finalizationFailed, metadata.hasAudioWriteGap == true,
              metadata.frameCount == accepted * frames else { throw Failure.unexpectedGap }
        try String(accepted).write(to: root.appendingPathComponent(mode + ".count"), atomically: true, encoding: .utf8)
        print("mode=\(mode) accepted_seconds=\(accepted) failed_closed=true")
    }

    static func read(_ mode: String, root: URL) throws {
        let path = try folder(mode, root)
        let store = try MeetingAudioStore(directoryURL: path)
        let scan = store.recover(notes: [])
        guard scan.inventoryComplete, scan.recoverableOrphans.count == 1,
              let orphan = scan.recoverableOrphans.first,
              let reviewed = store.recoveryFile(for: orphan),
              let url = store.regularAudioURL(fileName: orphan.fileName) else { throw Failure.inventory }
        print("reopened=\(mode) bytes=\(reviewed.bytes) usable=\(store.hasUsableAudio(for: orphan))")
        guard store.hasUsableAudio(for: orphan) else { throw Failure.unusable }
        let accepted = mode == "crash" ? 3 : Int(try String(contentsOf: root.appendingPathComponent(mode + ".count"), encoding: .utf8)) ?? -1
        let input = try AVAudioFile(forReading: url)
        print("accepted_frames=\(frames * accepted) available_frames=\(input.length) hz=\(input.processingFormat.sampleRate)")
        guard accepted >= 3, input.length >= frames * accepted, input.processingFormat.sampleRate == 16_000,
              let buffer = AVAudioPCMBuffer(pcmFormat: input.processingFormat, frameCapacity: AVAudioFrameCount(frames))
        else { throw Failure.prefix }
        let original = samples()
        // AVAudioFile may legally return a short first buffer when the CAF
        // header shares its first block. The next read continues at that frame.
        var position = 0
        while position < accepted * frames {
            let request = min(frames, accepted * frames - position)
            try input.read(into: buffer, frameCount: AVAudioFrameCount(request))
            guard buffer.frameLength > 0, let data = buffer.floatChannelData?[0] else { throw Failure.prefix }
            for offset in 0..<Int(buffer.frameLength) where data[offset] != original[(position + offset) % frames] {
                print("mismatch_at=\(position + offset)")
                throw Failure.prefix
            }
            position += Int(buffer.frameLength)
        }
        let marker = root.appendingPathComponent(mode + ".keep")
        try reviewed.keepKey.write(to: marker, atomically: true, encoding: .utf8)
        let reopened = try MeetingAudioStore(directoryURL: path)
        guard reopened.recover(notes: []).recoverableOrphans == [orphan],
              let again = reopened.recoveryFile(for: orphan),
              try String(contentsOf: marker, encoding: .utf8) == again.keepKey,
              reopened.discardOrphanedRecording(orphan), reopened.recover(notes: []).recoverableOrphans.isEmpty
        else { throw Failure.retention }
        print("prefix_exact=true retained_identity=true synthetic_discard=true")
    }
}
