import AudioToolbox
import AVFoundation
import Combine
import Foundation

enum MeetingAudioStoreError: LocalizedError {
    case missingRecording(String)
    case recordingDestinationUnavailable
    case unsupportedAudioFormat
    case incompleteRecording

    var errorDescription: String? {
        switch self {
        case .missingRecording:
            return "Cadence could not find the saved meeting audio."
        case .incompleteRecording:
            return "The saved audio appears incomplete. Cadence kept the existing transcript and audio."
        case .recordingDestinationUnavailable:
            return "Cadence could not safely create a new recording. Check the meeting audio folder and reopen Cadence."
        case .unsupportedAudioFormat:
            return "Cadence could not read the saved meeting audio."
        }
    }
}

struct MeetingRecoveryScanResult: Equatable, Sendable {
    var notes: [MeetingNote]
    var recoverableOrphans: [OrphanedMeetingRecording]
    var inventoryComplete = true
    var conflictingRecordingIDs = Set<UUID>()
}

final class MeetingCaptureChunkQueue: @unchecked Sendable {
    private let lock = NSLock()
    private var tail: Task<Void, Never>?
    private var sealed = false
    private var pendingSamples = 0
    private var pendingOperations = 0
    // At 16 kHz this holds at most 30 seconds of mono PCM. The separate
    // operation limit also bounds overhead for very small input callbacks.
    private let sampleLimit = 480_000
    private let operationLimit = 1_024

    // Bound backlog by audio time, independent of callback size. At 16 kHz the
    // live path holds at most 128 s of complete packets (7.8125 MiB of PCM)
    // plus one partial packet. The writer and level meter never wait for decode.
    struct LiveChunk: Sendable { let audio: AudioChunk; let level: Double }
    private static let livePacketFrames = 4_000
    private let live = AsyncStream.makeStream(of: LiveChunk.self, bufferingPolicy: .bufferingOldest(512))
    private let liveLock = NSLock()
    private var liveSamples = [Float]()
    private var livePeak = 0.0
    private var liveClosed = false
    var liveChunks: AsyncStream<LiveChunk> { live.stream }

    enum LiveDelivery { case offered, overflow, stopped, unwritten }

    // The recorder accepts only 16 kHz Float32 mono. Carry the exact prefix
    // it acknowledged, including the last incomplete block on Stop or error.
    private func offerWrittenAudio(_ audio: AudioChunk, level: Double) -> LiveDelivery {
        liveLock.withLock {
            guard !liveClosed else { return .stopped }
            var offset = 0
            while offset < audio.frameCount {
                let length = min(Self.livePacketFrames - liveSamples.count, audio.frameCount - offset)
                if liveSamples.isEmpty { liveSamples.reserveCapacity(Self.livePacketFrames) }
                liveSamples.append(contentsOf: audio.samples[offset..<(offset + length)])
                livePeak = max(livePeak, level.isFinite ? min(1, level) : 0)
                offset += length
                if liveSamples.count == Self.livePacketFrames {
                    let delivery = publishLivePacket()
                    if delivery != .offered { return delivery }
                }
            }
            return .offered
        }
    }

    /// Caller holds liveLock. Never bridge dropped audio with later samples,
    /// which would shift every subsequent citation earlier in the recording.
    private func publishLivePacket() -> LiveDelivery {
        let packet = AudioChunk(samples: liveSamples, frameCount: liveSamples.count, sampleRate: 16_000)
        let level = livePeak
        liveSamples = []
        livePeak = 0
        switch live.continuation.yield(.init(audio: packet, level: level)) {
        case .enqueued: return .offered
        case .dropped:
            liveClosed = true
            live.continuation.finish()
            return .overflow
        case .terminated:
            liveClosed = true
            return .stopped
        @unknown default:
            liveClosed = true
            live.continuation.finish()
            return .stopped
        }
    }

    private func finishLive() {
        let overflow = liveLock.withLock {
            guard !liveClosed else { return false }
            let lostTail = !liveSamples.isEmpty && publishLivePacket() == .overflow
            liveClosed = true
            live.continuation.finish()
            return lostTail
        }
        if overflow {
            lock.withLock {
                pendingProgress = Progress(writtenFrames: writtenFrames, peak: pendingProgress?.peak ?? 0, overflow: true)
            }
        }
    }

    /// The writer never waits for the main thread to redraw a level meter.
    /// Keep only the cumulative frame count, the peak since the last read
    /// and a one-shot warning if the optional live decoder fell behind.
    struct Progress: Equatable, Sendable {
        var writtenFrames: Int
        var peak: Double
        var overflow: Bool
    }
    private var writtenFrames = 0
    private var pendingProgress: Progress?

    func takeProgress() -> Progress? {
        lock.withLock {
            defer { pendingProgress = nil }
            return pendingProgress
        }
    }

