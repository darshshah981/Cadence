import AppKit
import ApplicationServices
import CryptoKit
import Foundation
import MachO
@testable import Cadence

// No registration of a global shortcut, general pasteboard, actual mic or
// automatic retry. The live endpoint is one new, guarded TextEdit document.
private enum Stop: String, Error {
    case setup, input, unsafe, field, authority, recognition, delivery, timeout, readback, coverage, interaction
}

private func now() -> UInt64 { DispatchTime.now().uptimeNanoseconds }
private func sha(_ data: Data) -> String { SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined() }

private struct Clip {
    static let digests = [
        "ordinary": "c4085d8396bd8d1dc77d02aea221f0eddb458513fdcc85bb8570fb5f307f4244",
        "correction": "b31353e6556ad8060f90f8007271fe801dcec15a37ad973152db9b0949475a18",
        "long": "bdb5dc4eed2942dc8734fd5dc99b936001be018f20c5df491b0e9239742b19ad"
    ]
    let name: String
    let chunks: [AudioChunk]
    let frames: Int
    let expected: [String]
    init(_ name: String, root: URL) throws {
        let data = try Data(contentsOf: root.appendingPathComponent(name + ".pcm"))
        guard sha(data) == Self.digests[name] else { throw Stop.input }
        self.name = name
        let samples = data.withUnsafeBytes { $0.bindMemory(to: Int16.self).map { Float($0) / 32768 } }
        frames = samples.count
        chunks = stride(from: 0, to: samples.count, by: 1024).map { offset in
            let values = Array(samples[offset..<min(offset + 1024, samples.count)])
            return AudioChunk(samples: values, frameCount: values.count, sampleRate: 16_000)
        }
        guard chunks.count <= 256 else { throw Stop.input }
        let reference = try String(contentsOf: root.appendingPathComponent(name + ".txt"), encoding: .utf8)
        expected = Self.words(reference)
    }
    static func words(_ value: String) -> [String] {
        value.lowercased().split { !$0.isLetter && !$0.isNumber }.map(String.init)
    }
    func metrics(_ first: UInt64?) -> AudioCaptureSessionMetrics {
        .init(duration: Double(frames) / 16_000, frameCount: frames, sampleRate: 16_000,
              speechDetected: true, speechFrameCount: frames, peakLevel: 0.5,
              firstAudioUptime: first, firstSignalUptime: first)
    }
}

private final class BufferedAudio: AudioCaptureServing {
    var clip: Clip
    private(set) var first: UInt64?
    private(set) var stops = 0
    init(_ clip: Clip) { self.clip = clip }
    func startCapture(chunkHandler: @escaping @Sendable (AudioChunk, Double) -> Void) throws {
        first = now()
        for chunk in clip.chunks { chunkHandler(chunk, 0.45) }
    }
    func stopCapture() -> AudioCaptureSessionMetrics {
        stops += 1
        return clip.metrics(first)
    }
}

private final class Trigger: HotkeyServing {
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
private final class Surface: DictationPermissionsServing, DictationHUDPresenting, FeedbackServing, DictationPasteboardWriting {
    var isActivationEnabled = false
    var isCompletionEnabled = false
    var changeCount: Int { 0 }
    var fallbackAttempts = 0
    var firstRecording: UInt64?
    func replaceContents(with text: String) -> Bool { fallbackAttempts += 1; return false }
    func playActivationSound() {}
    func playCompletionSound() {}
    func showDragTooltipIfEligible(successfulDictationCount: Int) {}
    func update(with state: HUDState) {
        if case .recording = state.visualState, firstRecording == nil { firstRecording = now() }
    }
    func snapshot() -> PermissionsSnapshot {
        .init(microphoneGranted: true, accessibilityGranted: AXIsProcessTrusted(),
              inputMonitoringGranted: true, screenRecordingGranted: false)
    }
    func requestMicrophoneAccess() async -> Bool { false }
}

/// Guard before the production writer. In particular, a changed application
/// or delivery mode cannot fall back to a general keyboard event.
@MainActor
private final class Editor: TextInsertionServing {
    let app: NSRunningApplication
    let field: AXUIElement
    let document: URL
    var before = ComposeTextEditSurfaceProbe.initialText
    var transcript: String?
    var written: String?
    var attempts = 0
    let service = TextInsertionService()

