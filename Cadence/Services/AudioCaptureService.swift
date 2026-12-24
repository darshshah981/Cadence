import AVFoundation
import Foundation

protocol AudioCaptureServing: AnyObject {
    func startCapture(chunkHandler: @escaping @Sendable (AudioChunk, Double) -> Void) throws
    func stopCapture() -> AudioCaptureSessionMetrics
}

// Only dictation and Compose subscribe. Meeting capture owns its own lifecycle.
protocol SpeechInterruptionObserving: AnyObject {
    func observeSpeechInterruption(_ handler: @escaping @Sendable () -> Void)
}

final class AudioCaptureService: AudioCaptureServing, SpeechInterruptionObserving {
    private var configurationObserver: NSObjectProtocol?
    private var interruption: (@Sendable () -> Void)?

    func observeSpeechInterruption(_ handler: @escaping @Sendable () -> Void) {
        interruption = handler
        configurationObserver = NotificationCenter.default.addObserver(
            forName: .AVAudioEngineConfigurationChange, object: engine, queue: nil
        ) { _ in handler() }
        // Cover a stop between engine.start() and registration.
        if !engine.isRunning { handler() }
    }

    deinit {
        if let configurationObserver { NotificationCenter.default.removeObserver(configurationObserver) }
    }

    private static let speechLevelThreshold = 0.008
    private static let prerollChunkLimit = 6

    private let engine = AVAudioEngine()
    private var converter: AVAudioConverter?
    private let targetFormat = AVAudioFormat(
        commonFormat: .pcmFormatFloat32,
        sampleRate: 16_000,
        channels: 1,
        interleaved: false
    )!
    private var startDate: Date?
    private var totalFrames = 0
    private var speechFrames = 0
    private var currentSampleRate = 16_000.0
    private var speechDetected = false
    private var peakLevel = 0.0
    private var prerollChunks = [AudioChunk]()

    func startCapture(chunkHandler: @escaping @Sendable (AudioChunk, Double) -> Void) throws {
        let inputNode = engine.inputNode

        stopEngineIfNeeded()
        totalFrames = 0
        speechFrames = 0
        speechDetected = false
        peakLevel = 0
        prerollChunks.removeAll(keepingCapacity: true)
        startDate = Date()

        let inputFormat = inputNode.outputFormat(forBus: 0)
        currentSampleRate = targetFormat.sampleRate
        guard inputFormat.sampleRate > 0, inputFormat.channelCount > 0,
              let newConverter = AVAudioConverter(from: inputFormat, to: targetFormat) else {
            throw CadenceError.audioInputUnavailable
        }
        converter = newConverter

        inputNode.removeTap(onBus: 0)
        inputNode.installTap(onBus: 0, bufferSize: 1024, format: inputFormat) { buffer, _ in
            guard let converter = self.converter,
                  let chunk = Self.makeChunk(from: buffer, converter: converter, targetFormat: self.targetFormat) else {
                return
            }
            let level = Self.calculateLevel(for: chunk.samples)
            self.peakLevel = max(self.peakLevel, level)
            self.totalFrames += chunk.frameCount

            if level >= Self.speechLevelThreshold {
                if !self.speechDetected {
                    self.speechDetected = true
                    for prerollChunk in self.prerollChunks {
                        chunkHandler(prerollChunk, level)
                        self.speechFrames += prerollChunk.frameCount
                    }
                    self.prerollChunks.removeAll(keepingCapacity: true)
                }

                self.speechFrames += chunk.frameCount
                chunkHandler(chunk, level)
            } else if self.speechDetected {
                chunkHandler(chunk, level)
            } else {
                self.prerollChunks.append(chunk)
                if self.prerollChunks.count > Self.prerollChunkLimit {
                    self.prerollChunks.removeFirst(self.prerollChunks.count - Self.prerollChunkLimit)
                }
            }
        }

        engine.prepare()
        do { try engine.start() } catch {
            stopEngineIfNeeded()
            throw error
        }
    }

    func stopCapture() -> AudioCaptureSessionMetrics {
        if let interruption, !engine.isRunning { interruption() }
        let duration = Date().timeIntervalSince(startDate ?? Date())
        stopEngineIfNeeded()

        return AudioCaptureSessionMetrics(
            duration: duration,
            frameCount: totalFrames,
            sampleRate: currentSampleRate,
            speechDetected: speechDetected,
            speechFrameCount: speechFrames,
            peakLevel: peakLevel
        )
    }