    /// Called from the ordered writer. Only samples present in the recording
    /// can receive a live citation. A live backlog must not stop file writes.
    func writeAndOffer(
        _ audio: AudioChunk, level: Double, recorder: MeetingAudioRecorder
    ) async throws -> LiveDelivery {
        do {
            guard try await recorder.append(audio, level: level) else { return .unwritten }
        } catch {
            finishLive()
            throw error
        }
        let delivery = offerWrittenAudio(audio, level: level)
        lock.withLock {
            writtenFrames += audio.frameCount
            pendingProgress = Progress(
                writtenFrames: writtenFrames,
                peak: max(pendingProgress?.peak ?? 0, level.isFinite ? min(1, level) : 0),
                overflow: delivery == .overflow || pendingProgress?.overflow == true
            )
        }
        return delivery
    }

    enum Admission { case accepted, overflow, closed }

    @discardableResult
    func enqueue(
        sampleCount: Int = 0,
        onOverflow: @escaping @Sendable () async -> Void = {},
        _ operation: @escaping @Sendable () async -> Void
    ) -> Admission {
        lock.withLock {
            guard !sealed else { return .closed }
            let previous = tail
            guard pendingOperations < operationLimit,
                  (0...(sampleLimit - pendingSamples)).contains(sampleCount) else {
                // Serialize the gap marker after the last admitted chunk and
                // before drain returns, even when Stop races the overflow.
                sealed = true
                tail = Task {
                    await previous?.value
                    await onOverflow()
                }
                return .overflow
            }
            pendingOperations += 1
            pendingSamples += sampleCount
            tail = Task { [weak self] in
                await previous?.value
                await operation()
                self?.complete(sampleCount: sampleCount)
            }
            return .accepted
        }
    }

    /// Seal both inputs when either device loses audio. Complete every
    /// admitted write before marking the gap, even if Stop is already waiting.
    func interrupt(_ markGap: @escaping @Sendable () async -> Void) -> Bool {
        lock.withLock {
            guard !sealed else { return false }
            sealed = true
            let previous = tail
            tail = Task {
                await previous?.value
                await markGap()
            }
            return true
        }
    }

    private func complete(sampleCount: Int) {
        lock.withLock {
            pendingOperations -= 1
            pendingSamples -= sampleCount
        }
    }

    func drain() async {
        let pending = lock.withLock {
            sealed = true
            return tail
        }
        await pending?.value
        finishLive()
    }
}

final class MeetingAudioStore {
    private static let sampleRate = 16_000.0

    private let directoryURL: URL
    private let fileManager: FileManager

    init(deferredDirectory: URL, fileManager: FileManager = .default) {
        self.fileManager = fileManager
        self.directoryURL = deferredDirectory
    }

    private var hasRecordingDirectory: Bool {
        let attributes = try? fileManager.attributesOfItem(atPath: directoryURL.path)
        return attributes?[.type] as? FileAttributeType == .typeDirectory
    }

    private func recordingInventory() -> [URL]? {
        guard hasRecordingDirectory else { return nil }
        return try? fileManager.contentsOfDirectory(at: directoryURL, includingPropertiesForKeys: nil)
    }

    func prepareDirectory() throws {
        try fileManager.createDirectory(at: directoryURL, withIntermediateDirectories: true)
        guard hasRecordingDirectory else { throw MeetingAudioStoreError.incompleteRecording }
    }

    init(directoryURL: URL? = nil, fileManager: FileManager = .default) throws {
        self.fileManager = fileManager
        self.directoryURL = try directoryURL ?? Self.defaultDirectoryURL(fileManager: fileManager)
        try prepareDirectory()
    }

    func makeRecorder(
        noteID: UUID,
        recordingID: UUID,
        source: MeetingCaptureSource
    ) throws -> MeetingAudioRecorder {
        guard hasRecordingDirectory else { throw MeetingAudioStoreError.recordingDestinationUnavailable }
        let fileName = Self.recordingFileName(noteID: noteID, recordingID: recordingID)
        let fileURL = directoryURL.appendingPathComponent(fileName, isDirectory: false)
        do {
            _ = try fileManager.attributesOfItem(atPath: fileURL.path)
            throw MeetingAudioStoreError.recordingDestinationUnavailable
        } catch let error as CocoaError where error.code == .fileReadNoSuchFile || error.code == .fileNoSuchFile {
            // Only an absent destination is safe to open for writing.
        }
        return try MeetingAudioRecorder(
            fileURL: fileURL,
            fileName: fileName,
            recordingID: recordingID,
            source: source
        )
    }

    static func recordingFileName(noteID: UUID, recordingID: UUID) -> String {
        "\(noteID.uuidString)-\(recordingID.uuidString).caf"
    }

    func fileURL(for recording: MeetingAudioRecordingMetadata) -> URL {
        directoryURL.appendingPathComponent(recording.fileName, isDirectory: false)
    }

