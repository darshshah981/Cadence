// Opt in. Inspect only this process's own nonactivating HUD. No desktop,
// audio device, general pasteboard, real shortcut, transcription or editor.
import AppKit
import CoreMedia
import QuartzCore
import ScreenCaptureKit
@testable import Cadence

private enum Failure: Error {
    case arguments, permission, panel, stream, timestamps, target, startup, acknowledgement
    case baseline, waveform, ownership, cancellation, isolation, clock
}

@MainActor
private final class NoTarget: ApplicationTargetAuthorizing {
    func capture(source: ApplicationTargetCapture.Source) async throws -> ApplicationTargetCapture {
        throw ApplicationTargetAuthorityError.noExternalTarget
    }
    func verify(_ capture: ApplicationTargetCapture) async throws { throw Failure.target }
    func activate(_ capture: ApplicationTargetCapture) -> Bool { false }
    func enrich(processIdentifier: Int32, bundleIdentifier: String?) -> ApplicationProcessIdentity? { nil }
    func enrichCapture(id: UUID, processIdentifier: Int32, bundleIdentifier: String?) -> ApplicationTargetCapture? { nil }
    func matchesCurrent(_ identity: ApplicationProcessIdentity) -> Bool { false }
}

private final class NoDelivery: TextInsertionServing, DictationPasteboardWriting {
    private(set) var attempts = 0
    let changeCount = 0
    func replaceContents(with text: String) -> Bool { attempts += 1; return false }
    func insert(_ text: String) async throws { attempts += 1; throw Failure.target }
    func pressReturn(into capture: ApplicationTargetCapture, whileCurrent: @MainActor () -> Bool) async throws {
        attempts += 1
        throw Failure.target
    }
    func deleteLastInsertion() async throws { attempts += 1; throw Failure.target }
}

private enum Clock {
    static let scale: Double = {
        var info = mach_timebase_info_data_t()
        mach_timebase_info(&info)
        return Double(info.numer) / Double(info.denom) * 1e-9
    }()
    static func seconds(_ ticks: UInt64 = mach_absolute_time()) -> Double { Double(ticks) * scale }
}

private struct Frame: Codable {
    let at: Double
    let width: Int
    let ink: Int
    let contrast: Int
    let left: Int
    let middle: Int
    let right: Int
}

private final class Pixels: NSObject, SCStreamOutput, SCStreamDelegate, @unchecked Sendable {
    private let lock = NSLock()
    private var frames: [Frame] = []
    private var failed = false
    func stream(_ stream: SCStream, didStopWithError error: any Error) { lock.withLock { failed = true } }

    func take() throws -> [Frame] {
        try lock.withLock {
            guard !failed else { throw Failure.stream }
            let result = frames
            frames.removeAll(keepingCapacity: true)
            return result
        }
    }

    func stream(_ stream: SCStream, didOutputSampleBuffer sampleBuffer: CMSampleBuffer,
                of type: SCStreamOutputType) {
        guard type == .screen, sampleBuffer.isValid,
              let meta = (CMSampleBufferGetSampleAttachmentsArray(sampleBuffer, createIfNecessary: false)
                            as? [[SCStreamFrameInfo: Any]])?.first,
              let status = meta[.status] as? NSNumber, status.intValue == SCFrameStatus.complete.rawValue
        else { return }
        guard let time = meta[.displayTime] as? NSNumber, time.uint64Value > 0,
              let buffer = sampleBuffer.imageBuffer,
              CVPixelBufferGetPixelFormatType(buffer) == kCVPixelFormatType_32BGRA,
              CVPixelBufferLockBaseAddress(buffer, .readOnly) == kCVReturnSuccess else {
            lock.withLock { failed = true }
            return
        }
        defer { CVPixelBufferUnlockBaseAddress(buffer, .readOnly) }
        let w = CVPixelBufferGetWidth(buffer), h = CVPixelBufferGetHeight(buffer)
        guard let pixels = CVPixelBufferGetBaseAddress(buffer), w == 800, h == 88 else {
            lock.withLock { failed = true }
            return
        }
        let rowBytes = CVPixelBufferGetBytesPerRow(buffer)
        var lo = w, hi = 0, ink = 0
        var parts = [0, 0, 0]
        for y in 0..<h {
            let row = pixels.advanced(by: y * rowBytes).assumingMemoryBound(to: UInt8.self)
            for x in 0..<w where row[4*x+3] > 192 {
                lo = min(x, lo)
                hi = max(x, hi)
                ink += 1
                if row[4*x] > 166 && row[4*x+1] > 166 && row[4*x+2] > 166 {
                    parts[min(2, x * 3 / w)] += 1
                }
            }
        }
        let frame = Frame(at: Clock.seconds(time.uint64Value), width: max(0, hi - lo + 1),
                          ink: ink, contrast: parts.reduce(0, +), left: parts[0], middle: parts[1], right: parts[2])
        lock.withLock { frames.append(frame) }
    }
}

