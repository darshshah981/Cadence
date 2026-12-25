import AVFoundation
import Foundation

protocol AudioCaptureServing: AnyObject {
    func startCapture(chunkHandler: @escaping @Sendable (AudioChunk, Double) -> Void) throws
    func stopCapture() -> AudioCaptureSessionMetrics
}

// A capture reports lost input to its owner. Stopping is the owner’s decision.
protocol CaptureInterruptionObserving: AnyObject {
    func observeCaptureInterruption(_ handler: @escaping @Sendable () -> Void)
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

    func discardPreroll() { pending.removeAll() }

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

final class AudioCaptureService: AudioCaptureServing, CaptureInterruptionObserving {
    /// A tap can still be returning as the engine stops. It owns its
    /// converter, onset buffer, counters and interruption callback for life.
    /// Neither a late buffer nor an old notification can touch a new run.
    private final class Capture: @unchecked Sendable {
        private let lock = NSLock()
        private let converter: AVAudioConverter
        private let format: AVAudioFormat
        private let onset = SpeechOnsetGate()
        private let started = DispatchTime.now().uptimeNanoseconds
        private var totalFrames = 0
        private var peakLevel = 0.0
        private var closed = false
        private var interrupted = false
        private var interruption: (@Sendable () -> Void)?

        init(converter: AVAudioConverter, format: AVAudioFormat) {
            self.converter = converter
            self.format = format
        }

        func observe(_ handler: @escaping @Sendable () -> Void) {
            let missed = lock.withLock {
                guard !closed else { return false }
                interruption = handler
                return interrupted
            }
            if missed { handler() }
        }

        func interrupt() {
            let handler = lock.withLock { () -> (@Sendable () -> Void)? in
                guard !closed, !interrupted else { return nil }
                interrupted = true
                return interruption
            }
            handler?()
        }

        func process(_ buffer: AVAudioPCMBuffer, emit: (AudioChunk, Double) -> Void) {
            guard buffer.frameLength > 0 else { return }
            let failure = lock.withLock { () -> (@Sendable () -> Void)? in
                guard !closed, !interrupted else { return nil }
                guard let chunk = AudioCaptureService.makeChunk(
                    from: buffer, converter: converter, targetFormat: format
                ) else {
                    // A missing buffer makes the stream discontinuous. A
                    // speech owner may offer the contiguous prefix for review.
                    interrupted = true
                    return interruption
                }
                let level = AudioCaptureService.calculateLevel(for: chunk.samples)
                peakLevel = max(peakLevel, level)
                totalFrames += chunk.frameCount
                onset.accept(chunk, level: level, emit: emit)
                return nil
            }
            failure?()
        }

        func finish(at stopped: UInt64) -> AudioCaptureSessionMetrics {
            let (metrics, handler) = lock.withLock {
                closed = true
                onset.discardPreroll()
                let metrics = AudioCaptureSessionMetrics(
                    duration: stopped >= started ? Double(stopped - started) / 1_000_000_000 : 0,
                    frameCount: totalFrames, sampleRate: format.sampleRate,
                    speechDetected: onset.firstSignalUptime != nil, speechFrameCount: onset.speechFrames,
                    peakLevel: peakLevel, firstAudioUptime: onset.firstAudioUptime,
                    firstSignalUptime: onset.firstSignalUptime
                )
                let handler = interrupted ? interruption : nil
                interruption = nil
                return (metrics, handler)
            }
            // Stop may overtake the notification between unlocking and
            // delivery. The speech queue latches an interruption exactly once.
            handler?()
            return metrics
        }
    }

    private var configurationObserver: NSObjectProtocol?
    private var active: Capture?
    private let engine = AVAudioEngine()
    private let targetFormat = AVAudioFormat(
        commonFormat: .pcmFormatFloat32, sampleRate: 16_000, channels: 1, interleaved: false
    )!

    func observeCaptureInterruption(_ handler: @escaping @Sendable () -> Void) {
        guard let active else { handler(); return }
        if let configurationObserver { NotificationCenter.default.removeObserver(configurationObserver) }
        active.observe(handler)
        configurationObserver = NotificationCenter.default.addObserver(
            forName: .AVAudioEngineConfigurationChange, object: engine, queue: nil
        ) { [weak active] _ in active?.interrupt() }
        if !engine.isRunning { active.interrupt() }
    }

    deinit {
        if let configurationObserver { NotificationCenter.default.removeObserver(configurationObserver) }
    }

    func startCapture(chunkHandler: @escaping @Sendable (AudioChunk, Double) -> Void) throws {
        guard active == nil else { throw CadenceError.dictationAlreadyRunning }
        let inputNode = engine.inputNode
        let inputFormat = inputNode.outputFormat(forBus: 0)
        guard inputFormat.sampleRate.isFinite, inputFormat.sampleRate > 0, inputFormat.channelCount > 0,
              let converter = AVAudioConverter(from: inputFormat, to: targetFormat) else {
            throw CadenceError.audioInputUnavailable
        }
        let capture = Capture(converter: converter, format: targetFormat)
        active = capture
        inputNode.installTap(onBus: 0, bufferSize: 1024, format: inputFormat) { buffer, _ in
            capture.process(buffer, emit: chunkHandler)
        }
        engine.prepare()
        do { try engine.start() } catch {
            _ = stopCapture()
            throw error
        }
    }