    // Metadata can outlive a move or restore. Never follow a link or accept
    // a nested path when opening or deleting a saved recording.
    func regularAudioURL(fileName: String) -> URL? {
        guard hasRecordingDirectory, !fileName.isEmpty, fileName == (fileName as NSString).lastPathComponent,
              (fileName as NSString).pathExtension.lowercased() == "caf" else { return nil }
        let url = directoryURL.appendingPathComponent(fileName, isDirectory: false)
        guard let values = try? url.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey]),
              values.isRegularFile == true, values.isSymbolicLink == false else { return nil }
        return url
    }

    func hasUsableAudio(for recording: MeetingAudioRecordingMetadata) -> Bool {
        hasUsableAudio(fileName: recording.fileName)
    }

    func hasUsableAudio(for orphan: OrphanedMeetingRecording) -> Bool {
        hasUsableAudio(fileName: orphan.fileName)
    }

    private func hasUsableAudio(fileName: String) -> Bool {
        guard let url = regularAudioURL(fileName: fileName),
              let audioFile = try? AVAudioFile(forReading: url) else { return false }
        return audioFile.length > 0
    }

    /// Lists saved meeting-audio files that no note references — the launch-time
    /// orphan sweep. Never deletes; callers decide keep/discard.
    func orphanedRecordingDescriptors(referencedBy notes: [MeetingNote]) -> [OrphanedMeetingRecording] {
        guard let files = recordingInventory() else { return [] }
        return orphanedRecordingDescriptors(in: files, referencedBy: notes)
    }

    private func orphanedRecordingDescriptors(in fileURLs: [URL], referencedBy notes: [MeetingNote]) -> [OrphanedMeetingRecording] {
        let referenced = Set(notes.flatMap { $0.effectiveAudioRecordings.map(\.fileName) })
        return fileURLs.compactMap { fileURL -> OrphanedMeetingRecording? in
            guard fileURL.pathExtension == "caf", !fileURL.hasDirectoryPath else { return nil }
            let fileName = fileURL.lastPathComponent
            if referenced.contains(fileName) { return nil }
            return Self.parseRecordingFileName(fileName)
        }
    }

    func recover(notes: [MeetingNote]) -> MeetingRecoveryScanResult {
        // A failed inventory cannot establish that any file is missing.
        guard let files = recordingInventory() else {
            return MeetingRecoveryScanResult(notes: notes, recoverableOrphans: [], inventoryComplete: false)
        }
        let present = Set(files.map(\.lastPathComponent))
        let orphans = orphanedRecordingDescriptors(in: files, referencedBy: notes)
        // Include unreadable files and the original ledger in the collision
        // check. Recovery can remove a missing link or skip an unreadable
        // candidate, neither of which establishes ownership of its namesake.
        var claimed = Set(notes.flatMap { $0.effectiveAudioRecordings.map(\.id) })
        var conflicts = Set<UUID>()
        for orphan in orphans where !claimed.insert(orphan.id).inserted {
            conflicts.insert(orphan.id)
        }
        let recoveredNotes = notes.map { note in
            let attached = note.effectiveAudioRecordings.filter { present.contains($0.fileName) || conflicts.contains($0.id) }
            var recovered = note.recoveredAfterInterruptedCapture(usableRecordingIDs: Set(attached.map(\.id)))
            // Keep ownership on transient read failures. Completed recordings
            // need no decoder work until explicitly opened.
            if attached.contains(where: {
                !conflicts.contains($0.id) && $0.effectiveState != .final && !$0.isKeptDraft && !hasUsableAudio(for: $0)
            }) {
                recovered.transcriptStatusMessage = "Some meeting audio could not be opened. Cadence kept the transcript and links to files still present. Check file access before retrying."
            }
            return recovered
        }

        var usableOrphans = [OrphanedMeetingRecording]()
        var unusableOrphans = [OrphanedMeetingRecording]()
        for orphan in orphans {
            if !conflicts.contains(orphan.id), hasUsableAudio(for: orphan) {
                usableOrphans.append(orphan)
            } else {
                unusableOrphans.append(orphan)
            }
        }

        let relinked = MeetingRecordingRecovery.relink(recoveredNotes, orphans: usableOrphans)
        let notesWithRelinkedRecordingsRecovered = relinked.notes.map { note in
            note.effectiveAudioRecordings.contains(where: { $0.effectiveState == .recording })
                ? note.recoveredAfterInterruptedCapture()
                : note
        }
        return MeetingRecoveryScanResult(
            notes: notesWithRelinkedRecordingsRecovered,
            recoverableOrphans: (relinked.unrecoverable + unusableOrphans).sorted { $0.fileName < $1.fileName },
            conflictingRecordingIDs: conflicts
        )
    }

    struct RecoveryFile: Equatable {
        let recording: OrphanedMeetingRecording
        let volume: UInt64
        let inode: UInt64
        let bytes: Int64
        let modified: Date
        // A process can rewrite bytes in place and restore the old modification
        // time. The kernel change stamp still invalidates an open confirmation.
        let changedSeconds: Int
        let changedNanos: Int

        // The filename contains only two validated UUIDs and the extension.
        var keepKey: String {
            [recording.fileName, String(volume), String(inode), String(bytes),
             String(modified.timeIntervalSinceReferenceDate.bitPattern)].joined(separator: "|")
        }
    }

    func recoveryFile(for orphan: OrphanedMeetingRecording) -> RecoveryFile? {
        guard Self.parseRecordingFileName(orphan.fileName) == orphan,
              let url = regularAudioURL(fileName: orphan.fileName),
              let attributes = try? fileManager.attributesOfItem(atPath: url.path),
              attributes[.type] as? FileAttributeType == .typeRegular,
              let volume = attributes[.systemNumber] as? NSNumber,
              let inode = attributes[.systemFileNumber] as? NSNumber,
              let bytes = attributes[.size] as? NSNumber,
              let modified = attributes[.modificationDate] as? Date else { return nil }
        var info = stat()
        guard lstat(url.path, &info) == 0, info.st_mode & S_IFMT == S_IFREG,
              info.st_uid == geteuid(), info.st_nlink == 1,
              UInt64(info.st_ino) == inode.uint64Value, info.st_size == bytes.int64Value else { return nil }
        return RecoveryFile(recording: orphan, volume: volume.uint64Value, inode: inode.uint64Value,
                            bytes: bytes.int64Value, modified: modified,
                            changedSeconds: Int(info.st_ctimespec.tv_sec), changedNanos: Int(info.st_ctimespec.tv_nsec))
    }

    @discardableResult
    func trashReviewedRecording(_ file: RecoveryFile) throws -> URL? {
        guard let files = recordingInventory(),
              files.compactMap({ Self.parseRecordingFileName($0.lastPathComponent) })
                .filter({ $0.id == file.recording.id }) == [file.recording],
              let url = regularAudioURL(fileName: file.recording.fileName),
              recoveryFile(for: file.recording) == file else { throw MeetingAudioStoreError.incompleteRecording }
        // A volume without Trash support must never fall back to permanent removal.
        var moved: NSURL?
        try fileManager.trashItem(at: url, resultingItemURL: &moved)
        return moved as URL?
    }

    @discardableResult
    func discardOrphanedRecording(_ orphan: OrphanedMeetingRecording) -> Bool {
        guard hasRecordingDirectory, Self.parseRecordingFileName(orphan.fileName) == orphan else { return false }
        let url = directoryURL.appendingPathComponent(orphan.fileName, isDirectory: false)
        if fileManager.fileExists(atPath: url.path), regularAudioURL(fileName: orphan.fileName) == nil { return false }
        do {
            try fileManager.removeItem(at: url)
            return true
        } catch let error as CocoaError where error.code == .fileNoSuchFile {
            return true
        } catch {
            return false
        }
    }

    /// Parses a `<noteID>-<recordingID>.caf` filename into its identifiers.
    /// UUID strings are 36 characters, so the stem is exactly 73 characters
    /// (36 + "-" + 36); positions are fixed rather than split on "-".
    static func parseRecordingFileName(_ fileName: String) -> OrphanedMeetingRecording? {
        guard fileName.hasSuffix(".caf"), fileName == (fileName as NSString).lastPathComponent else { return nil }
        let stem = (fileName as NSString).deletingPathExtension
        guard stem.count == 73 else { return nil }
        let noteIDString = String(stem.prefix(36))
        let recordingIDString = String(stem.suffix(36))
        let hyphenIndex = stem.index(stem.startIndex, offsetBy: 36)
        guard stem[hyphenIndex] == "-",
              let noteID = UUID(uuidString: noteIDString),
              let recordingID = UUID(uuidString: recordingIDString) else {
            return nil
        }
        return OrphanedMeetingRecording(recordingID: recordingID, noteID: noteID, fileName: fileName)
    }

    struct DeletionReview {
        let note: MeetingNote
        let files: [String: RecoveryFile]
    }

    func reviewDeletion(of note: MeetingNote) -> DeletionReview {
        var files = [String: RecoveryFile]()
        for recording in note.effectiveAudioRecordings {
            guard let descriptor = Self.parseRecordingFileName(recording.fileName),
                  descriptor.noteID == note.id, descriptor.id == recording.id else { continue }
            files[recording.fileName] = recoveryFile(for: descriptor)
        }
        return DeletionReview(note: note, files: files)
    }

    @discardableResult
    func deleteRecordings(for note: MeetingNote, preserving referenced: Set<String> = []) -> Bool {
        deleteReviewedRecordings(reviewDeletion(of: note), preserving: referenced, protectedIDs: [])
    }

    func deleteReviewedRecordings(
        _ review: DeletionReview, preserving referenced: Set<String>, protectedIDs: Set<UUID>
    ) -> Bool {
        let recordings = review.note.effectiveAudioRecordings
        guard !recordings.isEmpty else { return true }
        guard let files = recordingInventory() else { return false }
        let present = Set(files.map(\.lastPathComponent))
        let candidates = Dictionary(grouping: files.compactMap {
            Self.parseRecordingFileName($0.lastPathComponent)
        }, by: \.id)
        var complete = true
        for recording in recordings where !referenced.contains(recording.fileName) {
            guard let descriptor = Self.parseRecordingFileName(recording.fileName),
                  descriptor.noteID == review.note.id, descriptor.id == recording.id,
                  !protectedIDs.contains(recording.id) else {
                complete = false
                continue
            }
            guard present.contains(recording.fileName) else {
                if candidates[recording.id] != nil { complete = false }
                continue
            }
            guard candidates[recording.id] == [descriptor],
                  let reviewed = review.files[recording.fileName],
                  recoveryFile(for: descriptor) == reviewed,
                  discardOrphanedRecording(descriptor) else {
                complete = false
                continue
            }
        }
        return complete
    }

    private static func defaultDirectoryURL(fileManager: FileManager) throws -> URL {
        let applicationSupport = try fileManager.url(
            for: .applicationSupportDirectory,
            in: .userDomainMask,
            appropriateFor: nil,
            create: true
        )

        return applicationSupport
            .appendingPathComponent("Cadence", isDirectory: true)
            .appendingPathComponent("MeetingAudio", isDirectory: true)
    }

    static func makePCMFormat() -> AVAudioFormat {
        AVAudioFormat(
            commonFormat: .pcmFormatFloat32,
            sampleRate: sampleRate,
            channels: 1,
            interleaved: false
        )!
    }
}

