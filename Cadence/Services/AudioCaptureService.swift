import AVFoundation
import CoreAudio
import Foundation

protocol AudioCaptureServing: AnyObject {
    func startCapture(chunkHandler: @escaping @Sendable (AudioChunk, Double) -> Void) throws
    func stopCapture() -> AudioCaptureSessionMetrics
}

// A capture reports lost input to its owner. Stopping is the owner’s decision.
protocol CaptureInterruptionObserving: AnyObject {
    func observeCaptureInterruption(_ handler: @escaping @Sendable () -> Void)
}

/// Evidence from successive 10 ms windows of the original 16 kHz input.
/// A click can be loud in one window. Broadband hiss has much more energy
/// in adjacent-sample differences than a voiced sound. Neither should
/// authorize recognition by itself, even after automatic gain.
private struct SpeechActivity {
    private var previous: Float = 0
    private var count = 0
    private var energy: Float = 0
    private var differences: Float = 0
    private var maximum: Float = 0
    /// A bounded 240 ms envelope in capture order. Unvoiced frames carry zero.
    private var recent = [Float](repeating: 0, count: 24)
    private var next = 0
    private(set) var detected = false
    private(set) var frames = 0

    mutating func observe(_ samples: [Float]) {
        for sample in samples {
            let value = sample.isFinite ? sample : 0
            let square = value * value
            let difference = value - previous
            previous = value
            energy += square
            differences += difference * difference
            maximum = max(maximum, square)
            count += 1
            guard count == 160 else { continue }
            // Reject DC, low mains hum, isolated spikes and uncorrelated noise.
            // Once speech is established the full stream, including fricatives
            // and pauses, is preserved. This is never a per-word audio filter.
            let voiced = energy > 0.000_057_6 && maximum < energy * 0.32
                && differences > energy * 0.000_85 && differences < energy * 1.1
            if voiced { frames += count }
            if !detected {
                recent[next] = voiced ? energy : 0
                next = (next + 1) % recent.count
                if voiced { detected = hasSpeechEnvelope() }
            }
            count = 0
            energy = 0
            differences = 0
            maximum = 0
        }
    }

    /// A fan or a sustained note can pass the frequency check. Look for
    /// movement in the 30 ms envelope, and count only windows within 14 dB
    /// of the recent peak so that one loud key and its decay cannot qualify.
    private func hasSpeechEnvelope() -> Bool {
        let floor = (recent.max() ?? 0) * 0.04
        var supported = 0
        var quiet = Float.greatestFiniteMagnitude
        var loud: Float = 0
        var older: Float = 0
        var previous: Float = 0
        for offset in recent.indices {
            let current = recent[(next + offset) % recent.count]
            guard current > 0 else {
                older = 0
                previous = 0
                continue
            }
            // A quiet opening syllable can establish a change in level
            // without counting as one of the six strong windows.
            if current > floor { supported += 1 }
            if older > 0 {
                let sum = older + previous + current
                quiet = min(quiet, sum)
                loud = max(loud, sum)
            }
            older = previous
            previous = current
        }
        return supported >= 6 && loud > 1.65 * quiet
    }
}

/// One gate per capture. Buffered audio protects the start of a word,
/// but only live frames should drive the meter and preview pause timer.
final class SpeechOnsetGate {
    private static let threshold = 0.008
    private static let leadingFrames = 12_800 // 800 ms at the converter's 16 kHz output.
    private var pending: [(AudioChunk, Double)] = []
    private var bufferedFrames = 0
    private let spokenInput: Bool
    private var activity = SpeechActivity()
    private(set) var firstAudioUptime: UInt64?
    private(set) var firstSignalUptime: UInt64?
    private(set) var speechFrames = 0

    init(spokenInput: Bool = false) {
        self.spokenInput = spokenInput
        pending.reserveCapacity(spokenInput ? 48 : 6)
    }

    func discardPreroll() {
        pending.removeAll(keepingCapacity: true)
        bufferedFrames = 0
    }

