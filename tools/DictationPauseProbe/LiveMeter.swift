// Opt in only. No microphone data is written, transcribed or sent.
// The gesture mode recognizes generated samples only. No editor is targeted.
import AppKit
import AVFoundation
import Foundation
@testable import Cadence

private enum Failure: Error {
    case arguments, notAuthorized, unexpectedWrite, idle, activation, capture, drawing
    case focus, cue, delivery, cancellation
}

private actor DiscardAudio: TranscriptionEngine {
    private(set) var finishes = 0
    private(set) var received = 0
    func updateConfiguration(_ configuration: TranscriptionConfiguration) async throws {}
    func isPrepared() async -> Bool { true }
    func prepare() async throws {}
    func startSession() async throws { received = 0 }
    func appendAudio(_ chunk: AudioChunk) async { received += chunk.frameCount }
    func previewTranscript() async -> PreviewTranscript? { nil }
    func finishSession(metrics: AudioCaptureSessionMetrics) async throws -> FinalTranscript {
        finishes += 1
        return .init(rawText: "Fixture only.", cleanedText: "Fixture only.", duration: metrics.duration)
    }
    func cancelSession() async {}
    func statusSummary() async -> String { "ready" }
}

private final class MeterCapture: AudioCaptureServing, CaptureInterruptionObserving, @unchecked Sendable {
    private let capture = AudioCaptureService()
    private let lock = NSLock()
    private var running = false
    private var wrongThread = false
    private var outside = false
    private var live = 0
    private(set) var starts = 0
    private(set) var stops = 0
    private(set) var last: AudioCaptureSessionMetrics?
    var active: Bool { lock.withLock { running } }
    var valid: Bool { lock.withLock { !wrongThread && !outside } }
    var updates: Int { lock.withLock { live } }

    func startCapture(chunkHandler: @escaping @Sendable (AudioChunk, Double) -> Void) throws {
        guard !active else { throw Failure.capture }
        lock.withLock { running = true; live = 0 }
        do {
            try capture.startCapture { [weak self] chunk, level in
                guard let self else { return }
                self.lock.withLock {
                    if !self.running { self.outside = true }
                    if Thread.isMainThread { self.wrongThread = true }
                    if !chunk.isPreroll { self.live += 1 }
                }
                chunkHandler(chunk, level)
            }
            starts += 1
        } catch {
            lock.withLock { running = false }
            throw error
        }
    }

    func stopCapture() -> AudioCaptureSessionMetrics {
        let metrics = capture.stopCapture()
        stops += 1
        last = metrics
        lock.withLock { running = false }
        return metrics
    }

    func observeCaptureInterruption(_ handler: @escaping @Sendable () -> Void) {
        capture.observeCaptureInterruption(handler)
    }
}

@MainActor
private final class NoTarget: ApplicationTargetAuthorizing {
    func capture(source: ApplicationTargetCapture.Source) async throws -> ApplicationTargetCapture {
        throw ApplicationTargetAuthorityError.noExternalTarget
    }
    func verify(_ capture: ApplicationTargetCapture) async throws { throw Failure.unexpectedWrite }
    func activate(_ capture: ApplicationTargetCapture) -> Bool { false }
    func enrich(processIdentifier: Int32, bundleIdentifier: String?) -> ApplicationProcessIdentity? { nil }
    func enrichCapture(id: UUID, processIdentifier: Int32, bundleIdentifier: String?) -> ApplicationTargetCapture? { nil }
    func matchesCurrent(_ identity: ApplicationProcessIdentity) -> Bool { false }
}

private final class NoEditor: TextInsertionServing {
    private(set) var attempts = 0
    func insert(_ text: String) async throws { attempts += 1; throw Failure.unexpectedWrite }
    func pressReturn(into capture: ApplicationTargetCapture, whileCurrent: @MainActor () -> Bool) async throws { attempts += 1; throw Failure.unexpectedWrite }
    func deleteLastInsertion() async throws { attempts += 1; throw Failure.unexpectedWrite }
}

