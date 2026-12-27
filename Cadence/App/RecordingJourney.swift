#if DEBUG
import AVFoundation
import CoreAudio
import CryptoKit
import Foundation
import SwiftUI

/// Interactive verification of the real status menu and coordinator. Opt-in
/// only in the isolated Settings fixture. Opening the app never starts audio.
/// No editor, provider credentials or writing transport are attached.
@MainActor
final class RecordingJourney: ObservableObject, ScribeContextServing, DictationPermissionsServing,
                              ApplicationTargetAuthorizing, TextInsertionServing, DictationPasteboardWriting {
    enum Stage: String, CaseIterable { case permission, target, provider, speech, ready }
    @Published private(set) var waiting: Stage?
    @Published private(set) var cancelled = 0
    @Published private(set) var replays = 0
    @Published private(set) var stage = Stage.ready
    var retired: LocalRecordingMenuAction?
    let audio: JourneyAudio
    let systemAudio: JourneySystemAudio
    let id: UUID
    let meetingReview: Bool
    var systemAccess = true
    var meetingDirectory: URL {
        (JourneyMeetingLoad.current?.temporaryRoot ?? FileManager.default.temporaryDirectory)
            .appendingPathComponent("CadenceRecordingChecks", isDirectory: true)
            .appendingPathComponent(id.uuidString, isDirectory: true)
    }
    lazy var engine = JourneySpeech(journey: self)

    static func requested() -> RecordingJourney? {
        guard let id = ScribeLaunchFixtures.recordingJourneyID else { return nil }
        return RecordingJourney(id: id)
    }

    private init(id: UUID) {
        let arguments = ProcessInfo.processInfo.arguments
        self.id = id
        meetingReview = ScribeLaunchFixtures.meetingJourneyID != nil
        audio = JourneyAudio(live: arguments.contains("--live-builtin-input"))
        systemAudio = JourneySystemAudio(live: meetingReview && arguments.contains("--live-system-input"))
    }

    func makeCoordinator(arbiter: VoiceSessionArbiter, personalization: PersonalizationStore,
                         performance: ScribePerformanceRecorder, configuration: TranscriptionConfiguration) -> ScribeCoordinator {
        let responses: [MockScribeProvider.Response]
        if ProcessInfo.processInfo.arguments.contains("--review-speech") {
            responses = [.success("Please review the file APIClient.swift."), .failure(.timedOut)]
        } else {
            responses = [.success("Please review the proposal before our meeting tomorrow."),
                         .success("Please review the proposal tomorrow.")]
        }
        let provider = MockScribeProvider(responses: responses)
        return ScribeCoordinator(
            audioCaptureService: audio, recordingPermissions: self, transcriptionEngine: engine, provider: provider,
            providerActionResolver: { [weak self] in
                try await self?.hold(.provider)
                return ScribeProviderActionSnapshot(provider: provider, destination: .legacyLocal)
            }, contextService: self, sessionArbiter: arbiter, personalizationStore: personalization,
            performanceRecorder: performance, transcriptionConfiguration: configuration
        )
    }

    // The production dictation coordinator receives no external target,
    // editor or system pasteboard, even if the fixture finishes unexpectedly.
    var changeCount: Int { 0 }
    func replaceContents(with text: String) -> Bool { false }
    func capture(source: ApplicationTargetCapture.Source) async throws -> ApplicationTargetCapture {
        throw ApplicationTargetAuthorityError.noExternalTarget
    }
    func verify(_ capture: ApplicationTargetCapture) async throws { throw ScribeContextError.targetChanged }
    func activate(_ capture: ApplicationTargetCapture) -> Bool { false }
    func enrich(processIdentifier: Int32, bundleIdentifier: String?) -> ApplicationProcessIdentity? { nil }
    func enrichCapture(id: UUID, processIdentifier: Int32, bundleIdentifier: String?) -> ApplicationTargetCapture? { nil }
    func matchesCurrent(_ identity: ApplicationProcessIdentity) -> Bool { false }

    func insert(_ text: String) async throws { throw ScribeContextError.targetChanged }
    func pressReturn(into capture: ApplicationTargetCapture, whileCurrent: @MainActor () -> Bool) async throws { throw ScribeContextError.targetChanged }
    func deleteLastInsertion() async throws { throw ScribeContextError.targetChanged }

    func makeDictation(arbiter: VoiceSessionArbiter, defaults: UserDefaults, hud: HUDWindowController,
                       hotkeys: HotkeyService, personalization: PersonalizationStore) -> DictationCoordinator {
        DictationCoordinator(
            hotkeyService: hotkeys, permissionsService: self, audioCaptureService: audio,
            transcriptionEngine: engine, textInsertionService: self, hudController: hud,
            analytics: AnalyticsService(isEnabled: false),
            feedbackService: SoundFeedbackService(isActivationEnabled: false, isCompletionEnabled: false),
            sessionArbiter: arbiter, targetAuthority: self, personalizationStore: personalization,
            pasteboardWriter: self, hintDefaults: defaults
        )
    }

    var retiredEnding: UUID?
    private(set) var withdrawn = false
    func setAccess(_ granted: Bool) { withdrawn = !granted }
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
        .init(microphoneGranted: !withdrawn && stage != .permission && audio.canBegin,
              accessibilityGranted: true, inputMonitoringGranted: true,
              screenRecordingGranted: meetingReview && systemAccess && systemAudio.canBegin)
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
    init(journey: RecordingJourney? = nil) { self.journey = journey }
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
        let first = ProcessInfo.processInfo.arguments.contains("--review-speech")
            ? "Please review the file literal pascal case capital A capital P capital I client dot swift end literal."
            : "Ask for a review of the proposal before our meeting tomorrow."
        let text = utterances == 0 ? first : "Make it shorter."
        return .init(rawText: text, cleanedText: text, duration: metrics.duration)
    }
}