    private func stopEngineIfNeeded() {
        if let configurationObserver {
            NotificationCenter.default.removeObserver(configurationObserver)
            self.configurationObserver = nil
        }
        interruption = nil
        engine.inputNode.removeTap(onBus: 0)
        converter = nil
        prerollChunks.removeAll(keepingCapacity: true)
        if engine.isRunning {
            engine.stop()
        }
    }

    private static func calculateLevel(for samples: [Float]) -> Double {
        guard !samples.isEmpty else {
            return 0
        }

        var sum: Float = 0
        for sample in samples {
            sum += sample * sample
        }

        return min(1, Double(sqrt(sum / Float(samples.count)) * 8))
    }

    private static func makeChunk(
        from buffer: AVAudioPCMBuffer,
        converter: AVAudioConverter,
        targetFormat: AVAudioFormat
    ) -> AudioChunk? {
        let capacity = AVAudioFrameCount(Double(buffer.frameLength) * targetFormat.sampleRate / buffer.format.sampleRate) + 16
        guard let convertedBuffer = AVAudioPCMBuffer(pcmFormat: targetFormat, frameCapacity: capacity) else {
            return nil
        }

        var error: NSError?
        var didProvideInput = false

        let status = converter.convert(to: convertedBuffer, error: &error) { _, outStatus in
            if didProvideInput {
                outStatus.pointee = .noDataNow
                return nil
            }

            didProvideInput = true
            outStatus.pointee = .haveData
            return buffer
        }

        guard error == nil, status != .error, let channelData = convertedBuffer.floatChannelData?[0] else {
            return nil
        }

        let frameLength = Int(convertedBuffer.frameLength)
        let samples = Array(UnsafeBufferPointer(start: channelData, count: frameLength))

        return AudioChunk(samples: samples, frameCount: frameLength, sampleRate: targetFormat.sampleRate)
    }
}

// The engine posts on an internal queue. Record the interruption synchronously
// so a key release already waiting on MainActor cannot commit partial speech.
private final class SpeechInterruption: @unchecked Sendable {
    private let lock = NSLock()
    private var interrupted = false
    private var closed = false

    func signal() -> Bool {
        lock.withLock {
            guard !closed, !interrupted else { return false }
            interrupted = true
            return true
        }
    }

    func close() -> Bool {
        lock.withLock {
            closed = true
            return interrupted
        }
    }
}

/// One bounded FIFO per recording. Only the continuation crosses into the
/// microphone callback. A late callback cannot write into a successor session.
@MainActor
final class SpeechAudioStream {
    private struct Frame: Sendable {
        let chunk: AudioChunk
        let level: Double
    }

    enum Failure: LocalizedError {
        case overflow

        var errorDescription: String? { "Audio capture fell behind. Please record again." }
    }

    private let continuation: AsyncThrowingStream<Frame, Error>.Continuation
    private let consumer: Task<Bool, Never>

    init(
        engine: any TranscriptionEngine,
        onFrame: @escaping @MainActor (AudioChunk, Double) -> Void
    ) {
        let (stream, continuation) = AsyncThrowingStream.makeStream(
            of: Frame.self, bufferingPolicy: .bufferingOldest(256)
        )
        self.continuation = continuation
        consumer = Task {
            do {
                for try await frame in stream {
                    guard !Task.isCancelled else { return false }
                    onFrame(frame.chunk, frame.level)
                    await engine.appendAudio(frame.chunk)
                }
                return !Task.isCancelled
            } catch {
                return false
            }
        }
    }

    private let interruption = SpeechInterruption()
    private(set) var wasInterrupted = false

    func start(
        _ capture: any AudioCaptureServing,
        onInterruption: @escaping @MainActor (SpeechAudioStream) async -> Void
    ) throws {
        try capture.startCapture { [continuation] chunk, level in
            if case .dropped = continuation.yield(Frame(chunk: chunk, level: level)) {
                // Never finalize incomplete speech. A missing word may invert
                // meaning or turn the end of a sentence into a voice command.
                continuation.finish(throwing: Failure.overflow)
            }
        }
        (capture as? SpeechInterruptionObserving)?.observeSpeechInterruption { [weak self, interruption] in
            guard interruption.signal() else { return }
            Task { @MainActor [weak self] in
                guard let self else { return }
                await onInterruption(self)
            }
        }
    }

    func close(cancel: Bool) -> Task<Bool, Never> {
        wasInterrupted = interruption.close()
        continuation.finish()
        if cancel { consumer.cancel() }
        return consumer
    }

    deinit {
        continuation.finish()
    }
}