    func stopCapture() -> AudioCaptureSessionMetrics {
        guard let active else {
            return .init(duration: 0, frameCount: 0, sampleRate: targetFormat.sampleRate,
                         speechDetected: false, speechFrameCount: 0, peakLevel: 0)
        }
        let stopped = DispatchTime.now().uptimeNanoseconds
        if let configurationObserver {
            NotificationCenter.default.removeObserver(configurationObserver)
            self.configurationObserver = nil
        }
        if !engine.isRunning { active.interrupt() }
        engine.inputNode.removeTap(onBus: 0)
        if engine.isRunning { engine.stop() }
        let metrics = active.finish(at: stopped)
        self.active = nil
        return metrics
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
        let frames = Double(buffer.frameLength) * targetFormat.sampleRate / buffer.format.sampleRate
        guard frames.isFinite, frames > 0, frames <= Double(UInt32.max - 16) else { return nil }
        let capacity = AVAudioFrameCount(frames) + 16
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

/// Each capture owns a fixed ring. Wake on the first pending frame, never
/// wait to fill a batch. Stop and the first rejected frame share one lock.
private final class SpeechAudioQueue: @unchecked Sendable {
    struct Frame: Sendable {
        let chunk: AudioChunk
        let level: Double
    }

    enum Submission { case accepted, overflow, stopped }
    private let lock = NSLock()
    private var interrupted = false
    private var closed = false
    private var slots = [Frame?](repeating: nil, count: 256)
    private var head = 0
    private var count = 0
    private let wake: AsyncStream<Void>.Continuation

    init(wake: AsyncStream<Void>.Continuation) { self.wake = wake }

    func submit(_ frame: Frame) -> Submission {
        lock.withLock {
            guard !closed, !interrupted else { return .stopped }
            guard count < slots.count else {
                interrupted = true
                return .overflow
            }
            slots[(head + count) % slots.count] = frame
            count += 1
            if count == 1 { wake.yield(()) }
            return .accepted
        }
    }

    /// The consumer owns the scratch array. Release prior samples outside
    /// the lock and take at most sixteen references from the producer.
    func take(into frames: inout [Frame]) -> Bool {
        frames.removeAll(keepingCapacity: true)
        return lock.withLock {
            guard count > 0 else { return false }
            for _ in 0..<min(16, count) {
                frames.append(slots[head]!)
                slots[head] = nil
                head = (head + 1) % slots.count
                count -= 1
            }
            return true
        }
    }

    func releaseBuffers() {
        // A capture service can retain a callback after cancellation.
        // Detach the storage under lock, then release its samples outside.
        var released = [Frame?]()
        lock.withLock {
            closed = true
            count = 0
            swap(&released, &slots)
        }
        withExtendedLifetime(released) {}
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
    private typealias Frame = SpeechAudioQueue.Frame

    enum Failure: LocalizedError {
        case overflow

        var errorDescription: String? { "Audio capture fell behind. Please record again." }
    }

    private let queue: SpeechAudioQueue
    private let continuation: AsyncStream<Void>.Continuation
    private let consumer: Task<Bool, Never>
    private let meter: AsyncStream<Frame>.Continuation
    private let meterConsumer: Task<Void, Never>

    init(
        engine: any TranscriptionEngine,
        onIngestedLevel: (@MainActor (Double) -> Void)? = nil,
        onFrame: @escaping @MainActor (AudioChunk, Double) -> Void
    ) {
        let (stream, continuation) = AsyncStream.makeStream(of: Void.self, bufferingPolicy: .bufferingNewest(1))
        self.continuation = continuation
        let queue = SpeechAudioQueue(wake: continuation)
        self.queue = queue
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
            defer { queue.releaseBuffers() }
            var batch = [Frame]()
            batch.reserveCapacity(16)
            for await _ in stream {
                while !Task.isCancelled, queue.take(into: &batch) {
                    if batch.count == 1 {
                        await engine.appendAudio(batch[0].chunk)
                    } else {
                        await engine.appendQueuedAudio(batch.map(\.chunk))
                    }
                    guard !Task.isCancelled else { return false }
                    if let onIngestedLevel {
                        for frame in batch where !frame.chunk.isPreroll { onIngestedLevel(frame.level) }
                    }
                }
            }
            return !Task.isCancelled
        }
    }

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
        try capture.startCapture { [continuation, meter, queue] chunk, level in
            let frame = Frame(chunk: chunk, level: level)
            switch queue.submit(frame) {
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
        (capture as? CaptureInterruptionObserving)?.observeCaptureInterruption { [queue] in
            if queue.signal() { requestStop() }
        }
    }

    func close(cancel: Bool) -> Task<Bool, Never> {
        wasInterrupted = queue.close()
        meterConsumer.cancel()
        meter.finish()
        continuation.finish()
        if cancel { consumer.cancel() }
        return consumer
    }

    deinit {
        _ = queue.close()
        meterConsumer.cancel()
        meter.finish()
        continuation.finish()
    }
}
