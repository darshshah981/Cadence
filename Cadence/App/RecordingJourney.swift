#if DEBUG
import AVFoundation
import CoreAudio
import Foundation
import SwiftUI

/// Interactive verification of the real status menu and coordinator. Opt-in
/// only in the isolated Settings fixture. Opening the app never starts audio.
/// No editor, provider credentials or writing transport are attached.
@MainActor
final class RecordingJourney: ObservableObject, ScribeContextServing, DictationPermissionsServing {
    enum Stage: String, CaseIterable { case permission, target, provider, speech, ready }
    @Published private(set) var waiting: Stage?
    @Published private(set) var cancelled = 0
    @Published private(set) var replays = 0
    @Published private(set) var stage = Stage.ready
    var retired: LocalRecordingMenuAction?
    let audio: JourneyAudio
    lazy var engine = JourneySpeech(journey: self)

    static func requested() -> RecordingJourney? {
        let args = ProcessInfo.processInfo.arguments
        guard ScribeLaunchFixtures.current == .settings, ScribeLaunchFixtures.onboardingJourneyID == nil,
              let index = args.firstIndex(of: "--recording-journey"), args.indices.contains(index + 1),
              UUID(uuidString: args[index + 1]) != nil else { return nil }
        return RecordingJourney(live: args.contains("--live-builtin-input"))
    }

    private init(live: Bool) { audio = JourneyAudio(live: live) }

    func makeCoordinator(arbiter: VoiceSessionArbiter, personalization: PersonalizationStore,
                         performance: ScribePerformanceRecorder, configuration: TranscriptionConfiguration) -> ScribeCoordinator {
        let provider = MockScribeProvider(responses: [
            .success("Please review the proposal before our meeting tomorrow."),
            .success("Please review the proposal tomorrow.")
        ])
        return ScribeCoordinator(
            audioCaptureService: audio, recordingPermissions: self, transcriptionEngine: engine, provider: provider,
            providerActionResolver: { [weak self] in
                try await self?.hold(.provider)
                return ScribeProviderActionSnapshot(provider: provider, destination: .legacyLocal)
            }, contextService: self, sessionArbiter: arbiter, personalizationStore: personalization,
            performanceRecorder: performance, transcriptionConfiguration: configuration
        )
    }

    func select(_ value: Stage) { stage = value }
    func replay(in model: AppModel) {
        guard let retired else { return }
        replays += 1
        model.performLocalRecordingAction(retired)
    }

    func hold(_ boundary: Stage) async throws {
        guard stage == boundary else { return }
        waiting = boundary
        defer { waiting = nil }
        do { try await Task.sleep(for: .seconds(90)) }
        catch { cancelled += 1; throw error }
        // A forgotten check must never turn into a recording when its wait expires.
        throw CancellationError()
    }

    func snapshot() -> PermissionsSnapshot {
        .init(microphoneGranted: stage != .permission && audio.canBegin,
              accessibilityGranted: true, inputMonitoringGranted: true, screenRecordingGranted: false)
    }
    func requestMicrophoneAccess() async -> Bool {
        try? await hold(.permission)
        return false
    }
    func prepareTarget() async throws { try await hold(.target) }
    func capture() throws -> ScribeContextSnapshot {
        let id = UUID()
        let target = ApplicationTargetCapture(
            id: id, process: .init(processIdentifier: 42, bundleIdentifier: "example.invalid.fixture",
                                    bundleURL: URL(fileURLWithPath: "/Applications/Fixture.app"),
                                    incarnation: UUID(), launchDate: Date(timeIntervalSince1970: 1)),
            identityRevision: 1, captureRevision: 1, source: .scribeAccessibility, displayName: "Fixture"
        )
        return .init(id: id, target: .init(processIdentifier: 42, bundleIdentifier: target.process.bundleIdentifier),
                     scope: .none, selectedText: "", verificationToken: id.uuidString,
                     recognitionSignature: nil, applicationTarget: target)
    }
    func verifyTarget(for capture: ScribeContextSnapshot) throws -> Bool {
        capture.verificationToken == capture.id.uuidString
    }
    func insert(_ text: String, for capture: ScribeContextSnapshot) async throws -> Bool {
        throw ScribeContextError.targetChanged
    }
    func clear(_ capture: ScribeContextSnapshot) {}
    func discardPreparedTarget() {}
}