/// Timed replay for the private, offline resource study. This adapter has no
/// device or selectable input. A conflicting live flag must fail before startup.
final class JourneyMeetingLoad: AudioCaptureServing, @unchecked Sendable {
    static let current: JourneyMeetingLoad? = {
        let args = ProcessInfo.processInfo.arguments
        guard args.contains("--synthetic-meeting-load") else { return nil }
        guard let id = ScribeLaunchFixtures.meetingJourneyID else { exit(64) }
        let pilot = args.contains("--load-pilot")
        let expected = ["--scribe-fixture", "settings", "--recording-journey", id.uuidString,
                        "--meeting-review", "--synthetic-meeting-load"] + (pilot ? ["--load-pilot"] : [])
        let root = URL(fileURLWithPath: "/private/tmp", isDirectory: true).resolvingSymlinksInPath()
            .appendingPathComponent("cadence-meeting-load-" + id.uuidString, isDirectory: true)
        let temporary = root.appendingPathComponent("tmp", isDirectory: true)
        let file = root.appendingPathComponent("speech.pcm")
        let manager = FileManager.default
        guard Array(args.dropFirst()) == expected,
              manager.homeDirectoryForCurrentUser.resolvingSymlinksInPath().path == root.path + "/home",
              manager.urls(for: .applicationSupportDirectory, in: .userDomainMask).first?
                .resolvingSymlinksInPath().path == root.path + "/home/Library/Application Support",
              let supplied = ProcessInfo.processInfo.environment["TMPDIR"],
              URL(fileURLWithPath: supplied).resolvingSymlinksInPath().path == temporary.path,
              temporary.resolvingSymlinksInPath().path == temporary.path,
              file.resolvingSymlinksInPath().path == file.path,
              (try? file.resourceValues(forKeys: [.fileSizeKey]).fileSize) == 175_116,
              let data = try? Data(contentsOf: file), data.count == 175_116,
              SHA256.hash(data: data).map({ String(format: "%02x", $0) }).joined()
                == "57ddd302e20b33dc14885d51641b41b5e68f7603cad06da504ac9bd8bf50950b" else { exit(64) }
        return JourneyMeetingLoad(pcm: data, pilot: pilot, temporaryRoot: temporary)
    }()

    // Foundation may return the login session's temporary folder even with TMPDIR set.
    let temporaryRoot: URL
    private let pilot: Bool
    private let chunks: [(AudioChunk, Double)]
    private let queue = DispatchQueue(label: "Cadence.SyntheticMeeting", qos: .userInitiated)
    private var timer: DispatchSourceTimer?
    private var sent = 0
    private var target = 0