    init(app: NSRunningApplication, field: AXUIElement, document: URL) {
        self.app = app
        self.field = field
        self.document = document
    }

    func require(_ expected: String) throws {
        typealias Probe = ComposeTextEditSurfaceProbe
        var pid: pid_t = 0
        guard !app.isTerminated, app.isActive, NSWorkspace.shared.frontmostApplication == app,
              AXUIElementGetPid(field, &pid) == .success, pid == app.processIdentifier,
              let focused = Probe.element(kAXFocusedUIElementAttribute as CFString, from: AXUIElementCreateApplication(pid)),
              CFEqual(focused, field),
              let window = Probe.element(kAXWindowAttribute as CFString, from: field),
              let path = Probe.text(kAXDocumentAttribute as CFString, from: window),
              URL(string: path)?.standardizedFileURL.resolvingSymlinksInPath() == document,
              let value = Probe.text(kAXValueAttribute as CFString, from: field),
              value.utf8.elementsEqual(expected.utf8),
              app.isActive, NSWorkspace.shared.frontmostApplication == app else { throw Stop.field }
    }

    func insert(_ text: String) async throws { throw Stop.unsafe }
    func pressReturn(into capture: ApplicationTargetCapture, whileCurrent: @MainActor () -> Bool) async throws {
        throw Stop.unsafe
    }
    func insert(_ text: String, into capture: ApplicationTargetCapture, mode: UnicodeDeliveryMode,
                checkingContinuation: @MainActor (_ postedUTF16Count: Int) async throws -> Void) async throws {
        guard attempts == 0, !text.isEmpty, text.utf8.count <= 500,
              !text.contains(where: \.isNewline), let transcript,
              Clip.words(text) == Clip.words(transcript),
              VerifiedTextDestination.supports(capture.process.bundleIdentifier, mode: mode),
              capture.process.processIdentifier == app.processIdentifier, app.launchDate != nil,
              capture.process.launchDate == app.launchDate, capture.process.bundleIdentifier == app.bundleIdentifier,
              capture.process.bundleURL == ComposeTextEditSurfaceProbe.applicationURL else { throw Stop.unsafe }
        try require(before)
        attempts += 1
        written = text
        try await service.insert(text, into: capture, mode: mode, checkingContinuation: checkingContinuation)
    }
}

@main @MainActor
private enum ReleaseStudy {
    typealias Probe = ComposeTextEditSurfaceProbe
    static var stage = "launch"
    static var attempt = 0

    static func emit(_ record: [String: Any]) throws {
        let data = try JSONSerialization.data(withJSONObject: record, options: [.sortedKeys])
        FileHandle.standardOutput.write(Data("@@release ".utf8) + data + Data([10]))
    }

    static func main() async {
        do { try await run() }
        catch {
            let code = (error as? Stop)?.rawValue ?? (error as? Probe.Failure)?.rawValue ?? "platform"
            try? emit(["kind": "stopped", "at": attempt, "stage": stage, "code": code])
            exit(1)
        }
    }

