import Combine
import Foundation
import OSLog

private let scribePerformanceRecorderLogger = Logger(
    subsystem: Bundle.main.bundleIdentifier ?? "Cadence",
    category: "ScribePerformanceRecorder"
)

/// A monotonic measurement seam. It is deliberately independent of wall-clock
/// time so tests can control it and samples reveal no time-of-day information.
protocol ScribePerformanceClock: Sendable {
    func nowNanoseconds() -> UInt64
}

struct SystemScribePerformanceClock: ScribePerformanceClock {
    private let clock = ContinuousClock()
    private let origin: ContinuousClock.Instant

    init() { origin = clock.now }

    func nowNanoseconds() -> UInt64 {
        let components = origin.duration(to: clock.now).components
        let seconds = max(0, components.seconds)
        let attoseconds = max(0, components.attoseconds)
        return UInt64(seconds) * 1_000_000_000 + UInt64(attoseconds / 1_000_000_000)
    }
}

/// An explicit developer/test destination. Production callers receive no
/// persistence, analytics, logging, or network behavior from this protocol.
@MainActor
protocol ScribePerformanceSampleSink: AnyObject {
    func record(_ sample: ScribePerformanceSample)
}

@MainActor
final class ScribePerformanceSampleBuffer: ObservableObject, ScribePerformanceSampleSink {
    @Published private(set) var samples: [ScribePerformanceSample] = []
    private let maximumSamples: Int

    init(maximumSamples: Int = 200) {
        self.maximumSamples = max(1, maximumSamples)
    }

    func record(_ sample: ScribePerformanceSample) {
        samples.append(sample)
        if samples.count > maximumSamples {
            samples.removeFirst(samples.count - maximumSamples)
        }
    }

    func clear() { samples.removeAll() }

    func timing(for interval: ScribePerformanceInterval) -> ScribePerformanceTimingSummary {
        ScribePerformanceTimingSummary.summarize(samples.compactMap { interval.duration(in: $0) })
    }

    func summary() -> ScribePerformanceTimingSummary {
        ScribePerformanceTimingSummary.summarize(samples.map(\.totalElapsedNanoseconds))
    }

}

extension ScribePerformanceTimingSummary {
    static func summarize(_ durations: [UInt64]) -> ScribePerformanceTimingSummary {
        let totals = durations.sorted()
        guard !totals.isEmpty else {
            return .init(sampleCount: 0, p50Nanoseconds: nil, p95Nanoseconds: nil)
        }
        func percentile(_ fraction: Double) -> UInt64 {
            totals[min(totals.count - 1, Int(ceil(Double(totals.count) * fraction)) - 1)]
        }
        return .init(sampleCount: totals.count, p50Nanoseconds: percentile(0.5), p95Nanoseconds: percentile(0.95))
    }
}

/// Records action-local timing samples when an explicit sink is supplied.
/// A recorder with no sink is a no-op. These measurements are a verification
/// seam, not evidence that a performance target or user-visible improvement met.
@MainActor
final class ScribePerformanceRecorder {
    private struct ActiveAction {
        let startedAt: UInt64
        let acceptedUptime = DispatchTime.now().uptimeNanoseconds
        let drawing = LiveWaveformDrawing()
        var firstBuffer: UInt64?
        var signalToDrawing: UInt64?
        var lastStageIndex = -1
        var timings: [ScribePerformanceStageTiming] = []
    }

    private let clock: any ScribePerformanceClock
    private weak var sink: (any ScribePerformanceSampleSink)?
    private var activeActions: [UUID: ActiveAction] = [:]

    init(
        clock: any ScribePerformanceClock = SystemScribePerformanceClock(),
        sink: (any ScribePerformanceSampleSink)? = nil
    ) {
        self.clock = clock
        self.sink = sink
    }

    var isEnabled: Bool { sink != nil }