    private init(pcm: Data, pilot: Bool, temporaryRoot: URL) {
        self.temporaryRoot = temporaryRoot
        self.pilot = pilot
        var samples = pcm.withUnsafeBytes { bytes in
            stride(from: 0, to: pcm.count, by: 2).map {
                Float(Int16(littleEndian: bytes.loadUnaligned(fromByteOffset: $0, as: Int16.self))) / 32_768
            }
        }
        samples += Array(repeating: 0, count: 8 * 16_000 - samples.count)
        self.chunks = stride(from: 0, to: samples.count, by: 320).map { offset in
            let block = Array(samples[offset..<(offset + 320)])
            return (AudioChunk(samples: block, frameCount: 320, sampleRate: 16_000),
                    Double(block.map { abs($0) }.max() ?? 0))
        }
    }

    func startCapture(chunkHandler: @escaping @Sendable (AudioChunk, Double) -> Void) throws {
        try queue.sync {
            guard timer == nil, target > 0, sent == 0 else { throw CancellationError() }
            let source = DispatchSource.makeTimerSource(queue: queue)
            timer = source
            source.schedule(deadline: .now() + .milliseconds(20), repeating: .milliseconds(20), leeway: .milliseconds(1))
            source.setEventHandler { [weak self] in
                guard let self, self.timer != nil, self.sent < self.target else { return }
                let (chunk, level) = self.chunks[self.sent % self.chunks.count]
                chunkHandler(chunk, level)
                self.sent += 1
            }
            source.resume()
        }
    }

    func stopCapture() -> AudioCaptureSessionMetrics {
        queue.sync {
            timer?.cancel()
            timer = nil
            return .init(duration: Double(sent) / 50, frameCount: sent * 320, sampleRate: 16_000,
                         speechDetected: sent > 0, speechFrameCount: sent * 320, peakLevel: 1)
        }
    }

    private func phase(_ label: String, _ count: Int = 0) {
        print("CADENCE_LOAD", label, count)
        fflush(stdout)
    }

    @MainActor
    private func waitUntil(_ seconds: Int, _ ready: () throws -> Bool) async throws {
        let deadline = ContinuousClock.now.advanced(by: .seconds(seconds))
        while try !ready() {
            guard ContinuousClock.now < deadline else { throw CancellationError() }
            try await Task.sleep(for: .milliseconds(100))
        }
    }

    @MainActor
    func run(model: AppModel, arbiter: VoiceSessionArbiter) async {
        do {
            guard model.recordingJourney?.meetingReview == true else { throw CancellationError() }
            model.setMeetingCaptureSource(.microphone)
            phase("idle")
            try await Task.sleep(for: .seconds(pilot ? 3 : 60))
            for (index, seconds) in [pilot ? 8 : 600, 8].enumerated() {
                queue.sync { sent = 0; target = seconds * 50 }
                phase(index == 0 ? "start" : "restart")
                model.startMeetingCaptureForSelectedMeeting()
                try await waitUntil(30) {
                    if case .failed = model.systemAudioCaptureState { throw CancellationError() }
                    return model.systemAudioCaptureState == .capturing
                }
                guard let owner = model.stoppableMeetingRecordingID else { throw CancellationError() }
                for kind in [VoiceSessionKind.microphoneCheck, .dictation, .scribe] {
                    do {
                        let unexpected = try arbiter.acquire(for: kind)
                        arbiter.release(unexpected)
                        throw CancellationError()
                    } catch VoiceSessionArbiterError.busy(.meeting) {}
                }
                phase(index == 0 ? "capture" : "recapture", 3)
                try await waitUntil(seconds + 45) {
                    guard model.stoppableMeetingRecordingID == owner,
                          arbiter.activeKind == .meeting,
                          !NSApp.windows.contains(where: { $0.isVisible }) else { throw CancellationError() }
                    return queue.sync { sent == target }
                }
                let live = model.meetingNotes.flatMap(\.transcriptSegments)
                    .filter { $0.recordingID == owner && $0.origin == .liveDraft && !$0.text.isEmpty }.count
                phase(index == 0 ? "finish" : "refinish", live)
                model.stopMeetingCapture(recordingID: owner)
                try await waitUntil(180) {
                    guard let note = model.meetingNotes.first(where: {
                        $0.effectiveAudioRecordings.contains { $0.id == owner }
                    }), let recording = note.effectiveAudioRecordings.first(where: { $0.id == owner }) else { return false }
                    if recording.effectiveState == .finalizationFailed { throw CancellationError() }
                    guard recording.effectiveState == .final else { return false }
                    guard recording.frameCount == seconds * 16_000, recording.hasAudioWriteGap != true,
                          arbiter.activeKind == nil, model.systemAudioCaptureState == .idle,
                          note.transcriptSegments.contains(where: {
                              $0.recordingID == owner && $0.origin == .final && !$0.text.isEmpty
                          }) else { throw CancellationError() }
                    return true
                }
                phase(index == 0 ? "recovered" : "rested", seconds * 16_000)
                try await Task.sleep(for: .seconds(pilot ? 3 : 60))
            }
            phase("done")
            NSApp.terminate(nil)
        } catch {
            phase("failed")
            exit(65)
        }
    }
}