/// Only the recorder actor owns this file. AVAudioFile can buffer successful
/// writes past the point where a full volume can honor them. Submit linear
/// PCM packets synchronously and require the complete packet count before
/// acknowledging a chunk to live transcription.
private final class MeetingPCMWriter {
    private var handle: AudioFileID?

    init(url: URL, format: AVAudioFormat) throws {
        var stream = format.streamDescription.pointee
        guard stream.mFormatID == kAudioFormatLinearPCM, stream.mChannelsPerFrame == 1,
              stream.mFramesPerPacket == 1, stream.mBytesPerPacket == MemoryLayout<Float>.size,
              stream.mFormatFlags & kAudioFormatFlagIsFloat != 0 else {
            throw MeetingAudioStoreError.unsupportedAudioFormat
        }
        stream.mFormatFlags &= ~kAudioFormatFlagIsNonInterleaved
        // Do not erase an existing file, even if it appeared after inventory.
        var file: AudioFileID?
        guard AudioFileCreateWithURL(url as CFURL, kAudioFileCAFType, &stream, [], &file) == noErr,
              let file else { throw MeetingAudioStoreError.recordingDestinationUnavailable }
        handle = file
    }

    func append(_ samples: [Float], count: Int, offset: Int) -> Bool {
        guard let handle, count > 0, count <= samples.count,
              count <= Int(UInt32.max) / MemoryLayout<Float>.stride else { return false }
        let bytes = UInt32(count * MemoryLayout<Float>.stride)
        var packets = UInt32(count)
        return samples.withUnsafeBufferPointer { source in
            guard let pointer = source.baseAddress else { return false }
            let result = AudioFileWritePackets(handle, false, bytes, nil, Int64(offset), &packets, pointer)
            return result == noErr && packets == count
        }
    }

