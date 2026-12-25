import AVFoundation
import AppKit
import CoreGraphics
import CoreMedia
import Foundation
import OSLog
import ScreenCaptureKit

private let systemAudioLogger = Logger(
    subsystem: Bundle.main.bundleIdentifier ?? "Cadence",
    category: "SystemAudio"
)

enum SystemAudioCaptureError: LocalizedError {
    case screenRecordingPermissionRequired
    case noDisplayAvailable(
        screenCount: Int,
        activeDisplayCount: UInt32,
        shareableDisplayCount: Int,
        applicationCount: Int
    )
    case audioOutputUnavailable

    var errorDescription: String? {
        switch self {
        case .screenRecordingPermissionRequired:
            return "Screen Recording permission is required to capture system audio."
        case let .noDisplayAvailable(screenCount, activeDisplayCount, shareableDisplayCount, applicationCount):
            return "Cadence could not find a display to attach system audio capture to. Diagnostics: NSScreen=\(screenCount), CoreGraphics active displays=\(activeDisplayCount), ScreenCaptureKit displays=\(shareableDisplayCount), apps=\(applicationCount)."
        case .audioOutputUnavailable:
            return "Cadence could not read system audio from the capture stream."
        }
    }
}

enum SystemAudioCaptureState: Equatable {
    case idle
    case starting
    case capturing
    case stopping
    case failed(String)

    var isCapturing: Bool {
        if case .capturing = self {
            return true
        }
        return false
    }

    var isCaptureBusy: Bool {
        self == .starting || self == .capturing || self == .stopping
    }
}

protocol SystemAudioCaptureServing: AnyObject {
    func startCapture(chunkHandler: @escaping @Sendable (AudioChunk, Double) -> Void) async throws
    func stopCapture() async -> AudioCaptureSessionMetrics
}

final class SystemAudioCaptureService: NSObject, SystemAudioCaptureServing, CaptureInterruptionObserving {
    private static let sampleRate = 16_000.0

    private let outputQueue = DispatchQueue(label: "com.darshshah.Cadence.system-audio")
    private let targetFormat = AVAudioFormat(
        commonFormat: .pcmFormatFloat32,
        sampleRate: sampleRate,
        channels: 1,
        interleaved: false
    )!

    // Read and write the following state on outputQueue, including while
    // waiting for shareable content and for an old stream to stop.
    private var acquisitionID: UUID?
    private var stream: SCStream?
    private var interrupted = false
    private var interruption: (@Sendable () -> Void)?
    private var converter: AVAudioConverter?
    private var chunkHandler: (@Sendable (AudioChunk, Double) -> Void)?
    private var startDate: Date?
    private var totalFrames = 0
    private var speechFrames = 0
    private var speechDetected = false
    private var peakLevel = 0.0

    func observeCaptureInterruption(_ handler: @escaping @Sendable () -> Void) {
        let missed = outputQueue.sync {
            guard stream != nil, !interrupted else { return true }
            interruption = handler
            return false
        }
        if missed { handler() }
    }

    private func interruptOnOutputQueue() {
        guard !interrupted else { return }
        interrupted = true
        chunkHandler = nil
        interruption?()
        interruption = nil
    }

    func startCapture(chunkHandler: @escaping @Sendable (AudioChunk, Double) -> Void) async throws {
        guard CGPreflightScreenCaptureAccess() else {
            throw SystemAudioCaptureError.screenRecordingPermissionRequired
        }

        try Task.checkCancellation()
        let owner = UUID()
        try outputQueue.sync {
            guard self.stream == nil, acquisitionID == nil else { throw CadenceError.dictationAlreadyRunning }
            acquisitionID = owner
        }
        defer {
            outputQueue.sync {
                if acquisitionID == owner { acquisitionID = nil }
            }
        }

        let content = try await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: false)
        try Task.checkCancellation()
        let screenCount = NSScreen.screens.count
        let activeDisplayCount = Self.activeDisplayCount()
        systemAudioLogger.info("System audio shareable content screens=\(screenCount, privacy: .public) activeDisplays=\(activeDisplayCount, privacy: .public) shareableDisplays=\(content.displays.count, privacy: .public) apps=\(content.applications.count, privacy: .public)")
        guard let display = content.displays.first else {
            throw SystemAudioCaptureError.noDisplayAvailable(
                screenCount: screenCount,
                activeDisplayCount: activeDisplayCount,
                shareableDisplayCount: content.displays.count,
                applicationCount: content.applications.count
            )
        }

