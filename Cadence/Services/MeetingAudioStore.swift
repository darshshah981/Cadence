import AVFoundation
import Combine
import Foundation

enum MeetingAudioStoreError: LocalizedError {
    case missingRecording(String)
    case unsupportedAudioFormat
    case incompleteRecording

    var errorDescription: String? {
        switch self {
        case .missingRecording:
            return "Cadence could not find the saved meeting audio."
        case .incompleteRecording:
            return "The saved audio appears incomplete. Cadence kept the existing transcript and audio."
        case .unsupportedAudioFormat:
            return "Cadence could not read the saved meeting audio."
        }
    }
}

struct MeetingRecoveryScanResult: Equatable, Sendable {
    var notes: [MeetingNote]
    var recoverableOrphans: [OrphanedMeetingRecording]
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

    // The writer yields in file order. If recognition falls behind, keep
    // a continuous prefix and leave the complete file for the final pass.
    struct LiveChunk: Sendable { let audio: AudioChunk; let level: Double }
    private let live = AsyncStream.makeStream(of: LiveChunk.self, bufferingPolicy: .bufferingOldest(256))
    var liveChunks: AsyncStream<LiveChunk> { live.stream }

    func offerForTranscription(_ audio: AudioChunk, level: Double) -> Bool {
        if case .dropped = live.continuation.yield(.init(audio: audio, level: level)) {
            live.continuation.finish()
            return false
        }
        return true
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
        live.continuation.finish()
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

    func prepareDirectory() throws {
        try fileManager.createDirectory(at: directoryURL, withIntermediateDirectories: true)
        _ = try fileManager.contentsOfDirectory(atPath: directoryURL.path)
    }

    init(directoryURL: URL? = nil, fileManager: FileManager = .default) throws {
        self.fileManager = fileManager
        self.directoryURL = try directoryURL ?? Self.defaultDirectoryURL(fileManager: fileManager)
        try fileManager.createDirectory(at: self.directoryURL, withIntermediateDirectories: true)
    }

    func makeRecorder(
        noteID: UUID,
        recordingID: UUID,
        source: MeetingCaptureSource
    ) throws -> MeetingAudioRecorder {
        try fileManager.createDirectory(at: directoryURL, withIntermediateDirectories: true)
        let fileName = Self.recordingFileName(noteID: noteID, recordingID: recordingID)
        let fileURL = directoryURL.appendingPathComponent(fileName, isDirectory: false)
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
        guard !fileName.isEmpty, fileName == (fileName as NSString).lastPathComponent,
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
        let referenced = Set(notes.flatMap { $0.effectiveAudioRecordings.map(\.fileName) })
        guard let fileURLs = try? fileManager.contentsOfDirectory(at: directoryURL, includingPropertiesForKeys: nil) else { return [] }
        return fileURLs.compactMap { fileURL -> OrphanedMeetingRecording? in
            guard fileURL.pathExtension == "caf", !fileURL.hasDirectoryPath else { return nil }
            let fileName = fileURL.lastPathComponent
            if referenced.contains(fileName) { return nil }
            return Self.parseRecordingFileName(fileName)
        }
    }

    func recover(notes: [MeetingNote]) -> MeetingRecoveryScanResult {
        let recoveredNotes = notes.map { note in
            let usableRecordingIDs = Set(
                note.effectiveAudioRecordings
                    .filter { hasUsableAudio(for: $0) }
                    .map(\.id)
            )
            return note.recoveredAfterInterruptedCapture(usableRecordingIDs: usableRecordingIDs)
        }

        let orphans = orphanedRecordingDescriptors(referencedBy: recoveredNotes)
        var usableOrphans = [OrphanedMeetingRecording]()
        var unusableOrphans = [OrphanedMeetingRecording]()
        for orphan in orphans {
            if hasUsableAudio(for: orphan) {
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
            recoverableOrphans: relinked.unrecoverable + unusableOrphans
        )
    }

    @discardableResult
    func discardOrphanedRecording(_ orphan: OrphanedMeetingRecording) -> Bool {
        guard Self.parseRecordingFileName(orphan.fileName) == orphan else { return false }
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

    @discardableResult
    func deleteRecordings(for note: MeetingNote, preserving referenced: Set<String> = []) -> Bool {
        var complete = true
        for recording in note.effectiveAudioRecordings where !referenced.contains(recording.fileName) {
            guard let descriptor = Self.parseRecordingFileName(recording.fileName),
                  descriptor.noteID == note.id, descriptor.recordingID == recording.id else {
                complete = false
                continue
            }
            guard fileManager.fileExists(atPath: fileURL(for: recording).path) else { continue }
            if !discardOrphanedRecording(descriptor) { complete = false }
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

actor MeetingAudioRecorder {
    private let fileURL: URL
    private let fileName: String
    private let recordingID: UUID
    private let source: MeetingCaptureSource
    private let createdAt: Date
    private let format: AVAudioFormat
    private var audioFile: AVAudioFile?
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
        self.audioFile = try AVAudioFile(forWriting: fileURL, settings: format.settings)
    }

    func markWriteInterrupted() {
        interruptedWrite = true
    }

    func append(_ chunk: AudioChunk, level: Double) throws {
        guard !didFinish, !interruptedWrite, let audioFile, chunk.frameCount > 0 else { return }
        let frameCount = chunk.frameCount
        guard frameCount <= chunk.samples.count, frameCount <= Int(UInt32.max),
              chunk.sampleRate == format.sampleRate,
              let buffer = AVAudioPCMBuffer(
                pcmFormat: format,
                frameCapacity: AVAudioFrameCount(frameCount)
              ),
              let channelData = buffer.floatChannelData?[0] else {
            interruptedWrite = true
            throw MeetingAudioStoreError.incompleteRecording
        }

        buffer.frameLength = AVAudioFrameCount(frameCount)
        chunk.samples.withUnsafeBufferPointer { samples in
            guard let baseAddress = samples.baseAddress else { return }
            channelData.update(from: baseAddress, count: frameCount)
        }
        do { try audioFile.write(from: buffer) }
        catch {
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
    }

    func finish(fallbackMetrics: AudioCaptureSessionMetrics?) -> MeetingAudioRecordingMetadata {
        didFinish = true
        audioFile = nil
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
        audioFile = nil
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
              range.lowerBound >= 0, range.upperBound.isFinite, range.upperBound > range.lowerBound,
              range.upperBound <= Double(file.length) / rate + 0.001 else {
            throw MeetingAudioStoreError.unsupportedAudioFormat
        }
        let first = Int64((range.lowerBound * rate).rounded(.down))
        let last = min(file.length, Int64((range.upperBound * rate).rounded(.up)))
        guard last > first, last - first <= Int64(UInt32.max) else { throw MeetingAudioStoreError.unsupportedAudioFormat }
        return (file, first..<last)
    }
}

@MainActor
final class MeetingExcerptPlayer: ObservableObject {
    typealias Start = (AVAudioFile, Range<Int64>, @escaping @Sendable () -> Void) throws -> () -> Void
    @Published private(set) var owner: UUID?
    private let store: MeetingAudioStore
    private let arbiter: VoiceSessionArbiter
    private let start: Start
    private var currentID: UUID?
    private var halt: (() -> Void)?

    init(store: MeetingAudioStore, arbiter: VoiceSessionArbiter, start: Start? = nil) {
        self.store = store
        self.arbiter = arbiter
        self.start = start ?? Self.playFile
        arbiter.beforeCapture = { [weak self] in self?.stop() }
    }

    func play(_ source: MeetingFollowUpSource, index: Int, note: MeetingNote, owner: UUID) throws {
        stop()
        guard arbiter.activeKind == nil, let excerpt = source.excerpt(at: index, in: note) else {
            throw MeetingAudioStoreError.unsupportedAudioFormat
        }
        let (file, frames) = try excerpt.open(in: store, note: note)
        let id = UUID()
        halt = try start(file, frames) { [weak self] in
            Task { @MainActor in
                guard let self, self.currentID == id else { return }
                self.stop()
            }
        }
        currentID = id
        self.owner = owner
    }

    func stop(owner: UUID? = nil) {
        guard owner == nil || self.owner == owner, let halt else { return }
        currentID = nil
        self.halt = nil
        self.owner = nil
        halt()
    }

    private static func playFile(_ file: AVAudioFile, frames: Range<Int64>,
                                 finished: @escaping @Sendable () -> Void) throws -> () -> Void {
        let engine = AVAudioEngine()
        let player = AVAudioPlayerNode()
        engine.attach(player)
        engine.connect(player, to: engine.mainMixerNode, format: file.processingFormat)
        try engine.start()
        player.scheduleSegment(file, startingFrame: frames.lowerBound, frameCount: AVAudioFrameCount(frames.count),
                               at: nil, completionCallbackType: .dataPlayedBack) { _ in finished() }
        player.play()
        return {
            player.stop()
            engine.stop()
        }
    }
}