@MainActor
private final class ObservedFeedback: FeedbackServing {
    let service = SoundFeedbackService()
    var isActivationEnabled: Bool {
        get { service.isActivationEnabled }
        set { service.isActivationEnabled = newValue }
    }
    var isCompletionEnabled: Bool {
        get { service.isCompletionEnabled }
        set { service.isCompletionEnabled = newValue }
    }
    private(set) var activation = [Bool]()
    private(set) var completion = [Bool]()
    func playActivationSound() {
        service.playActivationSound()
        activation.append(NSSound(named: "Tink")?.isPlaying == true)
    }
    func playCompletionSound() {
        service.playCompletionSound()
        completion.append(NSSound(named: "Pop")?.isPlaying == true)
    }
}

// The live device supplies the callback timing, lengths and teardown.
// Replace its samples at the boundary. Only the generated file can reach
// WhisperKit and the test writer, including during the first callback.
private final class GeneratedSpeechCapture: AudioCaptureServing, CaptureInterruptionObserving, @unchecked Sendable {
    let device = MeterCapture()
    private let samples: [Float]
    private let lock = NSLock()
    private var frames = 0
    private var wrongFormat = false

    init(url: URL) throws {
        let data = try Data(contentsOf: url)
        guard !data.isEmpty, data.count.isMultiple(of: 2), data.count < 16_000 * 2 * 15 else {
            throw Failure.arguments
        }
        samples = data.withUnsafeBytes { bytes in
            bytes.bindMemory(to: Int16.self).map { Float($0) / 32768 }
        }
    }

    var complete: Bool { lock.withLock { !wrongFormat && frames >= samples.count + 3200 } }
    func startCapture(chunkHandler: @escaping @Sendable (AudioChunk, Double) -> Void) throws {
        lock.withLock { frames = 0 }
        try device.startCapture { [weak self] chunk, _ in
            guard let self else { return }
            let count = chunk.frameCount
            let offset = self.lock.withLock {
                if chunk.sampleRate != 16_000 { self.wrongFormat = true }
                defer { if !chunk.isPreroll { self.frames += count } }
                return self.frames
            }
            var generated = [Float](repeating: 0, count: count)
            if !chunk.isPreroll && offset < self.samples.count {
                let end = min(offset + count, self.samples.count)
                generated.replaceSubrange(0..<(end - offset), with: self.samples[offset..<end])
            }
            let level = generated.reduce(Float(0)) { max($0, abs($1)) }
            chunkHandler(.init(isPreroll: chunk.isPreroll, samples: generated,
                               frameCount: count, sampleRate: chunk.sampleRate), Double(level))
        }
    }
    func stopCapture() -> AudioCaptureSessionMetrics { device.stopCapture() }
    func observeCaptureInterruption(_ handler: @escaping @Sendable () -> Void) {
        device.observeCaptureInterruption(handler)
    }
}

private actor GestureRecognizer: TranscriptionEngine {
    private let engine = WhisperKitTranscriptionEngine()
    private(set) var finishes = 0
    private(set) var recognized = 0
    func updateConfiguration(_ configuration: TranscriptionConfiguration) async throws {
        try await engine.updateConfiguration(configuration)
    }
    func isPrepared() async -> Bool { await engine.isPrepared() }
    func prepare() async throws { try await engine.prepare() }
    func startSession() async throws { try await engine.startSession() }
    func appendAudio(_ chunk: AudioChunk) async { await engine.appendAudio(chunk) }
    func previewTranscript() async -> PreviewTranscript? { nil }
    func finishSession(metrics: AudioCaptureSessionMetrics) async throws -> FinalTranscript {
        finishes += 1
        let result = try await engine.finishSession(metrics: metrics)
        let words = result.rawText.lowercased().split(whereSeparator: { !$0.isLetter })
        guard words.first == "please", words.contains("schedule"), words.contains("thursday") else {
            throw Failure.delivery
        }
        recognized += 1
        return result
    }
    func cancelSession() async { await engine.cancelSession() }
    func statusSummary() async -> String { await engine.statusSummary() }
}

@main @MainActor
private struct LiveMeter {
    static func main() {
        let args = CommandLine.arguments
        let replay = args.count == 3 && args[1] == "--gestures"
        guard replay || args.dropFirst().elementsEqual(["--run"]) else { exit(2) }
        guard AVCaptureDevice.authorizationStatus(for: .audio) == .authorized else {
            print("existing_microphone_permission=false")
            exit(2)
        }
        let app = NSApplication.shared
        app.setActivationPolicy(.accessory)
        Task { @MainActor in
            do {
                if replay { try await gestures(URL(fileURLWithPath: args[2])) }
                else { try await run() }
                print(replay ? "gesture_replay=passed" : "live_meter=passed")
                exit(0)
            } catch {
                print("live_meter=failed reason=\((error as? Failure).map { String(describing: $0) } ?? "system")")
                exit(1)
            }
        }
        app.run()
    }

