import Foundation

/// Content-free milestones for local Compose responsiveness diagnostics.
/// They describe application work only; they never contain transcript, target,
/// provider configuration, or model output.
enum ScribePerformanceStage: String, CaseIterable, Codable, Sendable {
    case permissionsChecked
    case providerPreflightCompleted
    case transcriptionConfigured
    case targetPinned
    case listening
    case firstAudioFrame
    case firstWaveformUpdate
    case stopRequested
    case transcriptionFinished
    case generationStarted
    case reviewReady
    case insertionAttempted
}

enum ScribePerformanceTerminalOutcome: String, Codable, Sendable {
    case completed
    case cancelled
    case failed
}

struct ScribePerformanceStageTiming: Equatable, Codable, Sendable {
    let stage: ScribePerformanceStage
    /// Offset from `begin`, measured by an injected monotonic clock.
    let elapsedNanoseconds: UInt64
}

struct ScribePerformanceSample: Equatable, Codable, Sendable {
    let actionID: UUID
    let stages: [ScribePerformanceStageTiming]
    let terminalOutcome: ScribePerformanceTerminalOutcome
    let totalElapsedNanoseconds: UInt64
    // Audio callbacks and Canvas share system uptime, independent of the
    // injected clock used to order main-actor stages. Store durations only.
    var firstBufferNanoseconds: UInt64? = nil
    var signalToDrawingNanoseconds: UInt64? = nil
}

struct ScribePerformanceTimingSummary: Equatable, Sendable {
    let sampleCount: Int
    let p50Nanoseconds: UInt64?
    let p95Nanoseconds: UInt64?
}

/// Intervals within one recording. A retry with no recording cannot supply
/// the missing endpoint of an earlier action.
enum ScribePerformanceInterval: CaseIterable {
    case startup, firstBuffer, firstAudio, waveform, signalToDrawing, transcription, draftPreparation, stopToReview

    func duration(in sample: ScribePerformanceSample) -> UInt64? {
        func offset(_ stage: ScribePerformanceStage) -> UInt64? {
            sample.stages.first { $0.stage == stage }?.elapsedNanoseconds
        }
        if self == .startup { return offset(.listening) }
        if self == .firstBuffer { return sample.firstBufferNanoseconds }
        if self == .signalToDrawing { return sample.signalToDrawingNanoseconds }
        if self == .firstAudio || self == .waveform {
            let start = offset(self == .firstAudio ? .listening : .firstAudioFrame)
            let end = offset(self == .firstAudio ? .firstAudioFrame : .firstWaveformUpdate)
            guard let start, let end, end >= start else { return nil }
            return end - start
        }
        guard let stop = offset(.stopRequested) else { return nil }
        if self == .stopToReview {
            guard let review = offset(.reviewReady), review >= stop else { return nil }
            return review - stop
        }
        guard let transcript = offset(.transcriptionFinished), transcript >= stop else { return nil }
        if self == .transcription { return transcript - stop }
        guard let review = offset(.reviewReady), review >= transcript else { return nil }
        return review - transcript
    }
}