actor JourneySpeech: TranscriptionEngine {
    private weak var journey: RecordingJourney?
    private var utterances = 0
    init(journey: RecordingJourney) { self.journey = journey }
    func updateConfiguration(_ configuration: TranscriptionConfiguration) async throws {}
    func isPrepared() async -> Bool { true }
    func prepare() async throws {}
    func startSession() async throws { try await journey?.hold(.speech) }
    func appendAudio(_ chunk: AudioChunk) async {}
    func previewTranscript() async -> PreviewTranscript? { nil }
    func cancelSession() async {}
    func statusSummary() async -> String { "Local recording check" }
    func finishSession(metrics: AudioCaptureSessionMetrics) async throws -> FinalTranscript {
        defer { utterances += 1 }
        let text = utterances == 0 ? "Ask for a review of the proposal before our meeting tomorrow." : "Make it shorter."
        return .init(rawText: text, cleanedText: text, duration: metrics.duration)
    }
}

/// Only timing, levels and callback counts leave the real capture. No room
/// samples reach the speech engine, a file, the clipboard or a provider.
final class JourneyAudio: AudioCaptureServing, CaptureInterruptionObserving, @unchecked Sendable {
    private let device: AudioCaptureService?
    private let lock = NSLock()
    private var starts = 0, stops = 0, frames = 0
    var permission: String {
        guard device != nil else { return "synthetic" }
        switch AVCaptureDevice.authorizationStatus(for: .audio) {
        case .authorized: return "granted"
        case .notDetermined: return "undecided"
        case .restricted: return "restricted"
        case .denied: return "denied"
        @unknown default: return "unknown"
        }
    }
    var canBegin: Bool { device == nil || (permission == "granted" && Self.builtInInput()) }
    private static func builtInInput() -> Bool {
        func property(_ object: AudioObjectID, _ selector: AudioObjectPropertySelector) -> UInt32? {
            var address = AudioObjectPropertyAddress(mSelector: selector, mScope: kAudioObjectPropertyScopeGlobal,
                                                     mElement: kAudioObjectPropertyElementMain)
            var size = UInt32(MemoryLayout<UInt32>.size)
            var value: UInt32 = 0
            guard AudioObjectGetPropertyData(object, &address, 0, nil, &size, &value) == noErr,
                  size == MemoryLayout<UInt32>.size else { return nil }
            return value
        }
        guard let input = property(AudioObjectID(kAudioObjectSystemObject), kAudioHardwarePropertyDefaultInputDevice)
        else { return false }
        return property(input, kAudioDevicePropertyTransportType) == kAudioDeviceTransportTypeBuiltIn
    }
    var status: String {
        lock.withLock { "\(device == nil ? "fixture" : "input") \(starts)/\(stops) frames \(frames)" }
    }
    init(live: Bool) { device = live ? AudioCaptureService() : nil }
    func observeCaptureInterruption(_ handler: @escaping @Sendable () -> Void) {
        device?.observeCaptureInterruption(handler)
    }
    func startCapture(chunkHandler: @escaping @Sendable (AudioChunk, Double) -> Void) throws {
        if let device {
            guard canBegin else { throw CancellationError() }
            try device.startCapture { [weak self] chunk, level in
                guard let self else { return }
                self.lock.withLock { self.frames += chunk.frameCount }
                chunkHandler(.init(samples: Array(repeating: 0, count: chunk.frameCount),
                                   frameCount: chunk.frameCount, sampleRate: chunk.sampleRate), level)
            }
        } else {
            chunkHandler(.init(samples: [Float](repeating: 0, count: 16_000),
                               frameCount: 16_000, sampleRate: 16_000), 0.3)
        }
        lock.withLock { starts += 1 }
    }
    func stopCapture() -> AudioCaptureSessionMetrics {
        let actual = device?.stopCapture()
        lock.withLock { stops += 1 }
        // Deterministic speech classification lets the same scenario run in silence.
        return .init(duration: actual?.duration ?? 1, frameCount: actual?.frameCount ?? 16_000,
                     sampleRate: 16_000, speechDetected: true, speechFrameCount: actual?.frameCount ?? 16_000,
                     peakLevel: 0.5)
    }
}

struct RecordingJourneyMenu: View {
    @ObservedObject var journey: RecordingJourney
    @ObservedObject var model: AppModel

    var body: some View {
        Divider()
        Text("Probe \(journey.waiting?.rawValue ?? "idle") cancelled \(journey.cancelled) replays \(journey.replays)")
        Text("Probe \(journey.audio.status) allowed \(journey.audio.canBegin ? "yes" : "no")")
        Text("Probe microphone \(journey.audio.permission)")
        ForEach(RecordingJourney.Stage.allCases, id: \.self) { stage in
            Button("Probe start \(stage.rawValue)") { model.beginRecordingJourney(stage) }
        }
        Button("Probe replay old cancel") { journey.replay(in: model) }
        Divider()
    }
}
#endif