/// Keep recognition suspended independently of the meter. The first
/// preroll frame owns the blocked consumer until session cancellation.
private actor Backlog {
    private(set) var blockedSince: Double?
    func hold() async {
        guard !Task.isCancelled else { return }
        blockedSince = Clock.seconds()
        try? await Task.sleep(for: .seconds(2))
        blockedSince = nil
    }
}

@MainActor
private final class Refresh: NSObject {
    var times: [Double] = []
    @objc func tick(_ link: CADisplayLink) {
        if link.timestamp > (times.last ?? 0) { times.append(link.timestamp) }
    }
}

@main @MainActor
private enum Display {
    static func main() {
        setbuf(stdout, nil)
        let app = NSApplication.shared
        app.setActivationPolicy(.accessory)
        Task { @MainActor in
            do {
                guard CommandLine.arguments.count == 2, ["--pilot", "--measure", "--backlog"].contains(CommandLine.arguments[1])
                else { throw Failure.arguments }
                guard CGPreflightScreenCaptureAccess() else { throw Failure.permission }
                guard NSImage(named: "HUDLogo") != nil else { throw Failure.isolation }
                try await run(pilot: CommandLine.arguments[1] == "--pilot",
                              backlog: CommandLine.arguments[1] == "--backlog")
                exit(0)
            } catch {
                let system = error as NSError
                print("STOP", (error as? Failure).map(String.init(describing:)) ?? "platform",
                      system.domain, system.code)
                exit(1)
            }
        }
        app.run()
    }

    static func write<T: Encodable>(_ value: T) throws {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        let line = try encoder.encode(value)
        FileHandle.standardOutput.write(line + Data([10]))
    }

    struct Observation: Codable {
        let index: Int
        let start, level, received: Double
        let firstDraw: Double?
        let idle, settled: Frame
        let acknowledgement, waveform: Frame?
        let refresh: [Double]
        let maxHz: Int
        let builtIn: Bool
        let backingScale: Double
        let blockedSince: Double?
        let blockedThrough: Double?
        let queuedFrames: Int?
    }

