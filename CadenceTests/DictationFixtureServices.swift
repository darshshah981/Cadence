import AppKit
import Foundation
@testable import Cadence

/// Shared by the hosted tests and the opt-in, signed, editor-only runner.
@MainActor
final class DictationHUDFake: DictationHUDPresenting {
    func update(with state: HUDState) {}
    func showDragTooltipIfEligible(successfulDictationCount: Int) {}
}

final class DictationHotkeyFake: HotkeyServing {
    var currentRecognitionDelay: UInt64?
    var onPress: ((HotkeyAction) -> Void)?
    var onRelease: ((HotkeyAction) -> Void)?
    var onQuickTap: ((HotkeyAction) -> Void)?
    var onDoublePress: ((HotkeyAction) -> Void)?
    var onAnyKeyPress: (() -> Void)?
    var onObservedKeyEvent: ((ObservedKeyEvent) -> Void)?
    var onDiagnosticsEvent: ((String, [String: String]) -> Void)?

    func updateBindings(_ bindings: [HotkeyBinding]) {}
    func setPaused(_ paused: Bool) {}
}

@MainActor
final class DictationPermissionsFake: DictationPermissionsServing {
    var microphoneGranted = true
    var accessibilityGranted = true
    var inputMonitoringGranted = true
    func snapshot() -> PermissionsSnapshot {
        .init(
            microphoneGranted: microphoneGranted, accessibilityGranted: accessibilityGranted,
            inputMonitoringGranted: inputMonitoringGranted, screenRecordingGranted: false
        )
    }
    func requestMicrophoneAccess() async -> Bool { microphoneGranted }
}

final class DictationAudioFake: AudioCaptureServing, CaptureInterruptionObserving {
    var firstAudioUptime: UInt64?
    var firstSignalUptime: UInt64?
    var duration: TimeInterval = 1
    var speechDetected = true
    var interrupt: (@Sendable () -> Void)?
    func observeCaptureInterruption(_ handler: @escaping @Sendable () -> Void) {
        interrupt = handler
    }

    private(set) var startCount = 0
    private(set) var stopCount = 0
    var handler: (@Sendable (AudioChunk, Double) -> Void)?
    func startCapture(chunkHandler: @escaping @Sendable (AudioChunk, Double) -> Void) throws {
        startCount += 1
        handler = chunkHandler
    }
    func emit(_ sample: Float) {
        handler?(.init(samples: [sample], frameCount: 1, sampleRate: 16_000), 0.1)
    }
    func stopCapture() -> AudioCaptureSessionMetrics {
        stopCount += 1
        let frames = Int(duration * 16_000)
        return .init(duration: duration, frameCount: frames, sampleRate: 16_000, speechDetected: speechDetected,
                     speechFrameCount: speechDetected ? frames : 0, peakLevel: speechDetected ? 0.5 : 0, firstAudioUptime: firstAudioUptime,
                     firstSignalUptime: firstSignalUptime)
    }
}

final class DictationEngineFake: TranscriptionEngine {
    private(set) var startCount = 0
    var transcript = "Keep this transcript"
    var failure: WhisperEngineError?
    func updateConfiguration(_ configuration: TranscriptionConfiguration) async throws {}
    func isPrepared() async -> Bool { true }
    private(set) var prepareCount = 0
    func prepare() async throws { prepareCount += 1 }
    var suspendFinish = false
    var finishContinuation: CheckedContinuation<Void, Never>?
    var suspendStart = false
    var startContinuation: CheckedContinuation<Void, Never>?
    var samples: [Float] = []
    var finishedSamples: [Float] = []
    var cancelCount = 0
    func startSession() async throws {
        startCount += 1
        samples = []
        if suspendStart { await withCheckedContinuation { startContinuation = $0 } }
    }
    var beforeAppend: (@Sendable () async -> Void)?
    var afterAppend: (@Sendable (Int) -> Void)?
    func appendAudio(_ chunk: AudioChunk) async {
        await beforeAppend?()
        await Task.yield()
        samples.append(contentsOf: chunk.samples)
        afterAppend?(samples.count)
    }
    var preview: PreviewTranscript?
    func previewTranscript() async -> PreviewTranscript? { preview }
    func finishSession(metrics: AudioCaptureSessionMetrics) async throws -> FinalTranscript {
        finishedSamples = samples
        let transcript = self.transcript
        let failure = self.failure
        if suspendFinish { await withCheckedContinuation { finishContinuation = $0 } }
        if let failure { throw failure }
        return .init(rawText: transcript, cleanedText: transcript, duration: 1)
    }
    func cancelSession() async { cancelCount += 1 }
    func statusSummary() async -> String { "ready" }
}

@MainActor
final class DictationFeedbackFake: FeedbackServing {
    var isActivationEnabled = false
    var isCompletionEnabled = false
    private(set) var completionCount = 0
    func playActivationSound() {}
    func playCompletionSound() { completionCount += 1 }
}
