// Opt-in only. Never asks for microphone access or initiates sleep. Actual
// microphone samples end at the device callback, before the speech queue.
import AppKit
import Foundation
@testable import Cadence

private enum Failure: Error { case arguments, microphone, start, expired, unexpectedTake, noFrames }

private final class DiscardingInput: AudioCaptureServing, CaptureInterruptionObserving {
    private let device = AudioCaptureService()
    private(set) var starts = 0
    private(set) var stoppedFrames = [Int]()

    func startCapture(chunkHandler: @escaping @Sendable (AudioChunk, Double) -> Void) throws {
        guard JourneyAudio(live: true).canBegin else { throw Failure.microphone }
        try device.startCapture { _, _ in }
        starts += 1
    }
    func stopCapture() -> AudioCaptureSessionMetrics {
        let metrics = device.stopCapture()
        stoppedFrames.append(metrics.frameCount)
        return metrics
    }
    func observeCaptureInterruption(_ handler: @escaping @Sendable () -> Void) {
        device.observeCaptureInterruption(handler)
    }
}

@main
private struct SessionAudio {
    @MainActor
    static func main() async throws {
        NSApplication.shared.setActivationPolicy(.prohibited)
        let args = CommandLine.arguments
        let folder: URL?
        if args.count == 2, args[1] == "--rehearse" {
            folder = nil
        } else if args.count == 3, args[1] == "--observe", let uuid = UUID(uuidString: args[2]) {
            let path = URL(fileURLWithPath: "/private/tmp/cadence-sleep-" + uuid.uuidString)
            let properties = try path.resourceValues(forKeys: [.isDirectoryKey, .isSymbolicLinkKey])
            guard properties.isDirectory == true, properties.isSymbolicLink == false,
                  try Data(contentsOf: path.appendingPathComponent("disposable")) == Data(args[2].utf8)
            else { throw Failure.arguments }
            folder = path
        } else {
            throw Failure.arguments
        }

        let input = DiscardingInput()
        let permissions = DictationPermissionsFake()
        let arbiter = VoiceSessionArbiter()
        let engine = DictationEngineFake()
        let recorder = DictationEndingRecorder(
            capture: input, engine: engine, arbiter: arbiter, permissions: permissions, isCurrent: { true }
        )
        defer { recorder.discard() }
        let workspace = folder == nil ? NotificationCenter() : NSWorkspace.shared.notificationCenter
        var slept = false, woke = false, discarded = false
        let observer = DesktopSessionEvents.observe(workspace: workspace, system: NotificationCenter(), suspend: { name in
            if name == NSWorkspace.willSleepNotification { slept = true }
            if recorder.phase == .recording {
                discarded = true
                recorder.discard()
            }
        }, refresh: { name in
            if name == NSWorkspace.didWakeNotification && slept { woke = true }
        })
        defer { observer.cancel() }

        func start() async throws {
            recorder.start()
            let end = ContinuousClock.now + .seconds(3)
            while recorder.phase == .starting && .now < end { await Task.yield() }
            guard recorder.phase == .recording else { throw Failure.start }
            try await Task.sleep(for: .milliseconds(550))
            guard recorder.phase == .recording else { throw Failure.start }
        }

        try await start()
        guard let first = recorder.takeID else { throw Failure.start }
        if let folder {
            try Data("ready".utf8).write(to: folder.appendingPathComponent("audio"), options: .withoutOverwriting)
            // Fail closed if the operator never enters sleep. No open-ended recording.
            let before = ContinuousClock.now + .seconds(9)
            while !slept && .now < before { try await Task.sleep(for: .milliseconds(50)) }
            guard slept else { throw Failure.expired }
            let after = ContinuousClock.now + .seconds(140)
            while !woke && .now < after { try await Task.sleep(for: .milliseconds(150)) }
        } else {
            workspace.post(name: NSWorkspace.willSleepNotification, object: nil)
            workspace.post(name: NSWorkspace.didWakeNotification, object: nil)
        }
        try await Task.sleep(for: .milliseconds(700))
        guard slept, woke, discarded, input.starts == 1, input.stoppedFrames.count == 1,
              input.stoppedFrames[0] > 0, recorder.takeID == nil, recorder.phase == .idle,
              arbiter.activeKind == nil, engine.samples.isEmpty else { throw Failure.unexpectedTake }

        try await start()
        recorder.discard(takeID: first)
        guard recorder.phase == .recording, recorder.takeID != first else { throw Failure.unexpectedTake }
        recorder.discard()
        let settle = ContinuousClock.now + .seconds(3)
        while arbiter.activeKind != nil && .now < settle { await Task.yield() }
        guard input.starts == 2, input.stoppedFrames.count == 2, input.stoppedFrames[1] > 0,
              arbiter.activeKind == nil, recorder.phase == .idle, engine.samples.isEmpty else { throw Failure.noFrames }
        print("session_source=\(folder == nil ? "private" : "workspace") starts=2 stops=2 automatic_restarts=0")
        print("built_in_frames=\(input.stoppedFrames) speech_samples=0 retired_cancel_rejected=true")
    }
}