    @discardableResult
    func close() -> Bool {
        guard let file = handle else { return true }
        handle = nil
        return AudioFileClose(file) == noErr
    }

    deinit { close() }
}

actor MeetingAudioRecorder {
    private let fileURL: URL
    private let fileName: String
    private let recordingID: UUID
    private let source: MeetingCaptureSource
    private let createdAt: Date
    private let format: AVAudioFormat
    private let audioFile: MeetingPCMWriter
    private var frameCount = 0
    private var speechFrameCount = 0
    private var speechDetected = false
    private var peakLevel = 0.0
    private var didFinish = false
    private var interruptedWrite = false
    private let removeFile: @Sendable (URL) throws -> Void

    init(
        fileURL: URL,
        fileName: String,
        recordingID: UUID,
        source: MeetingCaptureSource,
        createdAt: Date = Date(),
        removeFile: @escaping @Sendable (URL) throws -> Void = { try FileManager.default.removeItem(at: $0) }
    ) throws {
        self.fileURL = fileURL
        self.fileName = fileName
        self.recordingID = recordingID
        self.source = source
        self.createdAt = createdAt
        self.removeFile = removeFile
        self.format = MeetingAudioStore.makePCMFormat()
        self.audioFile = try MeetingPCMWriter(url: fileURL, format: format)
    }

    func markWriteInterrupted() {
        interruptedWrite = true
    }

    @discardableResult
    func append(_ chunk: AudioChunk, level: Double) throws -> Bool {
        guard !didFinish, !interruptedWrite else { return false }
        if chunk.frameCount == 0 && chunk.samples.isEmpty { return false }
        let frameCount = chunk.frameCount
        guard chunk.sampleRate == format.sampleRate,
              audioFile.append(chunk.samples, count: frameCount, offset: self.frameCount) else {
            // Do not bridge a gap and silently shift all subsequent citations.
            interruptedWrite = true
            throw MeetingAudioStoreError.incompleteRecording
        }

        self.frameCount += frameCount
        peakLevel = max(peakLevel, level)
        if level > 0.008 {
            speechDetected = true
            speechFrameCount += frameCount
        }
        return true
    }

    func finish(fallbackMetrics: AudioCaptureSessionMetrics?) -> MeetingAudioRecordingMetadata {
        didFinish = true
        if !audioFile.close() { interruptedWrite = true }
        var result = makeMetadata(fallbackMetrics: fallbackMetrics)
        if interruptedWrite {
            result.state = .finalizationFailed
            result.hasAudioWriteGap = true
            result.frameCount = frameCount
            result.duration = Double(frameCount) / format.sampleRate
            result.speechFrameCount = min(result.speechFrameCount, frameCount)
        }
        return result
    }

    /// Closes a recorder after capture startup failed. Any frames already written
    /// remain durable and are returned as recoverable metadata. Only a zero-frame
    /// file is removed, allowing its ledger entry to be removed atomically by the
    /// caller without losing captured audio.
    func finishAfterCaptureStartFailure() throws -> MeetingAudioRecordingMetadata? {
        didFinish = true
        if !audioFile.close() { interruptedWrite = true }
        if interruptedWrite { return finish(fallbackMetrics: nil) }
        guard frameCount > 0 else {
            try removeFile(fileURL)
            return nil
        }
        var metadata = makeMetadata(fallbackMetrics: nil)
        metadata.state = .finalizationFailed
        return metadata
    }

    private func makeMetadata(fallbackMetrics: AudioCaptureSessionMetrics?) -> MeetingAudioRecordingMetadata {
        let metrics = mergedMetrics(fallbackMetrics)
        return MeetingAudioRecordingMetadata(
            id: recordingID,
            fileName: fileName,
            source: source,
            createdAt: createdAt,
            duration: metrics.duration,
            frameCount: metrics.frameCount,
            sampleRate: metrics.sampleRate,
            speechDetected: metrics.speechDetected,
            speechFrameCount: metrics.speechFrameCount,
            peakLevel: metrics.peakLevel
        )
    }

    private func mergedMetrics(_ fallbackMetrics: AudioCaptureSessionMetrics?) -> AudioCaptureSessionMetrics {
        let recordedDuration = Double(frameCount) / max(format.sampleRate, 1)
        guard let fallbackMetrics else {
            return AudioCaptureSessionMetrics(
                duration: recordedDuration,
                frameCount: frameCount,
                sampleRate: format.sampleRate,
                speechDetected: speechDetected || frameCount > 0,
                speechFrameCount: max(speechFrameCount, frameCount),
                peakLevel: peakLevel
            )
        }

        return AudioCaptureSessionMetrics(
            duration: max(fallbackMetrics.duration, recordedDuration),
            frameCount: max(fallbackMetrics.frameCount, frameCount),
            sampleRate: format.sampleRate,
            speechDetected: fallbackMetrics.speechDetected || speechDetected || frameCount > 0,
            speechFrameCount: max(fallbackMetrics.speechFrameCount, max(speechFrameCount, frameCount)),
            peakLevel: max(fallbackMetrics.peakLevel, peakLevel)
        )
    }
}

