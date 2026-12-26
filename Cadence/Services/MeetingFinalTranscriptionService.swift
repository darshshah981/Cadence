import AVFoundation
import Foundation

final class MeetingFinalTranscriptionService {
    private let audioStore: MeetingAudioStore
    private let makeEngine: () -> TranscriptionEngine
    private let readChunkFrames: AVAudioFrameCount

    init(
        audioStore: MeetingAudioStore,
        makeEngine: @escaping () -> TranscriptionEngine = { WhisperKitTranscriptionEngine(startup: .savedMeeting) },
        readChunkFrames: AVAudioFrameCount = 16_000 * 30
    ) {
        self.audioStore = audioStore
        self.makeEngine = makeEngine
        self.readChunkFrames = readChunkFrames
    }

    func transcribe(
        recording: MeetingAudioRecordingMetadata,
        configuration: TranscriptionConfiguration,
        reusing drainedEngine: WhisperKitTranscriptionEngine? = nil
    ) async throws -> [TranscriptSegment] {
        try Task.checkCancellation()
        guard recording.hasAudioWriteGap != true else { throw MeetingAudioStoreError.incompleteRecording }
        guard let fileURL = audioStore.regularAudioURL(fileName: recording.fileName) else {
            throw MeetingAudioStoreError.missingRecording(recording.fileName)
        }

        // Always read and validate the saved CAF again. Only the prepared
        // recognizer survives a clean live drain, in a fresh audio session.
        let engine: TranscriptionEngine = drainedEngine ?? makeEngine()
        try await engine.updateConfiguration(configuration)
        try await engine.startSession()

        let metrics: AudioCaptureSessionMetrics
        let transcript: FinalTranscript
        do {
            metrics = try await appendRecordingAudio(fileURL: fileURL, recording: recording, engine: engine)
            try Task.checkCancellation()
            if let recognizer = engine as? WhisperKitTranscriptionEngine {
                transcript = try await recognizer.finishSession(metrics: metrics, savedMeeting: true)
            } else {
                transcript = try await engine.finishSession(metrics: metrics)
            }
            try Task.checkCancellation()
        } catch {
            await engine.cancelSession()
            throw error
        }
        let text = transcript.cleanedText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { return [] }

        var segment = TranscriptSegment(
            text: text,
            startTime: 0,
            endTime: metrics.duration,
            speaker: recording.sourceIsUnknown == true ? .unknown : speaker(for: recording.source),
            captureSource: recording.sourceIsUnknown == true ? nil : recording.source,
            origin: .final,
            recordingID: recording.id
        )
        if text.utf8.elementsEqual(transcript.cleanedText.utf8) { segment.audioWindows = transcript.audioWindows }
        return [segment]
    }

    private func appendRecordingAudio(
        fileURL: URL,
        recording: MeetingAudioRecordingMetadata,
        engine: TranscriptionEngine
    ) async throws -> AudioCaptureSessionMetrics {
        let audioFile = try AVAudioFile(forReading: fileURL)
        let format = audioFile.processingFormat

        let expected = audioFile.length
        guard format.channelCount == 1, format.sampleRate == 16_000, readChunkFrames > 0 else {
            throw MeetingAudioStoreError.unsupportedAudioFormat
        }
        guard expected > 0, expected >= Int64(recording.frameCount) else {
            throw MeetingAudioStoreError.incompleteRecording
        }
        let capacity = AVAudioFrameCount(min(expected, Int64(readChunkFrames)))
        guard let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: capacity) else {
            throw MeetingAudioStoreError.unsupportedAudioFormat
        }
        var totalFrames = 0
        while audioFile.framePosition < expected {
            try Task.checkCancellation()
            let position = audioFile.framePosition
            let framesToRead = AVAudioFrameCount(min(Int64(capacity), expected - position))
            try audioFile.read(into: buffer, frameCount: framesToRead)
            guard let channelData = buffer.floatChannelData?[0] else {
                throw MeetingAudioStoreError.unsupportedAudioFormat
            }
            let frameLength = Int(buffer.frameLength)
            guard frameLength > 0, audioFile.framePosition == position + Int64(frameLength) else {
                throw MeetingAudioStoreError.incompleteRecording
            }
            let samples = Array(UnsafeBufferPointer(start: channelData, count: frameLength))
            await engine.appendAudio(AudioChunk(samples: samples, frameCount: frameLength, sampleRate: format.sampleRate))
            totalFrames += frameLength
        }

        guard Int64(totalFrames) == expected, audioFile.length == expected else {
            throw MeetingAudioStoreError.incompleteRecording
        }
        let duration = Double(totalFrames) / format.sampleRate
        return AudioCaptureSessionMetrics(
            duration: duration,
            frameCount: totalFrames,
            sampleRate: format.sampleRate,
            speechDetected: recording.speechDetected || totalFrames > 0,
            speechFrameCount: max(recording.speechFrameCount, totalFrames),
            peakLevel: recording.peakLevel
        )
    }

    private func speaker(for source: MeetingCaptureSource) -> TranscriptSpeaker {
        switch source {
        case .systemAudio:
            return .systemAudio
        case .microphone:
            return .user
        case .microphoneAndSystemAudio:
            return .mixedAudio
        }
    }
}