    func begin(actionID: UUID) {
        guard isEnabled else { return }
        // Compose owns one acquisition at a time. Preserve an interrupted
        // action as cancellation instead of retaining timing state that a
        // later callback could contaminate.
        if activeActions[actionID] != nil { return }
        if let previousActionID = activeActions.keys.first {
            finish(actionID: previousActionID, outcome: .cancelled)
        }
        activeActions[actionID] = ActiveAction(startedAt: clock.nowNanoseconds())
    }

    func mark(_ stage: ScribePerformanceStage, actionID: UUID) {
        guard var active = activeActions[actionID],
              let stageIndex = ScribePerformanceStage.allCases.firstIndex(of: stage),
              stageIndex > active.lastStageIndex else {
            return
        }
        active.timings.append(.init(stage: stage, elapsedNanoseconds: elapsed(since: active.startedAt)))
        active.lastStageIndex = stageIndex
        activeActions[actionID] = active
    }

    func drawing(for actionID: UUID) -> LiveWaveformDrawing? {
        activeActions[actionID]?.drawing
    }

    func recordCapture(_ metrics: AudioCaptureSessionMetrics, actionID: UUID) {
        guard var active = activeActions[actionID] else { return }
        if let first = metrics.firstAudioUptime, first >= active.acceptedUptime {
            active.firstBuffer = first - active.acceptedUptime
        }
        active.signalToDrawing = active.drawing.elapsed(since: metrics.firstSignalUptime)
        activeActions[actionID] = active
    }

    func finish(actionID: UUID, outcome: ScribePerformanceTerminalOutcome) {
        guard let active = activeActions.removeValue(forKey: actionID) else { return }
        guard let sink else { return }
        sink.record(.init(actionID: actionID, stages: active.timings, terminalOutcome: outcome,
                          totalElapsedNanoseconds: elapsed(since: active.startedAt),
                          firstBufferNanoseconds: active.firstBuffer,
                          signalToDrawingNanoseconds: active.signalToDrawing))
    }

    func elapsedNanoseconds(for stage: ScribePerformanceStage, actionID: UUID) -> UInt64? {
        activeActions[actionID]?.timings.first(where: { $0.stage == stage })?.elapsedNanoseconds
    }

    func cancel(actionID: UUID) {
        finish(actionID: actionID, outcome: .cancelled)
    }

    private func elapsed(since start: UInt64) -> UInt64 {
        let now = clock.nowNanoseconds()
        if now < start {
            scribePerformanceRecorderLogger.debug("Ignoring monotonic clock regression in content-free timing sample")
            return 0
        }
        return now - start
    }
}

/// One ordinary dictation after Stop. No transcript, app, wall time,
/// session identifier or exact recording duration enters this buffer.
struct DictationStopTiming: Sendable {
    enum Outcome: CaseIterable, Sendable {
        case cursorConfirmed, unverified, clipboard, command, failed, cancelled
    }

    var outcome: Outcome = .cancelled
    var readyShortRecording = false
    var stablePrefixRetained: Bool?
    var reusedPreview: Bool?
    /// Keep phase durations only. The event timestamp and the callback's
    /// uptime never enter the bounded buffer or a diagnostics export.
    struct Shortcut: Sendable {
        let recognition: UInt64
        let dispatch: UInt64

        func through(_ duration: UInt64?) -> UInt64? {
            guard let duration, dispatch <= UInt64.max - recognition,
                  duration <= UInt64.max - recognition - dispatch else { return nil }
            return recognition + dispatch + duration
        }
    }

    var startShortcut: Shortcut?
    var stopShortcut: Shortcut?
    var recordingRequest: UInt64?
    var captureStarted: UInt64?
    var firstAudio: UInt64?
    var signalToMeter: UInt64?
    var signalToDrawing: UInt64?