/// No audio is opened until the user requests playback. Only recording files
/// owned by this exact note and recording ID are eligible.
struct MeetingAudioExcerpt: Equatable {
    let noteID: UUID
    let recordingID: UUID
    let range: ClosedRange<TimeInterval>

    func open(in store: MeetingAudioStore, note: MeetingNote) throws -> (AVAudioFile, Range<Int64>) {
        let matches = note.effectiveAudioRecordings.filter { $0.id == recordingID }
        guard note.id == noteID, matches.count == 1, let recording = matches.first,
              recording.fileName == MeetingAudioStore.recordingFileName(noteID: noteID, recordingID: recordingID),
              recording.effectiveState != .recording, recording.effectiveState != .finalizing else {
            throw MeetingAudioStoreError.unsupportedAudioFormat
        }
        let url = store.fileURL(for: recording)
        let values = try url.resourceValues(forKeys: [.isSymbolicLinkKey, .isRegularFileKey])
        guard values.isRegularFile == true, values.isSymbolicLink == false else {
            throw MeetingAudioStoreError.unsupportedAudioFormat
        }
        let file = try AVAudioFile(forReading: url)
        let rate = file.processingFormat.sampleRate
        guard rate == 16_000, file.processingFormat.channelCount == 1, file.length > 0,
              recording.hasAudioWriteGap != true, recording.frameCount >= 0,
              file.length >= Int64(recording.frameCount),
              range.lowerBound.isFinite, range.lowerBound >= 0, range.upperBound.isFinite,
              range.upperBound * rate < Double(Int64.max), range.upperBound > range.lowerBound,
              range.upperBound <= Double(file.length) / rate + 0.001 else {
            throw MeetingAudioStoreError.unsupportedAudioFormat
        }
        let first = Int64((range.lowerBound * rate).rounded(.down))
        let last = min(file.length, Int64((range.upperBound * rate).rounded(.up)))
        guard last > first, last - first <= Int64(UInt32.max) else { throw MeetingAudioStoreError.unsupportedAudioFormat }
        return (file, first..<last)
    }
}