    func accept(_ chunk: AudioChunk, level: Double, emit: (AudioChunk, Double) -> Void) {
        guard chunk.frameCount > 0 else { return }
        if firstAudioUptime == nil { firstAudioUptime = DispatchTime.now().uptimeNanoseconds }
        if spokenInput {
            activity.observe(chunk.samples)
            speechFrames = activity.detected ? activity.frames : 0
        }
        if firstSignalUptime == nil {
            guard spokenInput ? activity.detected : level >= Self.threshold else {
                var buffered = chunk
                buffered.isPreroll = true
                pending.append((buffered, level))
                bufferedFrames += chunk.frameCount
                // Taps can be much shorter than requested. Keep a duration
                // instead of assuming six callbacks always span the first word.
                while let first = pending.first,
                      spokenInput ? (bufferedFrames - first.0.frameCount >= Self.leadingFrames || pending.count > 128)
                                  : pending.count > 6 {
                    bufferedFrames -= first.0.frameCount
                    pending.removeFirst()
                }
                return
            }
            firstSignalUptime = DispatchTime.now().uptimeNanoseconds
            for (prior, priorLevel) in pending {
                if !spokenInput { speechFrames += prior.frameCount }
                emit(prior, priorLevel)
            }
            discardPreroll()
        }
        if !spokenInput && level >= Self.threshold { speechFrames += chunk.frameCount }
        emit(chunk, level)
    }
}

/// A built-in speaker can feed its own playback back into the microphone.
/// Query route flags only. No screen recording, audio loopback or inspection
/// of other processes is needed to choose the microphone path.
struct SpokenInputRoute {
    let input: UInt32?
    let output: UInt32?
    let playing: UInt32?

    var builtInMicrophone: Bool { input == kAudioDeviceTransportTypeBuiltIn }

    var usesEchoCancellation: Bool {
        builtInMicrophone && output == kAudioDeviceTransportTypeBuiltIn && playing == 1
    }

    static func current() -> Self {
        func property(_ object: AudioObjectID, _ selector: AudioObjectPropertySelector) -> UInt32? {
            var address = AudioObjectPropertyAddress(mSelector: selector, mScope: kAudioObjectPropertyScopeGlobal,
                                                     mElement: kAudioObjectPropertyElementMain)
            var size = UInt32(MemoryLayout<UInt32>.size)
            var value: UInt32 = 0
            guard AudioObjectGetPropertyData(object, &address, 0, nil, &size, &value) == noErr,
                  size == MemoryLayout<UInt32>.size else { return nil }
            return value
        }

        let system = AudioObjectID(kAudioObjectSystemObject)
        let output = property(system, kAudioHardwarePropertyDefaultOutputDevice)
        let input = property(system, kAudioHardwarePropertyDefaultInputDevice)
        return Self(input: input.flatMap { property($0, kAudioDevicePropertyTransportType) },
                    output: output.flatMap { property($0, kAudioDevicePropertyTransportType) },
                    playing: output.flatMap { property($0, kAudioDevicePropertyDeviceIsRunningSomewhere) })
    }
}

/// A stopped voice-processing engine can still hold the built-in audio
/// device and starve a second engine of callbacks. The app's microphone
/// owners share one idle slot. The voice lease serializes checkout and
/// return. An active tap, converter or recording never enters the slot.
final class IdleMicrophoneEngine {
    private var idle: (engine: AVAudioEngine, voiceProcessing: Bool)?

    func take(voiceProcessing: Bool) -> AVAudioEngine? {
        // Drop an incompatible engine before opening the new input node.
        defer { idle = nil }
        guard idle?.voiceProcessing == voiceProcessing else { return nil }
        return idle?.engine
    }