    static func run(pilot: Bool, backlog: Bool) async throws {
        let name = "local.cadence.presentation." + UUID().uuidString
        guard let defaults = UserDefaults(suiteName: name) else { throw Failure.isolation }
        defer { defaults.removePersistentDomain(forName: name) }
        defaults.set(100, forKey: "Cadence.holdHintRecordingCount")
        HUDPositionStore(defaults: defaults).save(.topRight)
        let capture = DictationAudioFake(), keys = DictationHotkeyFake()
        let sink = NoDelivery(), hud = HUDWindowController(defaults: defaults, appearancePreference: .dark)
        let engine = DictationEngineFake()
        let stall = Backlog()
        if backlog { engine.beforeAppend = { await stall.hold() } }
        let coordinator = DictationCoordinator(hotkeyService: keys, permissionsService: DictationPermissionsFake(),
            audioCaptureService: capture, transcriptionEngine: engine, textInsertionService: sink,
            hudController: hud, analytics: AnalyticsService(isEnabled: false), feedbackService: DictationFeedbackFake(),
            sessionArbiter: VoiceSessionArbiter(), targetAuthority: NoTarget(),
            personalizationStore: PersonalizationStore(defaults: defaults), pasteboardWriter: sink, hintDefaults: defaults)
        var listening = false
        var levelReceived = 0.0
        coordinator.onStateChange = { listening = $0 == .listening }
        coordinator.onHUDChange = { state in
            if state.waveformLevels.contains(where: { $0 > 0 }) && levelReceived == 0 {
                levelReceived = Clock.seconds()
            }
        }
        guard let foreground = NSWorkspace.shared.frontmostApplication?.processIdentifier,
              foreground != getpid() else { throw Failure.isolation }
        func stillInBackground() -> Bool {
            !NSApp.isActive && NSApp.keyWindow == nil &&
                NSWorkspace.shared.frontmostApplication?.processIdentifier == foreground
        }
        hud.update(with: .logoIdle)
        defer { hud.update(with: .idle) }
        try await Task.sleep(for: .milliseconds(480))
        let panels = NSApp.windows.filter { $0.isVisible && $0.styleMask.contains(.nonactivatingPanel) }
        guard panels.count == 1, let panel = panels.first, panel.windowNumber > 0,
              panel.level == .statusBar, let screen = panel.screen,
              let displayNumber = screen.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber,
              stillInBackground() else { throw Failure.panel }
        panel.ignoresMouseEvents = true
        let displayID = displayNumber.uint32Value
        let builtIn = CGDisplayIsBuiltin(displayID) != 0
        let number = panel.windowNumber
        let shareable = try await SCShareableContent.excludingDesktopWindows(true, onScreenWindowsOnly: true)
        guard let own = shareable.windows.first(where: {
            $0.windowID == UInt32(number) && $0.owningApplication?.processID == getpid()
        }), NSApp.window(withWindowNumber: number) === panel else { throw Failure.ownership }
        let config = SCStreamConfiguration()
        config.width = 800
        config.height = 88
        config.minimumFrameInterval = CMTime(value: 1, timescale: 120)
        config.pixelFormat = kCVPixelFormatType_32BGRA
        config.ignoreShadowsSingleWindow = true
        config.showsCursor = false
        config.capturesAudio = false
        config.queueDepth = 5
        let output = Pixels()
        let stream = SCStream(filter: SCContentFilter(desktopIndependentWindow: own),
                              configuration: config, delegate: output)
        try stream.addStreamOutput(output, type: .screen,
                                   sampleHandlerQueue: DispatchQueue(label: "local.cadence.only-own-hud"))
        let refresh = Refresh()
        let link = screen.displayLink(target: refresh, selector: #selector(Refresh.tick(_:)))
        link.preferredFrameRateRange = .init(minimum: 60, maximum: Float(max(60, screen.maximumFramesPerSecond)),
                                             preferred: Float(max(60, screen.maximumFramesPerSecond)))
        link.add(to: .main, forMode: .common)
        defer { link.invalidate() }
        try await stream.startCapture()
        do {
            try await Task.sleep(for: .milliseconds(300))
            let startFrames = try output.take()
            guard let idle = startFrames.last, idle.ink > 0, abs(Clock.seconds() - CACurrentMediaTime()) < 0.002,
                  abs(Clock.seconds() - Double(DispatchTime.now().uptimeNanoseconds) * 1e-9) < 0.002,
                  !refresh.times.isEmpty else { throw Failure.clock }
            if pilot { try write(startFrames) }
            let pulse = AudioChunk(samples: (0..<1024).map {
                Float(0.85 * sin(Double($0) * 0.137))
            }, frameCount: 1024, sampleRate: 16_000)
            var quietReference: Frame?
            for index in 0..<(pilot ? 3 : 103) {
                guard stillInBackground(), !listening, sink.attempts == 0,
                      CGDisplayIsActive(displayID) != 0, CGDisplayIsAsleep(displayID) == 0,
                      panel.isVisible, panel.windowNumber == number, panel.screen === screen,
                      !panel.frame.contains(NSEvent.mouseLocation) else { throw Failure.isolation }
                // Never keep flashing the fixture when someone resumes work.
                for event in [CGEventType.keyDown, .leftMouseDown, .rightMouseDown, .mouseMoved] {
                    guard CGEventSource.secondsSinceLastEventType(.hidSystemState, eventType: event) > 3 else {
                        throw Failure.isolation
                    }
                }
                refresh.times.removeAll(keepingCapacity: true)
                let before = try output.take().last ?? idle
                let start = Clock.seconds()
                keys.onPress?(.holdToTalk)
                // The entrance can run for 0.72 × 340 ms + 420 ms and longer
                // with dropped frames. Do not interpret its fading bars as audio.
                try await Task.sleep(for: .milliseconds(875 + index * 7 % 27))
                guard listening, capture.startCount == index + 1, let emit = capture.handler,
                      let session = coordinator.cancellableSessionID else { throw Failure.startup }
                let active = try output.take()
                guard let base = active.last,
                      !hud.viewModel.hasPendingWaveformAnimation,
                      hud.viewModel.displayBars.allSatisfy({ $0 == 0 }),
                      hud.viewModel.previousPresentation == nil else { throw Failure.baseline }
                if let reference = quietReference {
                    guard reference.width == base.width, abs(reference.contrast - base.contrast) <= 2,
                          abs(reference.ink - base.ink) <= 4 else { throw Failure.baseline }
                } else { quietReference = base }
                var blockedSince: Double?
                if backlog {
                    let preroll = AudioChunk(isPreroll: true, samples: Array(repeating: 0, count: 1024),
                                             frameCount: 1024, sampleRate: 16_000)
                    emit(preroll, 0)
                    for _ in 0..<100 {
                        if let entered = await stall.blockedSince { blockedSince = entered; break }
                        try await Task.sleep(for: .milliseconds(1))
                    }
                    guard blockedSince != nil else { throw Failure.startup }
                    // Queue a further 1.024 seconds while the first append is suspended.
                    for _ in 0..<16 { emit(preroll, 0) }
                }
                levelReceived = 0
                let level = Clock.seconds()
                emit(pulse, 0.9)
                try await Task.sleep(for: .milliseconds(289))
                let response = try output.take()
                // Read the session-owned draw after capture, without observing the render loop.
                let firstDraw = hud.viewModel.state.waveformDrawing?.elapsed(since: 0).map { Double($0) * 1e-9 }
                let blockedThrough = backlog ? Clock.seconds() : nil
                guard await stall.blockedSince == blockedSince else { throw Failure.startup }
                guard let cancelled = coordinator.cancelDictation(sessionID: session) else { throw Failure.cancellation }
                await cancelled.value
                try await Task.sleep(for: .milliseconds(480))
                guard stillInBackground(), panel.screen === screen,
                      capture.stopCount == index + 1, sink.attempts == 0, !listening,
                      await stall.blockedSince == nil else { throw Failure.cancellation }
                if pilot {
                    try write([start, level, levelReceived, Double(screen.maximumFramesPerSecond)])
                    try write(before)
                    try write(active)
                    try write(base)
                    try write(response)
                    try write(refresh.times)
                } else {
                    guard abs(idle.width - before.width) <= 1, before.ink > 0, base.ink > 0,
                          base.width >= before.width * 2, base.contrast > 0,
                          levelReceived >= level, levelReceived < Clock.seconds()
                    else { throw Failure.baseline }
                    // A handful of antialiased pixels, first paint of an enlarged
                    // transparent panel or a no-op screen update do not count.
                    let ack = active.first { $0.at >= start && $0.width >= before.width + 4 &&
                        $0.ink >= before.ink + 100 }
                    let wave = response.first { $0.at >= level && $0.width == base.width &&
                        abs($0.ink - base.ink) <= 4 && $0.contrast >= base.contrast + 12 }
                    let counts = refresh.times
                    guard let first = counts.first, let last = counts.last,
                          first <= start + 0.050, last > level + 0.250,
                          zip(active, active.dropFirst()).allSatisfy({ $0.at <= $1.at }),
                          zip(response, response.dropFirst()).allSatisfy({ $0.at <= $1.at })
                    else { throw Failure.clock }
                    try write(Observation(index: index, start: start, level: level, received: levelReceived,
                        firstDraw: firstDraw, idle: before, settled: base, acknowledgement: ack, waveform: wave,
                        refresh: counts.filter { $0 >= start - 0.030 && $0 <= level + 0.250 },
                        maxHz: screen.maximumFramesPerSecond, builtIn: builtIn,
                        backingScale: Double(screen.backingScaleFactor), blockedSince: blockedSince,
                        blockedThrough: blockedThrough, queuedFrames: backlog ? 16 * 1024 : nil))
                }
            }
            try await stream.stopCapture()
        } catch {
            try? await stream.stopCapture()
            throw error
        }
    }
}