/// The decoder keeps its descriptor open across seeks. Revoking access to
/// the path must also retire the already-open clip. A file event belongs to
/// this playback session, including when a second clip reuses the same row.
private final class MeetingPlaybackFile {
    private let url: URL
    private let original: stat
    private let events: DispatchSourceFileSystemObject

    init(url: URL, invalidated: @escaping @Sendable () -> Void) throws {
        let descriptor = open(url.path, O_EVTONLY | O_NOFOLLOW | O_CLOEXEC)
        guard descriptor >= 0 else { throw MeetingAudioStoreError.unsupportedAudioFormat }
        var info = stat()
        guard fstat(descriptor, &info) == 0, info.st_mode & S_IFMT == S_IFREG,
              FileManager.default.isReadableFile(atPath: url.path) else {
            close(descriptor)
            throw MeetingAudioStoreError.unsupportedAudioFormat
        }
        self.url = url
        original = info
        events = DispatchSource.makeFileSystemObjectSource(
            fileDescriptor: descriptor,
            eventMask: [.delete, .rename, .revoke, .write, .extend, .attrib, .link],
            queue: .main
        )
        events.setCancelHandler { close(descriptor) }
        events.setEventHandler(handler: invalidated)
        events.activate()
    }

    var isCurrent: Bool {
        var current = stat()
        return lstat(url.path, &current) == 0 && current.st_mode & S_IFMT == S_IFREG
            && original.st_dev == current.st_dev && original.st_ino == current.st_ino
            && original.st_size == current.st_size && original.st_ctimespec.tv_sec == current.st_ctimespec.tv_sec
            && original.st_ctimespec.tv_nsec == current.st_ctimespec.tv_nsec
            && FileManager.default.isReadableFile(atPath: url.path)
    }

    deinit { events.cancel() }
}

@MainActor
final class MeetingExcerptPlayer: ObservableObject {
    enum Interruption: String {
        case output = "Audio output changed. Check your output device before playing again."
        case source = "Playback stopped. Check that the original recording is still available."
        case suspended = "Playback stopped when the session became inactive. Select the passage to play it again."
    }
    typealias Start = (AVAudioFile, Range<Int64>, @escaping @Sendable () -> Void) throws -> () -> Void
    @Published private(set) var owner: UUID?
    private let store: MeetingAudioStore
    private let arbiter: VoiceSessionArbiter
    private let start: Start?
    private struct Clip {
        let source: MeetingAudioExcerpt
        let recording: MeetingAudioRecordingMetadata
        let file: AVAudioFile
        let access: MeetingPlaybackFile
        let frames: Range<Int64>
        var duration: TimeInterval { Double(frames.count) / file.processingFormat.sampleRate }
    }
    private var clip: Clip?
    private(set) var playbackID = UUID()
    private var elapsed: (() -> TimeInterval)?
    private var offset: TimeInterval = 0
    @Published private(set) var interruption: (owner: UUID, reason: Interruption)?
    var duration: TimeInterval { clip?.duration ?? 0 }
    var position: TimeInterval { min(duration, offset + max(0, elapsed?() ?? 0)) }
    private var currentID: UUID?
    private var halt: (() -> Void)?
    #if DEBUG
    // A local probe can observe only this player's own mixer. The normal
    // player has no tap or global output capture.
    var observePlaybackEngine: ((AVAudioEngine) -> Void)?
    #endif

    init(store: MeetingAudioStore, arbiter: VoiceSessionArbiter, start: Start? = nil) {
        self.store = store
        self.arbiter = arbiter
        self.start = start
        arbiter.beforeCapture = { [weak self] in self?.stop() }
    }