        let currentBundleIdentifier = Bundle.main.bundleIdentifier
        let excludedApplications = content.applications.filter { application in
            application.bundleIdentifier == currentBundleIdentifier
        }
        let filter = SCContentFilter(
            display: display,
            excludingApplications: excludedApplications,
            exceptingWindows: []
        )

        let configuration = SCStreamConfiguration()
        configuration.capturesAudio = true
        configuration.sampleRate = Int(Self.sampleRate)
        configuration.channelCount = 1
        configuration.excludesCurrentProcessAudio = true
        configuration.width = max(display.width, 2)
        configuration.height = max(display.height, 2)
        configuration.queueDepth = 8
        configuration.showsCursor = false
        configuration.minimumFrameInterval = CMTime(value: 1, timescale: 1)

        let stream = SCStream(filter: filter, configuration: configuration, delegate: self)
        try stream.addStreamOutput(self, type: .audio, sampleHandlerQueue: outputQueue)
        do {
            try outputQueue.sync {
                guard acquisitionID == owner, self.stream == nil else { throw CancellationError() }
                resetMetrics()
                interrupted = false
                interruption = nil
                self.chunkHandler = chunkHandler
                startDate = Date()
                self.stream = stream
            }
            try Task.checkCancellation()
            try await stream.startCapture()
            try Task.checkCancellation()
            guard outputQueue.sync(execute: { acquisitionID == owner && self.stream === stream }) else {
                throw CancellationError()
            }
        } catch {
            _ = await stopCapture(only: stream)
            throw error
        }
        systemAudioLogger.info("System audio capture started displays=\(content.displays.count, privacy: .public) apps=\(content.applications.count, privacy: .public) excludedApps=\(excludedApplications.count, privacy: .public) sampleRate=\(Int(Self.sampleRate), privacy: .public) channels=1 queueDepth=8 excludesCurrentProcess=true")
    }

    @discardableResult
    func stopCapture() async -> AudioCaptureSessionMetrics {
        await stopCapture(only: nil)
    }

    private func stopCapture(only expected: SCStream?) async -> AudioCaptureSessionMetrics {
        // Freeze the retiring stream's counters before stopCapture can
        // suspend. A timeout may allow another recording to start.
        let (activeStream, metrics): (SCStream?, AudioCaptureSessionMetrics) = outputQueue.sync {
            if let expected, stream !== expected {
                // Startup lost ownership while suspended. Only its own
                // provisional stream may be retired by this callback.
                return (expected, .init(duration: 0, frameCount: 0, sampleRate: Self.sampleRate,
                                        speechDetected: false, speechFrameCount: 0, peakLevel: 0))
            }
            acquisitionID = nil
            let current = stream
            let metrics = AudioCaptureSessionMetrics(
                duration: Date().timeIntervalSince(startDate ?? Date()),
                frameCount: totalFrames,
                sampleRate: Self.sampleRate,
                speechDetected: speechDetected || totalFrames > 0,
                speechFrameCount: max(speechFrames, totalFrames),
                peakLevel: peakLevel
            )
            stream = nil
            converter = nil
            chunkHandler = nil
            startDate = nil
            interruption = nil
            interrupted = false
            resetMetrics()
            return (current, metrics)
        }

        if let activeStream {
            try? activeStream.removeStreamOutput(self, type: .audio)
            try? await activeStream.stopCapture()
            await drainOutputQueue()
        }

        systemAudioLogger.info("System audio capture stopped duration=\(metrics.duration, privacy: .public) frames=\(metrics.frameCount, privacy: .public)")
        return metrics
    }

    private func drainOutputQueue() async {
        await withCheckedContinuation { continuation in
            outputQueue.async {
                continuation.resume()
            }
        }
    }

    private func resetMetrics() {
        totalFrames = 0
        speechFrames = 0
        speechDetected = false
        peakLevel = 0
    }

    private static func activeDisplayCount() -> UInt32 {
        var count: UInt32 = 0
        CGGetActiveDisplayList(0, nil, &count)
        return count
    }

    private func handle(sampleBuffer: CMSampleBuffer) {
        guard !interrupted else { return }
        if sampleBuffer.isValid, CMSampleBufferGetNumSamples(sampleBuffer) == 0 { return }
        guard let chunk = Self.makeChunk(
            from: sampleBuffer,
            converter: &converter,
            targetFormat: targetFormat
        ) else {
            interruptOnOutputQueue()
            return
        }

        let level = Self.calculateLevel(for: chunk.samples)
        totalFrames += chunk.frameCount
        if level > 0.008 {
            speechDetected = true
            speechFrames += chunk.frameCount
        }
        peakLevel = max(peakLevel, level)
        chunkHandler?(chunk, level)
    }

    private static func makeChunk(
        from sampleBuffer: CMSampleBuffer,
        converter: inout AVAudioConverter?,
        targetFormat: AVAudioFormat
    ) -> AudioChunk? {
        guard sampleBuffer.isValid,
              CMSampleBufferDataIsReady(sampleBuffer),
              let formatDescription = CMSampleBufferGetFormatDescription(sampleBuffer) else {
            return nil
        }
        let sourceFormat = AVAudioFormat(cmAudioFormatDescription: formatDescription)

        let count = CMSampleBufferGetNumSamples(sampleBuffer)
        guard sourceFormat.sampleRate.isFinite, sourceFormat.sampleRate > 0, sourceFormat.channelCount > 0,
              count > 0, count <= Int(Int32.max) else { return nil }
        let frameCount = AVAudioFrameCount(count)
        guard let sourceBuffer = AVAudioPCMBuffer(pcmFormat: sourceFormat, frameCapacity: frameCount) else {
            return nil
        }

        sourceBuffer.frameLength = frameCount
        let copyStatus = CMSampleBufferCopyPCMDataIntoAudioBufferList(
            sampleBuffer,
            at: 0,
            frameCount: Int32(frameCount),
            into: sourceBuffer.mutableAudioBufferList
        )
        guard copyStatus == noErr else {
            return nil
        }

        if converter == nil || converter?.inputFormat != sourceFormat {
            converter = AVAudioConverter(from: sourceFormat, to: targetFormat)
        }

        guard let converter else {
            return nil
        }

        return convert(sourceBuffer, converter: converter, targetFormat: targetFormat)
    }

    private static func convert(
        _ buffer: AVAudioPCMBuffer,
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

    private static func calculateLevel(for samples: [Float]) -> Double {
        guard !samples.isEmpty else { return 0 }
        var sum: Float = 0
        for sample in samples {
            sum += sample * sample
        }
        return min(1, Double(sqrt(sum / Float(samples.count)) * 8))
    }
}

extension SystemAudioCaptureService: SCStreamOutput {
    func stream(_ stream: SCStream, didOutputSampleBuffer sampleBuffer: CMSampleBuffer, of type: SCStreamOutputType) {
        guard type == .audio, self.stream === stream else { return }
        handle(sampleBuffer: sampleBuffer)
    }
}

extension SystemAudioCaptureService: SCStreamDelegate {
    func stream(_ stream: SCStream, didStopWithError error: Error) {
        outputQueue.async { [weak self] in
            guard let self, self.stream === stream else { return }
            self.interruptOnOutputQueue()
        }
    }
}