/// Only timing, levels and callback counts leave the real capture. No room
/// samples reach the speech engine, a file, the clipboard or a provider.
final class JourneyAudio: AudioCaptureServing, CaptureInterruptionObserving, @unchecked Sendable {
    private let device: AudioCaptureService?
    private let lock = NSLock()
    private var starts = 0, stops = 0, frames = 0, stoppedFrames = 0
    var lastInputFrames: Int { lock.withLock { stoppedFrames } }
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
        lock.withLock {
            stops += 1
            stoppedFrames = actual?.frameCount ?? 0
        }
        // Deterministic speech classification lets the same scenario run in silence.
        return .init(duration: actual?.duration ?? 1, frameCount: actual?.frameCount ?? 16_000,
                     sampleRate: 16_000, speechDetected: true, speechFrameCount: actual?.frameCount ?? 16_000,
                     peakLevel: 0.5)
    }
}

/// Route timing and buffer sizes through the real recording pipeline.
/// A live loopback requires a separate opt-in and an existing OS grant.
/// No captured sample reaches a note, provider or temporary file.
final class JourneySystemAudio: SystemAudioCaptureServing, CaptureInterruptionObserving, @unchecked Sendable {
    private let device: SystemAudioCaptureService?
    private let lock = NSLock()
    private var starts = 0, stops = 0, frames = 0
    init(live: Bool) { device = live ? SystemAudioCaptureService() : nil }
    var canBegin: Bool { device == nil || CGPreflightScreenCaptureAccess() }
    var status: String {
        lock.withLock { "\(device == nil ? "fixture" : "system") \(starts)/\(stops) frames \(frames)" }
    }

    func observeCaptureInterruption(_ handler: @escaping @Sendable () -> Void) {
        device?.observeCaptureInterruption(handler)
    }

    func startCapture(chunkHandler: @escaping @Sendable (AudioChunk, Double) -> Void) async throws {
        if let device {
            guard canBegin else { throw MeetingInputPermissionError.systemAudio }
            try await device.startCapture { [weak self] chunk, _ in
                guard let self else { return }
                self.lock.withLock { self.frames += chunk.frameCount }
                chunkHandler(.init(samples: Array(repeating: 0, count: chunk.frameCount),
                                   frameCount: chunk.frameCount, sampleRate: chunk.sampleRate), 0)
            }
        } else {
            let samples = [Float](repeating: 0, count: 16_000)
            chunkHandler(.init(samples: samples, frameCount: samples.count, sampleRate: 16_000), 0)
        }
        lock.withLock { starts += 1 }
    }

    func stopCapture() async -> AudioCaptureSessionMetrics {
        let actual = await device?.stopCapture()
        lock.withLock { stops += 1 }
        return actual ?? .init(duration: 1, frameCount: 16_000, sampleRate: 16_000,
                               speechDetected: false, speechFrameCount: 0, peakLevel: 0)
    }
}

/// Cannot read, write or erase the user's Calendar credentials. The test
/// calendar has no meeting URLs and every network request is rejected.
struct JourneyCalendar: GoogleCalendarTokenStoring {
    let id: UUID
    func loadTokenSet() throws -> GoogleCalendarTokenSet? {
        .init(accessToken: "fixture", refreshToken: nil, expiresAt: .now.addingTimeInterval(3600),
              idToken: nil, accountEmail: "fixture@example.invalid", cacheScope: id)
    }
    func saveTokenSet(_ tokenSet: GoogleCalendarTokenSet) throws { throw CancellationError() }
    func deleteTokenSet() throws { throw CancellationError() }