    static func gestures(_ audio: URL) async throws {
        let suite = "com.example.Cadence.Gestures." + UUID().uuidString
        guard let defaults = UserDefaults(suiteName: suite) else { throw Failure.arguments }
        defer { defaults.removePersistentDomain(forName: suite) }
        let board = NSPasteboard.withUniqueName()
        defer { board.releaseGlobally() }
        let mic = try GeneratedSpeechCapture(url: audio)
        let device = mic.device
        defer { if device.active { _ = mic.stopCapture() } }
        let engine = GestureRecognizer()
        let editor = NoEditor()
        let arbiter = VoiceSessionArbiter()
        let hotkeys = HotkeyService(replaying: [.defaultHoldToTalk, .defaultTapToStartStop, .defaultScribe])
        let feedback = ObservedFeedback()
        feedback.isActivationEnabled = false
        feedback.isCompletionEnabled = false
        let coordinator = DictationCoordinator(
            hotkeyService: hotkeys, permissionsService: DictationPermissionsFake(),
            audioCaptureService: mic, transcriptionEngine: engine,
            textInsertionService: editor, hudController: DictationHUDFake(),
            analytics: AnalyticsService(isEnabled: false), feedbackService: feedback,
            sessionArbiter: arbiter, targetAuthority: NoTarget(),
            personalizationStore: PersonalizationStore(defaults: defaults),
            pasteboardWriter: SystemTextPasteboardWriter(pasteboard: board), hintDefaults: defaults
        )
        var state = DictationSessionState.idle
        var stateErrors = 0
        coordinator.onStateChange = { next in
            state = next
            if next == .listening && !device.active { stateErrors += 1 }
        }
        _ = try await coordinator.updateTranscriptionConfiguration(.init(model: .baseEnglish))
        try await engine.prepare()
        func emit(_ type: NSEvent.EventType, _ code: UInt16, _ flags: NSEvent.ModifierFlags) throws {
            guard let e = NSEvent.keyEvent(with: type, location: .zero, modifierFlags: flags,
                timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: 0, context: nil,
                characters: "", charactersIgnoringModifiers: "", isARepeat: false, keyCode: code)
            else { throw Failure.arguments }
            hotkeys.replay(e)
        }
        func fn(_ down: Bool) throws { try emit(.flagsChanged, 63, down ? .function : []) }
        func toggle() throws {
            try emit(.flagsChanged, 59, .control)
            try emit(.keyDown, 49, .control)
            try emit(.keyUp, 49, .control)
            try emit(.flagsChanged, 59, [])
        }
        func waitFor(_ step: String, seconds: Int = 6, _ ready: () -> Bool) async throws {
            let until = ContinuousClock.now + .seconds(seconds)
            while !ready() && ContinuousClock.now < until { try await Task.sleep(for: .milliseconds(15)) }
            guard ready() else {
                print("timeout=\(step) active=\(device.active) starts=\(device.starts) stops=\(device.stops) callbacks=\(device.updates) recognized=\(await engine.recognized) finishes=\(await engine.finishes)")
                throw Failure.capture
            }
        }
        func start(_ label: String) async throws {
            try await waitFor(label) { state == .listening && device.active && arbiter.activeKind != nil }
        }
        func finish(_ label: String, expected: Int, _ release: () throws -> Void) async throws {
            try await waitFor("generated-speech", seconds: 12) { mic.complete }
            let before = board.changeCount
            try release()
            try await waitFor("recognition", seconds: 35) { state == .idle && arbiter.activeKind == nil && !device.active }
            let delivered = board.string(forType: .string)?.lowercased() ?? ""
            let finishes = await engine.finishes
            let recognized = await engine.recognized
            let firstWord = delivered.hasPrefix("please ")
            print("gesture=\(label) first_word=\(firstWord) live_callbacks=\(device.updates) finishes=\(finishes) recognized=\(recognized) active=\(device.active)")
            guard device.valid, !device.active, device.starts == device.stops, stateErrors == 0,
                  finishes == expected, recognized == expected, board.changeCount != before, firstWord,
                  editor.attempts == 0, coordinator.cancellableSessionID == nil else { throw Failure.delivery }
        }

        // A single short Fn tap is not a recording. The following take begins
        // only after the double-press window has elapsed.
        try fn(true)
        try await Task.sleep(for: .milliseconds(25))
        try fn(false)
        try await Task.sleep(for: .milliseconds(580))
        guard device.starts == 0, state == .idle, arbiter.activeKind == nil else { throw Failure.idle }
        print("immediate_release=true starts=0")

        try fn(true)
        try await start("hold")
        try await finish("hold", expected: 1) { try fn(false) }

        try toggle()
        try await start("tap")
        try await finish("tap", expected: 2) { try toggle() }

        try fn(true)
        try await Task.sleep(for: .milliseconds(30))
        try fn(false)
        try await Task.sleep(for: .milliseconds(60))
        try fn(true)
        try fn(false)
        try await start("double-press")
        try await finish("hands-free", expected: 3) { try fn(true); try fn(false) }

        try toggle()
        try await start("cancel")
        try await waitFor("live-before-cancel") { device.updates >= 2 }
        guard let old = coordinator.cancellableSessionID else { throw Failure.cancellation }
        let before = board.changeCount
        await coordinator.cancelDictation(sessionID: old)?.value
        guard state == .idle, !device.active, arbiter.activeKind == nil,
              await engine.finishes == 3, board.changeCount == before else { throw Failure.cancellation }
        try toggle()
        try await start("restart")
        guard coordinator.cancellableSessionID != old, coordinator.cancelDictation(sessionID: old) == nil,
              state == .listening, device.active else { throw Failure.cancellation }
        try await finish("rapid-restart", expected: 4) { try toggle() }
        guard device.starts == 5, device.stops == 5 else { throw Failure.capture }
        print("cancelled=1 stale_cancel_ignored=true starts=5 stops=5 finishes=4 editor_events=0")
    }