    static func run() async throws {
        let root = URL(fileURLWithPath: FileManager.default.currentDirectoryPath).resolvingSymlinksInPath()
        let args = CommandLine.arguments
        let env = ProcessInfo.processInfo.environment
        let parent = URL(fileURLWithPath: "/private/tmp", isDirectory: true).resolvingSymlinksInPath()
        let home = URL(fileURLWithPath: NSHomeDirectory()).resolvingSymlinksInPath()
        let loaded = (0..<_dyld_image_count()).compactMap { i -> String? in
            guard let c = _dyld_get_image_name(i) else { return nil }
            let file = URL(fileURLWithPath: String(cString: c)).resolvingSymlinksInPath()
            return file.lastPathComponent == "Cadence Debug.debug.dylib" ? file.path : nil
        }
        guard args.count == 3, root.deletingLastPathComponent().path == parent.path,
              root.lastPathComponent.hasPrefix("cadence-endpoint-"),
              home.path == root.appendingPathComponent("home").path,
              loaded == [URL(fileURLWithPath: args[1]).resolvingSymlinksInPath().path],
              ["measure", "preflight"].contains(args[2]) else { throw Stop.setup }
        let names = ["ordinary", "correction", "long"]
        let clips = try Dictionary(uniqueKeysWithValues: names.map { ($0, try Clip($0, root: root)) })
        let order = try JSONDecoder().decode([[String]].self, from: Data(contentsOf: root.appendingPathComponent("order.json")))
        guard order.count == 100, order.allSatisfy({ $0.sorted() == names.sorted() }) else { throw Stop.input }
        let engine = WhisperKitTranscriptionEngine(startup: .dictation, modelStoreOverride: root.appendingPathComponent("cache"))
        stage = "prepare"
        let prepare = now()
        try await engine.prepare()
        try emit(["kind": "prepare", "duration": now() - prepare])
        for (i, name) in names.enumerated() {
            guard let clip = clips[name] else { throw Stop.input }
            try await engine.startSession()
            for chunk in clip.chunks { await engine.appendAudio(chunk) }
            let release = now()
            let result = try await engine.finishSession(metrics: clip.metrics(nil))
            let matches = Clip.words(result.cleanedText) == clip.expected
            try emit(["kind": "unscored", "clip": name, "first": i == 0, "duration": now() - release, "exactWords": matches])
            guard matches else { throw Stop.recognition }
        }
        if args[2] == "preflight" { return }
        guard env["CADENCE_ALLOW_TEXTEDIT_FOCUS"] == "1", AXIsProcessTrusted() else { throw Stop.authority }
        stage = "prime"
        // Keep the cold compiler and the live desktop apart. Use an idle
        // boundary to hand off to the ordinary accelerated recognizer.
        try await engine.startSession()
        let limit = now() + 180_000_000_000
        while !(await engine.hasDeferredAcceleration) && now() < limit {
            try await Task.sleep(for: .milliseconds(200))
        }
        let ready = await engine.hasDeferredAcceleration
        await engine.cancelSession()
        try emit(["kind": "prime", "observedHandoff": ready, "duration": now() - prepare])
        // Don't reclaim the desktop if the operator resumed work during
        // compilation or model setup. Never retry an interrupted session.
        for event: CGEventType in [.keyDown, .leftMouseDown, .rightMouseDown, .mouseMoved, .scrollWheel] {
            guard CGEventSource.secondsSinceLastEventType(.hidSystemState, eventType: event) > 30 else {
                throw Stop.interaction
            }
        }
        guard NSRunningApplication.runningApplications(withBundleIdentifier: "com.apple.TextEdit").isEmpty
        else { throw Stop.interaction }
        stage = "document"
        let manager = FileManager.default
        let second = root.appendingPathComponent("Second")
        try manager.createDirectory(at: second, withIntermediateDirectories: false)
        let doc = root.appendingPathComponent("Synthetic.txt")
        let sibling = second.appendingPathComponent("Synthetic.txt")
        for url in [doc, sibling] { try Data(Probe.initialText.utf8).write(to: url, options: .withoutOverwriting) }
        // An accessory process can own a system permission sheet. Never try
        // to displace it, even if the keyboard and pointer have been idle.
        guard let prior = NSWorkspace.shared.frontmostApplication, !prior.isTerminated,
              prior.activationPolicy == .regular, prior.isActive,
              prior.bundleIdentifier != "com.apple.UserNotificationCenter" else { throw Stop.interaction }
        try await Probe.run(documentURL: doc, singleDocument: true) { app, owned, _ in
            try await measure(app: app, document: owned, prior: prior, engine: engine, clips: clips, order: order)
        }
        try emit(["kind": "closed", "attempts": attempt])
    }