    private final class Offline: URLProtocol {
        override class func canInit(with request: URLRequest) -> Bool { true }
        override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
        override func startLoading() { client?.urlProtocol(self, didFailWithError: URLError(.notConnectedToInternet)) }
        override func stopLoading() {}
    }
    func service() -> GoogleCalendarService {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [Offline.self]
        return GoogleCalendarService(tokenStore: self, urlSession: URLSession(configuration: configuration),
                                     authorizationOpener: { _ in false })
    }
}


struct RecordingJourneyMenu: View {
    @ObservedObject var journey: RecordingJourney
    @ObservedObject var model: AppModel

    @ViewBuilder private var meetingChecks: some View {
        let inputs = journey.snapshot()
        let state = switch model.systemAudioCaptureState {
        case .idle: model.pausedMeeting == nil ? "idle" : "paused"
        case .capturing: "capturing"
        case .starting: "starting"
        case .stopping: "stopping"
        case .failed: "failed"
        }
        let saved = model.meetingNotes.flatMap(\.effectiveAudioRecordings)
        Text(verbatim: "Probe meeting \(state) \(model.meetingCaptureSource.rawValue) detected \(model.detectedCalendarMeeting == nil ? 0 : 1)")
        Text(verbatim: "Probe access mic \(inputs.microphoneGranted ? 1 : 0) system \(inputs.screenRecordingGranted ? 1 : 0)")
        Text(verbatim: "Probe source \(journey.systemAudio.status)")
        Text(verbatim: "Probe notes \(model.meetingNotes.count) recordings \(saved.count) orphans \(model.recoverableOrphanedRecordings.count) kept \(model.keptOrphanedRecordings.count)")
        Button("Probe seed meeting") { model.prepareJourneyMeeting() }
        Button("Probe detected meeting") {
            if let event = model.detectedCalendarMeeting { model.startDetectedCalendarMeetingCapture(event) }
        }
        Button("Probe calendar recording") {
            if let event = model.upcomingCalendarMeetings.first { _ = model.startCalendarEventCapture(event) }
        }
        Button("Probe manual meeting") { model.startMeetingCaptureForSelectedMeeting() }
        Button("Probe choose mic") { model.setMeetingCaptureSource(.microphone) }
        Button("Probe choose system") { model.setMeetingCaptureSource(.systemAudio) }
        Button("Probe choose both") { model.setMeetingCaptureSource(.microphoneAndSystemAudio) }
        Button("Probe deny system") { model.setJourneySystemAudio(false) }
        Button("Probe grant system") { model.setJourneySystemAudio(true) }
    }

    var body: some View {
        Divider()
        if journey.meetingReview { meetingChecks }
        Text("Probe \(journey.waiting?.rawValue ?? "idle") cancelled \(journey.cancelled) replays \(journey.replays)")
        Text("Probe \(journey.audio.status) allowed \(journey.audio.canBegin ? "yes" : "no")")
        Text("Probe microphone \(journey.audio.permission)")
        Text("Probe last frames \(journey.audio.lastInputFrames)")
        ForEach(RecordingJourney.Stage.allCases, id: \.self) { stage in
            Button("Probe start \(stage.rawValue)") { model.beginRecordingJourney(stage) }
        }
        Button("Probe replay old cancel") { journey.replay(in: model) }
        Button("Probe dictation") { model.beginJourneyDictation() }
        Button("Probe temporary ending") { model.beginTemporaryEndingJourney() }
        Button("Probe hold ending startup") { journey.select(.speech) }
        Button("Probe release ending startup") { journey.select(.ready) }
        Button("Probe remember ending controls") { journey.retiredEnding = model.endingCaptureID }
        Button("Probe replay ending controls") {
            guard let id = journey.retiredEnding else { return }
            model.stopEndingCapture(id: id)
            model.cancelEndingCapture(id: id)
        }
        Button("Probe withdraw microphone") { model.setJourneyMicrophone(false) }
        Button("Probe restore microphone") { model.setJourneyMicrophone(true) }
        Divider()
    }
}
#endif
