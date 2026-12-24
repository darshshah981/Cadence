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

/// One gate per capture. Buffered audio protects the start of a word,
/// but only live frames should drive the meter and preview pause timer.
final class SpeechOnsetGate {
    private static let threshold = 0.008
    private static let capacity = 6
    private var pending: [(AudioChunk, Double)] = []
    private(set) var firstAudioUptime: UInt64?
    private(set) var firstSignalUptime: UInt64?
    private(set) var speechFrames = 0

    init() { pending.reserveCapacity(Self.capacity) }

    func accept(_ chunk: AudioChunk, level: Double, emit: (AudioChunk, Double) -> Void) {
        guard chunk.frameCount > 0 else { return }
        if firstSignalUptime == nil {
            if firstAudioUptime == nil { firstAudioUptime = DispatchTime.now().uptimeNanoseconds }
            guard level >= Self.threshold else {
                var buffered = chunk
                buffered.isPreroll = true
                if pending.count == Self.capacity { pending.removeFirst() }
                pending.append((buffered, level))
                return
            }
            firstSignalUptime = DispatchTime.now().uptimeNanoseconds
            for (prior, priorLevel) in pending {
                speechFrames += prior.frameCount
                emit(prior, priorLevel)
            }
            pending.removeAll(keepingCapacity: true)
        }
        if level >= Self.threshold { speechFrames += chunk.frameCount }
        emit(chunk, level)
    }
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
    private var currentSampleRate = 16_000.0
    private var peakLevel = 0.0
    private var onset = SpeechOnsetGate()

    func startCapture(chunkHandler: @escaping @Sendable (AudioChunk, Double) -> Void) throws {
        let inputNode = engine.inputNode

        stopEngineIfNeeded()
        totalFrames = 0
        peakLevel = 0
        let gate = onset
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

            gate.accept(chunk, level: level, emit: chunkHandler)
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
        let gate = onset
        stopEngineIfNeeded()

        return AudioCaptureSessionMetrics(
            duration: duration,
            frameCount: totalFrames,
            sampleRate: currentSampleRate,
            speechDetected: gate.firstSignalUptime != nil,
            speechFrameCount: gate.speechFrames,
            peakLevel: peakLevel,
            firstAudioUptime: gate.firstAudioUptime,
            firstSignalUptime: gate.firstSignalUptime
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
        onset = SpeechOnsetGate()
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

    enum Submission { case accepted, overflow, stopped }

    /// Stop and a full queue must agree about the last accepted buffer.
    /// Hold the existing interruption lock only for the nonblocking yield.
    /// Never call the engine, UI or capture service under this lock.
    func submit(_ enqueue: () -> Bool) -> Submission {
        lock.withLock {
            guard !closed, !interrupted else { return .stopped }
            if enqueue() { return .accepted }
            interrupted = true
            return .overflow
        }
    }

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

/// Each recording owns an ordered audio queue and one replaceable meter
/// frame. A slow recognizer cannot hold up the display, and skipping a
/// stale level can never discard a word from the recognition queue.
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

    private let continuation: AsyncStream<Frame>.Continuation
    private let consumer: Task<Bool, Never>
    private let meter: AsyncStream<Frame>.Continuation
    private let meterConsumer: Task<Void, Never>

    init(
        engine: any TranscriptionEngine,
        onIngestedLevel: (@MainActor (Double) -> Void)? = nil,
        onFrame: @escaping @MainActor (AudioChunk, Double) -> Void
    ) {
        let (stream, continuation) = AsyncStream.makeStream(
            of: Frame.self, bufferingPolicy: .bufferingOldest(256)
        )
        self.continuation = continuation
        let levels = AsyncStream.makeStream(of: Frame.self, bufferingPolicy: .bufferingNewest(1))
        meter = levels.continuation
        let levelStream = levels.stream
        meterConsumer = Task {
            for await frame in levelStream {
                guard !Task.isCancelled else { return }
                onFrame(frame.chunk, frame.level)
            }
        }
        consumer = Task {
            for await frame in stream {
                guard !Task.isCancelled else { return false }
                await engine.appendAudio(frame.chunk)
                // Pause detection must see even a short syllable that
                // was replaced by a quieter frame in the meter queue.
                if !Task.isCancelled, !frame.chunk.isPreroll { onIngestedLevel?(frame.level) }
            }
            return !Task.isCancelled
        }
    }

    private let interruption = SpeechInterruption()
    private(set) var wasInterrupted = false

    func start(
        _ capture: any AudioCaptureServing,
        onInterruption: @escaping @MainActor (SpeechAudioStream) async -> Void
    ) throws {
        let requestStop: @Sendable () -> Void = { [weak self] in
            Task { @MainActor [weak self] in
                guard let self else { return }
                await onInterruption(self)
            }
        }
        try capture.startCapture { [continuation, meter, interruption] chunk, level in
            let frame = Frame(chunk: chunk, level: level)
            let result = interruption.submit {
                if case .enqueued = continuation.yield(frame) { return true }
                return false
            }
            switch result {
            case .accepted:
                if !chunk.isPreroll { meter.yield(frame) }
            case .overflow:
                // Seal the contiguous prefix. Interruption is already latched,
                // even if a manual Stop wins the race with requestStop.
                continuation.finish()
                meter.finish()
                requestStop()
            case .stopped: break
            }
        }
        (capture as? SpeechInterruptionObserving)?.observeSpeechInterruption { [interruption] in
            if interruption.signal() { requestStop() }
        }
    }

    func close(cancel: Bool) -> Task<Bool, Never> {
        wasInterrupted = interruption.close()
        meterConsumer.cancel()
        meter.finish()
        continuation.finish()
        if cancel { consumer.cancel() }
        return consumer
    }

    deinit {
        meterConsumer.cancel()
        meter.finish()
        continuation.finish()
    }
}