    func play(_ source: MeetingFollowUpSource, index: Int, note: MeetingNote, owner: UUID) throws {
        stop()
        guard arbiter.activeKind == nil, let excerpt = source.excerpt(at: index, in: note) else {
            throw MeetingAudioStoreError.unsupportedAudioFormat
        }
        guard let recording = note.effectiveAudioRecordings.first(where: { $0.id == excerpt.recordingID }),
              recording.fileName == MeetingAudioStore.recordingFileName(noteID: note.id, recordingID: recording.id),
              let url = store.regularAudioURL(fileName: recording.fileName) else {
            throw MeetingAudioStoreError.unsupportedAudioFormat
        }
        let session = UUID()
        let access = try MeetingPlaybackFile(url: url) { [weak self] in
            Task { @MainActor in
                guard let self, self.playbackID == session else { return }
                self.interrupt(.source)
            }
        }
        let (file, frames) = try excerpt.open(in: store, note: note)
        guard access.isCurrent else { throw MeetingAudioStoreError.unsupportedAudioFormat }
        playbackID = session
        try begin(Clip(source: excerpt, recording: recording, file: file, access: access, frames: frames),
                  at: 0, owner: owner)
    }

    // A delayed seek from an old row cannot start playback or replace another
    // clip. Reuse the open file rather than resolving a possibly replaced path.
    func seek(to seconds: TimeInterval, source: MeetingFollowUpSource, index: Int,
              note: MeetingNote, owner: UUID, playbackID: UUID) throws {
        guard self.playbackID == playbackID, self.owner == owner, let clip else { return }
        guard seconds.isFinite, arbiter.activeKind == nil,
              source.excerpt(at: index, in: note) == clip.source,
              note.effectiveAudioRecordings.filter({ $0.id == clip.recording.id }) == [clip.recording],
              store.regularAudioURL(fileName: clip.recording.fileName) != nil, clip.access.isCurrent else {
            stop(owner: owner)
            throw MeetingAudioStoreError.unsupportedAudioFormat
        }
        if seconds >= clip.duration { stop(owner: owner); return }
        retireOutput()
        do { try begin(clip, at: max(0, seconds), owner: owner) }
        catch { stop(owner: owner); throw error }
    }

    private func begin(_ clip: Clip, at seconds: TimeInterval, owner: UUID) throws {
        let rate = clip.file.processingFormat.sampleRate
        let skipped = min(Int64(clip.frames.count) - 1, Int64((seconds * rate).rounded(.down)))
        let frames = (clip.frames.lowerBound + skipped)..<clip.frames.upperBound
        let id = UUID()
        let finish: @Sendable (Bool) -> Void = { [weak self] interrupted in
            Task { @MainActor in
                guard let self, self.currentID == id else { return }
                if interrupted { self.interrupt(.output) } else { self.stop() }
            }
        }
        if let start {
            halt = try start(clip.file, frames) { finish(false) }
        } else {
            let output = try playFile(clip.file, frames: frames, finished: finish)
            halt = output.halt
            elapsed = output.elapsed
        }
        currentID = id
        self.clip = clip
        offset = Double(skipped) / rate
        interruption = nil
        self.owner = owner
    }

    private func retireOutput() {
        currentID = nil
        let previous = halt
        halt = nil
        elapsed = nil
        previous?()
    }

    func suspend() { interrupt(.suspended) }

    private func interrupt(_ reason: Interruption) {
        guard let owner else { return }
        stop()
        interruption = (owner, reason)
    }

    func stop(owner: UUID? = nil) {
        guard owner == nil || self.owner == owner, self.owner != nil else { return }
        retireOutput()
        clip = nil
        offset = 0
        self.owner = nil
    }

    private func playFile(_ file: AVAudioFile, frames: Range<Int64>,
                          finished: @escaping @Sendable (Bool) -> Void) throws
        -> (halt: () -> Void, elapsed: () -> TimeInterval) {
        let engine = AVAudioEngine()
        let player = AVAudioPlayerNode()
        engine.attach(player)
        engine.connect(player, to: engine.mainMixerNode, format: file.processingFormat)
        try engine.start()
        let observer = NotificationCenter.default.addObserver(
            forName: .AVAudioEngineConfigurationChange, object: engine, queue: nil
        ) { _ in finished(true) }
        guard engine.isRunning else {
            NotificationCenter.default.removeObserver(observer)
            engine.stop()
            throw MeetingAudioStoreError.unsupportedAudioFormat
        }
        #if DEBUG
        observePlaybackEngine?(engine)
        #endif
        player.scheduleSegment(file, startingFrame: frames.lowerBound, frameCount: AVAudioFrameCount(frames.count),
                               at: nil, completionCallbackType: .dataPlayedBack) { _ in finished(false) }
        player.play()
        return (halt: {
            NotificationCenter.default.removeObserver(observer)
            player.stop()
            engine.stop()
        }, elapsed: {
            guard let render = player.lastRenderTime, let time = player.playerTime(forNodeTime: render),
                  time.sampleRate > 0 else { return 0 }
            return Double(time.sampleTime) / time.sampleRate
        })
    }
}