    static func run() async throws {
        let suite = "com.example.Cadence.LiveMeter." + UUID().uuidString
        guard let defaults = UserDefaults(suiteName: suite) else { throw Failure.arguments }
        defer { defaults.removePersistentDomain(forName: suite) }
        let board = NSPasteboard.withUniqueName()
        defer { board.releaseGlobally() }
        let initial = NSWorkspace.shared.frontmostApplication?.processIdentifier
        guard initial != nil, initial != getpid() else { throw Failure.focus }
        let capture = MeterCapture()
        defer { if capture.active { _ = capture.stopCapture() } }
        let engine = DiscardAudio()
        let permissions = DictationPermissionsFake()
        let feedback = ObservedFeedback()
        let editor = NoEditor()
        let hud = HUDWindowController(defaults: defaults)
        let arbiter = VoiceSessionArbiter()
        let hotkeys = DictationHotkeyFake()
        let coordinator = DictationCoordinator(
            hotkeyService: hotkeys, permissionsService: permissions,
            audioCaptureService: capture, transcriptionEngine: engine,
            textInsertionService: editor, hudController: hud,
            analytics: AnalyticsService(isEnabled: false), feedbackService: feedback,
            sessionArbiter: arbiter, targetAuthority: NoTarget(),
            personalizationStore: PersonalizationStore(defaults: defaults),
            pasteboardWriter: SystemTextPasteboardWriter(pasteboard: board), hintDefaults: defaults
        )
        var state = DictationSessionState.idle
        var falseListening = false
        var shownLive = false
        var hidden = false
        var tookFocus = false
        let token = NotificationCenter.default.addObserver(
            forName: NSWindow.didBecomeKeyNotification, object: nil, queue: .main
        ) { _ in MainActor.assumeIsolated { tookFocus = true } }
        defer { NotificationCenter.default.removeObserver(token) }
        coordinator.onStateChange = { value in
            state = value
            if value == .listening && !capture.active { falseListening = true }
        }
        coordinator.onHUDChange = { value in
            if case .recording = value.visualState {
                if !capture.active || state != .listening { falseListening = true }
                if value.waveformDrawing != nil && value.waveformLevels.contains(where: { $0 > 0 }) {
                    shownLive = true
                }
            }
        }
        func sample() throws {
            guard !tookFocus, NSApp.keyWindow == nil, NSApp.modalWindow == nil,
                  NSWorkspace.shared.frontmostApplication?.processIdentifier == initial,
                  !NSApp.windows.contains(where: { $0.isVisible && ($0.isSheet || $0.styleMask.contains(.titled)) })
            else { throw Failure.focus }
            if case .recording = hud.viewModel.state.visualState, capture.active,
               !NSApp.windows.contains(where: { $0.isVisible && $0.styleMask.contains(.nonactivatingPanel) }) {
                hidden = true
            }
        }
        hud.update(with: .logoIdle)
        defer { hud.update(with: .idle) }
        try await Task.sleep(for: .milliseconds(600))
        try sample()
        guard capture.starts == 0, !capture.active, capture.updates == 0, feedback.activation.isEmpty else {
            throw Failure.idle
        }
        permissions.microphoneGranted = false
        await coordinator.startDictation()
        guard capture.starts == 0, feedback.activation.isEmpty, !falseListening else { throw Failure.activation }
        permissions.microphoneGranted = true
        print("idle_frames=0 denied_starts=0 denied_cues=0")
        let combinations = [(false, false), (true, false), (false, true), (true, true)]
        for (index, setting) in combinations.enumerated() {
            try await Task.sleep(for: .milliseconds(700))
            try sample()
            shownLive = false
            feedback.isActivationEnabled = setting.0
            feedback.isCompletionEnabled = setting.1
            await coordinator.startDictation(triggerMode: index.isMultiple(of: 2) ? .holdToTalk : .tapToStartStop)
            guard state == .listening, capture.active, capture.starts == index + 1,
                  !falseListening else { throw Failure.activation }
            for tick in 0..<90 {
                try await Task.sleep(for: .milliseconds(20))
                try sample()
                if tick == 25 && capture.updates == 0 {
                    // Only when the room is quieter than the speech gate.
                    _ = NSSound(named: "Glass")?.play()
                }
                if tick >= 30 && shownLive && capture.updates >= 4 { break }
            }
            try await Task.sleep(for: .milliseconds(150))
            try sample()
            await coordinator.finishDictation()
            try await Task.sleep(for: .milliseconds(150))
            try sample()
            guard !capture.active, capture.valid, !falseListening, capture.stops == index + 1,
                  let m = capture.last, m.frameCount > 0, m.firstAudioUptime != nil,
                  m.firstSignalUptime != nil, capture.updates > 0, await engine.received > 0 else {
                print("frames=\(capture.last?.frameCount ?? 0) callbacks=\(capture.updates) thread_and_bounds=\(capture.valid)")
                throw Failure.capture
            }
            guard !hidden, shownLive, let timing = coordinator.timingBuffer.samples.last,
                  let meter = timing.signalToMeter, let draw = timing.signalToDrawing else {
                print("visible=\(!hidden) live=\(shownLive) timing_samples=\(coordinator.timingBuffer.samples.count)")
                throw Failure.drawing
            }
            print("take=\(index + 1) frames=\(m.frameCount) callbacks=\(capture.updates) meter_us=\(meter / 1000) draw_us=\(draw / 1000) activation=\(feedback.activation.last == true) completion=\(feedback.completion.last == true)")
            guard feedback.activation.count == index + 1, feedback.completion.count == index + 1,
                  feedback.activation.last == setting.0, feedback.completion.last == setting.1 else {
                throw Failure.cue
            }
            let delivered = board.string(forType: .string)
            let finishes = await engine.finishes
            guard editor.attempts == 0, arbiter.activeKind == nil,
                  delivered?.trimmingCharacters(in: .whitespacesAndNewlines) == "Fixture only.",
                  finishes == index + 1 else {
                print("editor_attempts=\(editor.attempts) lease_free=\(arbiter.activeKind == nil) chars=\(delivered?.count ?? -1) finishes=\(finishes)")
                throw Failure.delivery
            }
        }
        guard let last = coordinator.timingBuffer.samples.last, last.signalToDrawing != nil else { throw Failure.drawing }
        print("off_main=true focus_retained=true key_windows=0 popups=0 editor_events=0")
    }
}