    static func measure(app: NSRunningApplication, document: URL, prior: NSRunningApplication,
                        engine: WhisperKitTranscriptionEngine,
                        clips: [String: Clip], order: [[String]]) async throws {
        // A cold Launch Services handoff can leave the new process in
        // the background. Request focus at most once and only for our one
        // verified file, while the previous owner and input state are unchanged.
        stage = "launchReady"
        let deadline = ContinuousClock.now.advanced(by: .seconds(8))
        let grace = ContinuousClock.now.advanced(by: .seconds(1))
        var requested = false
        var owned = false
        while true {
            guard !app.isTerminated, ContinuousClock.now < deadline else { throw Stop.timeout }
            for event: CGEventType in [.keyDown, .leftMouseDown, .rightMouseDown, .mouseMoved, .scrollWheel] {
                guard CGEventSource.secondsSinceLastEventType(.hidSystemState, eventType: event) > 30 else {
                    throw Stop.interaction
                }
            }
            if app.isActive, NSWorkspace.shared.frontmostApplication == app {
                owned = true
                if app.isFinishedLaunching { break }
            } else {
                guard !owned, !prior.isTerminated,
                      NSWorkspace.shared.frontmostApplication == prior else { throw Stop.interaction }
                if app.isFinishedLaunching, !requested, ContinuousClock.now >= grace {
                    stage = "verifyLaunch"
                    let instance = AXUIElementCreateApplication(app.processIdentifier)
                    var value: CFTypeRef?
                    guard app.launchDate != nil, app.bundleURL == Probe.applicationURL,
                          NSRunningApplication(processIdentifier: app.processIdentifier) == app,
                          AXUIElementCopyAttributeValue(instance, kAXWindowsAttribute as CFString, &value) == .success,
                          let windows = value as? [AXUIElement], windows.count == 1,
                          let path = Probe.text(kAXDocumentAttribute as CFString, from: windows[0]),
                          URL(string: path)?.standardizedFileURL.resolvingSymlinksInPath() == document,
                          NSWorkspace.shared.frontmostApplication == prior else { throw Stop.authority }
                    stage = "initialActivation"
                    requested = true
                    guard app.activate() else { throw Stop.authority }
                }
            }
            try await Task.sleep(for: .milliseconds(50))
        }
        stage = "identify"
        let field = try await Probe.waitForOwnedEditor(app: app, document: document)
        // Saved application state can reappear even with restoration disabled.
        // Require a single window before sending the very first event.
        let application = AXUIElementCreateApplication(app.processIdentifier)
        var windows: CFTypeRef?
        guard AXUIElementCopyAttributeValue(application, kAXWindowsAttribute as CFString, &windows) == .success,
              let list = windows as? [AXUIElement], list.count == 1,
              let parent = Probe.element(kAXWindowAttribute as CFString, from: field), CFEqual(list[0], parent)
        else { throw Stop.authority }
        let editor = Editor(app: app, field: field, document: document)
        try editor.require(editor.before)
        var range = CFRange(location: editor.before.utf16.count, length: 0)
        guard let value = AXValueCreate(.cfRange, &range),
              AXUIElementSetAttributeValue(field, kAXSelectedTextRangeAttribute as CFString, value) == .success
        else { throw Stop.field }
        let monitor = FocusedApplicationMonitor(source: WorkspaceFocusedApplicationSource(), cadenceBundleIdentifiers: [])
        monitor.start()
        defer { monitor.stop() }
        let surface = Surface()
        let shortcuts = Trigger()
        let arbiter = VoiceSessionArbiter()
        let audio = BufferedAudio(clips["ordinary"]!)
        let suite = "local.Cadence.Endpoint." + UUID().uuidString
        guard let defaults = UserDefaults(suiteName: suite) else { throw Stop.setup }
        defer { defaults.removePersistentDomain(forName: suite) }
        let coordinator = DictationCoordinator(hotkeyService: shortcuts, permissionsService: surface,
            audioCaptureService: audio, transcriptionEngine: engine, textInsertionService: editor, hudController: surface,
            analytics: AnalyticsService(isEnabled: false), feedbackService: surface, sessionArbiter: arbiter,
            targetAuthority: ApplicationTargetAuthority(monitor: monitor),
            personalizationStore: PersonalizationStore(defaults: defaults), pasteboardWriter: surface, hintDefaults: defaults)
        var state: DictationSessionState = .idle
        var resultCount = 0
        var notice: DictationDeliveryNotice?
        coordinator.onDeliveryNotice = { _, delivery, _ in notice = delivery }
        coordinator.onStateChange = { state = $0 }
        coordinator.onTranscript = { text, _, _, _ in resultCount += 1; editor.transcript = text }
        func wait(_ desired: DictationSessionState) async throws {
            let deadline = now() + 12_000_000_000
            while state != desired {
                if case .error = state {
                    // Classify the interruption without logging error messages,
                    // active app names, surrounding text or any edited content.
                    let timing = coordinator.timingBuffer.samples.last
                    try emit(["kind": "interruption", "at": attempt, "active": app.isActive,
                              "foreground": NSWorkspace.shared.frontmostApplication == app,
                              "results": resultCount, "calls": editor.attempts,
                              "fallback": surface.fallbackAttempts, "notice": notice?.rawValue ?? "none",
                              "decoded": timing?.transcript != nil, "formatted": timing?.formatted != nil,
                              "deliveryBegan": timing?.deliveryStart != nil,
                              "postFinished": timing?.postingFinished != nil,
                              "cursorObserved": timing?.cursorObserved != nil])
                    throw Stop.delivery
                }
                guard now() < deadline else { throw Stop.timeout }
                try await Task.sleep(for: .microseconds(250))
            }
        }
        try emit(["kind": "editor", "target": "TextEdit",
                  "version": Bundle(url: Probe.applicationURL)?.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "unknown"])
        try await Task.sleep(for: .milliseconds(180))
        for (block, sequence) in ([["ordinary", "correction", "long"]] + order).enumerated() {
            for name in sequence {
                guard let clip = clips[name], state == .idle else { throw Stop.input }
                attempt += 1
                stage = "before"
                try editor.require(editor.before)
                editor.written = nil
                editor.transcript = nil
                editor.attempts = 0
                resultCount = 0
                notice = nil
                surface.firstRecording = nil
                coordinator.timingBuffer.clear()
                audio.clip = clip
                stage = "press"
                let press = now()
                shortcuts.onPress?(.holdToTalk)
                try await wait(.listening)
                guard let first = audio.first, let recorded = surface.firstRecording else { throw Stop.coverage }
                // Let the already supplied PCM drain before invoking the same
                // callback used for an accepted hold-to-talk release.
                try await Task.sleep(for: .milliseconds(15))
                stage = "release"
                let release = now()
                shortcuts.onRelease?(.holdToTalk)
                try await wait(.idle)
                stage = "verify"
                guard let inserted = editor.written, let spoken = editor.transcript,
                      resultCount == 1, editor.attempts == 1, audio.stops == attempt, arbiter.activeKind == nil,
                      surface.fallbackAttempts == 0, coordinator.timingBuffer.samples.count == 1,
                      let timing = coordinator.timingBuffer.samples.first, timing.outcome == .cursorConfirmed,
                      let cursor = timing.cursorObserved else { throw Stop.delivery }
                let expected = editor.before + inserted
                try editor.require(expected)
                let verified = now()
                editor.before = expected
                var row: [String: Any] = ["kind": "readback", "block": block, "index": attempt, "clip": name,
                    "releaseToReadback": verified - release, "pressToFirstFrame": first - press,
                    "pressToHUDRequest": recorded - press, "stopToCursor": cursor,
                    "exactWords": Clip.words(spoken) == clip.expected, "exactBytes": true, "posts": editor.attempts]
                for interval in DictationStopTiming.Interval.allCases {
                    if let duration = interval.duration(in: timing) { row[String(describing: interval)] = duration }
                }
                try emit(row)
            }
        }
        stage = "settle"
        try await Task.sleep(for: .milliseconds(200))
        try editor.require(editor.before)
        stage = "cleanup"
    }
}