    mutating func recordStartup(accepted: UInt64, started: UInt64, meter: UInt64?,
                                metrics: AudioCaptureSessionMetrics, drawing: LiveWaveformDrawing? = nil) {
        signalToDrawing = drawing?.elapsed(since: metrics.firstSignalUptime)
        if started >= accepted { captureStarted = started - accepted }
        if let first = metrics.firstAudioUptime, first >= accepted { firstAudio = first - accepted }
        if let signal = metrics.firstSignalUptime, let meter, meter >= signal {
            signalToMeter = meter - signal
        }
    }

    var drained: UInt64?
    var engineStart: UInt64?
    var formatted: UInt64?
    var transcript: UInt64?
    var deliveryStart: UInt64?
    var postingFinished: UInt64?
    var cursorObserved: UInt64?
    var delivered: UInt64?

    enum Interval: CaseIterable {
        case shortcutToRecordingRequest, recordingRequest, captureStarted, firstAudio, signalToMeter, signalToDrawing
        case shortcutStopToCursor
        case drain, recognition, transcription, formatting, preparation, posting, finalCursorWait, delivery, stopToCursor, readyShortStopToCursor

        func duration(in sample: DictationStopTiming) -> UInt64? {
            switch self {
            case .shortcutToRecordingRequest: return sample.startShortcut?.through(sample.recordingRequest)
            case .recordingRequest: return sample.recordingRequest
            case .shortcutStopToCursor:
                guard sample.outcome == .cursorConfirmed else { return nil }
                return sample.stopShortcut?.through(sample.cursorObserved)
            case .captureStarted: return sample.captureStarted
            case .firstAudio: return sample.firstAudio
            case .signalToMeter: return sample.signalToMeter
            case .signalToDrawing: return sample.signalToDrawing
            case .drain: return sample.drained
            case .recognition:
                guard let start = sample.engineStart, let end = sample.transcript, end >= start else { return nil }
                return end - start
            case .formatting:
                guard let start = sample.transcript, let end = sample.formatted, end >= start else { return nil }
                return end - start
            case .transcription:
                return sample.transcript
            case .preparation:
                guard let start = sample.transcript, let end = sample.deliveryStart, end >= start else { return nil }
                return end - start
            case .posting:
                guard let start = sample.deliveryStart, let end = sample.postingFinished, end >= start else { return nil }
                return end - start
            case .finalCursorWait:
                guard sample.outcome == .cursorConfirmed, let start = sample.postingFinished,
                      let end = sample.cursorObserved, end >= start else { return nil }
                return end - start
            case .delivery:
                guard sample.outcome == .cursorConfirmed, let start = sample.deliveryStart,
                      let end = sample.cursorObserved ?? sample.delivered, end >= start else { return nil }
                return end - start
            case .stopToCursor, .readyShortStopToCursor:
                guard sample.outcome == .cursorConfirmed,
                      self != .readyShortStopToCursor || sample.readyShortRecording else { return nil }
                return sample.cursorObserved ?? sample.delivered
            }
        }
    }
}

@MainActor
final class DictationTimingBuffer: ObservableObject {
    @Published private(set) var samples: [DictationStopTiming] = []
    @Published private(set) var shortcutPress: [UInt64] = []
    @Published private(set) var shortcutRelease: [UInt64] = []

    func recordShortcut(release: Bool, nanoseconds: UInt64) {
        if release {
            if shortcutRelease.count >= 200 { shortcutRelease.removeFirst() }
            shortcutRelease.append(nanoseconds)
        } else {
            if shortcutPress.count >= 200 { shortcutPress.removeFirst() }
            shortcutPress.append(nanoseconds)
        }
    }

    func record(_ sample: DictationStopTiming) {
        if samples.count >= 200 { samples.removeFirst() }
        samples.append(sample)
    }

    func timing(for interval: DictationStopTiming.Interval) -> ScribePerformanceTimingSummary {
        .summarize(samples.compactMap { interval.duration(in: $0) })
    }

    func clear() {
        samples.removeAll()
        shortcutPress.removeAll()
        shortcutRelease.removeAll()
    }
}