    func store(_ engine: AVAudioEngine, voiceProcessing: Bool) {
        idle = (engine, voiceProcessing)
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
        private let onset: SpeechOnsetGate
        private let started = DispatchTime.now().uptimeNanoseconds
        private var totalFrames = 0
        private var peakLevel = 0.0
        private var closed = false
        private var interrupted = false
        private var interruption: (@Sendable () -> Void)?

        init(converter: AVAudioConverter, format: AVAudioFormat, spokenInput: Bool) {
            onset = SpeechOnsetGate(spokenInput: spokenInput)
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

        func finish(at stopped: UInt64) -> (metrics: AudioCaptureSessionMetrics, reusable: Bool) {
            let (metrics, handler, reusable) = lock.withLock {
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
                return (metrics, handler, !interrupted && totalFrames > 0 && peakLevel > 0)
            }
            // Stop may overtake the notification between unlocking and
            // delivery. The speech queue latches an interruption exactly once.
            handler?()
            return (metrics, reusable)
        }
    }

    // Meetings, rehearsal and raw audio diagnostics keep their existing input path.
    private let spokenInput: Bool
    private let idleEngine: IdleMicrophoneEngine

    init(spokenInput: Bool = false, idleEngine: IdleMicrophoneEngine = IdleMicrophoneEngine()) {
        self.spokenInput = spokenInput
        self.idleEngine = idleEngine
    }

    private var configurationObserver: NSObjectProtocol?
    private var active: (engine: AVAudioEngine, capture: Capture)?
    private let targetFormat = AVAudioFormat(
        commonFormat: .pcmFormatFloat32, sampleRate: 16_000, channels: 1, interleaved: false
    )!

    func observeCaptureInterruption(_ handler: @escaping @Sendable () -> Void) {
        guard let (engine, active) = active else { handler(); return }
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
        let route = spokenInput ? SpokenInputRoute.current() : nil
        let suppressPlayback = route?.usesEchoCancellation == true
        do {
            try autoreleasepool {
                try startEngine(route: route, voiceProcessing: suppressPlayback, chunkHandler: chunkHandler)
            }
        } catch {
            // A device may announce support but refuse to start the duplex
            // engine. Only fall back before a single input buffer was received.
            guard suppressPlayback, active == nil, !receivedAudioBeforeFailure else { throw error }
            try startEngine(route: route, voiceProcessing: false, chunkHandler: chunkHandler)
        }
    }

    private var receivedAudioBeforeFailure = false

    private func startEngine(
        route: SpokenInputRoute?, voiceProcessing: Bool,
        chunkHandler: @escaping @Sendable (AudioChunk, Double) -> Void
    ) throws {
        receivedAudioBeforeFailure = false
        let engine = idleEngine.take(voiceProcessing: voiceProcessing) ?? AVAudioEngine()
        let inputNode = engine.inputNode
        if voiceProcessing && !inputNode.isVoiceProcessingEnabled {
            try inputNode.setVoiceProcessingEnabled(true)
            inputNode.voiceProcessingOtherAudioDuckingConfiguration = .init(
                enableAdvancedDucking: false, duckingLevel: .min
            )
            inputNode.isVoiceProcessingAGCEnabled = false
        }
        let inputFormat = inputNode.outputFormat(forBus: 0)
        guard let converter = Self.inputConverter(
            from: inputFormat, to: targetFormat, spokenRoute: route
        ) else {
            throw CadenceError.audioInputUnavailable
        }
        let capture = Capture(converter: converter, format: targetFormat, spokenInput: spokenInput)
        active = (engine, capture)
        inputNode.installTap(onBus: 0, bufferSize: 1024, format: inputFormat) { buffer, _ in
            capture.process(buffer, emit: chunkHandler)
        }
        engine.prepare()
        do { try engine.start() } catch {
            // A partially started graph must never be reused by the next owner.
            capture.interrupt()
            receivedAudioBeforeFailure = stopCapture().frameCount > 0
            throw error
        }
    }

    func stopCapture() -> AudioCaptureSessionMetrics {
        guard let (engine, active) = active else {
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
        let (metrics, reusable) = active.finish(at: stopped)
        self.active = nil
        if reusable {
            idleEngine.store(engine, voiceProcessing: engine.inputNode.isVoiceProcessingEnabled)
        }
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

    static func inputConverter(
        from source: AVAudioFormat, to target: AVAudioFormat, spokenRoute: SpokenInputRoute?
    ) -> AVAudioConverter? {
        guard source.sampleRate.isFinite, source.sampleRate > 0, source.channelCount > 0,
              let converter = AVAudioConverter(from: source, to: target) else { return nil }
        if spokenRoute?.builtInMicrophone == true && source.channelCount > 1 {
            // The built-in mic can expose three channels even after voice
            // processing stops. Automatic mono conversion can choose silence
            // on both that route and the nine-channel voice unit. Never
            // mix the speaker reference channels into recognition.
            guard target.channelCount == 1 else { return nil }
            converter.channelMap = [0]
            guard converter.channelMap == [0] else { return nil }
        }
        return converter
    }

    static func makeChunk(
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
