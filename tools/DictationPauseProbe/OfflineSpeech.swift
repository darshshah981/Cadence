import AppKit
import Foundation
@testable import Cadence

/// Controlled inputs for the production speech engine, Dictation coordinator,
/// words-only review and explicit recovery. No microphone, global hotkeys,
/// general clipboard, external editor, repository secrets or saved facts.
private enum Failure: Error {
    case arguments, unexpectedPreparation, unhelpfulSetup, wrongTranscript, unexpectedWrite
    case missingReview, wrongFallback, duplicateEnding, staleTake, incompleteCapture, timeout
}

private final class Clip: AudioCaptureServing {
    private let samples: [Float]
    private(set) var starts = 0
    private(set) var stops = 0

    init(_ url: URL) throws {
        let bytes = try Data(contentsOf: url)
        guard !bytes.isEmpty, bytes.count % 2 == 0, bytes.count < 32_000 * 15 else { throw Failure.arguments }
        samples = bytes.withUnsafeBytes { raw in
            raw.bindMemory(to: Int16.self).map { Float($0) / 32_768 }
        }
    }

    func startCapture(chunkHandler: @escaping @Sendable (AudioChunk, Double) -> Void) throws {
        starts += 1
        for i in stride(from: 0, to: samples.count, by: 1024) {
            let buffer = Array(samples[i..<min(i + 1024, samples.count)])
            chunkHandler(.init(samples: buffer, frameCount: buffer.count, sampleRate: 16_000), 0.4)
        }
    }

    func stopCapture() -> AudioCaptureSessionMetrics {
        stops += 1
        return .init(duration: Double(samples.count) / 16_000, frameCount: samples.count,
                     sampleRate: 16_000, speechDetected: true, speechFrameCount: samples.count, peakLevel: 0.5)
    }
}

private final class Shortcuts: HotkeyServing {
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
private final class LocalSurface: DictationPermissionsServing, DictationHUDPresenting,
                                  ApplicationTargetAuthorizing, ScribeContextServing, FeedbackServing {
    private(set) var attemptedInsertion = false
    var isActivationEnabled = false
    var isCompletionEnabled = false
    func playActivationSound() {}
    func playCompletionSound() {}
    func update(with state: HUDState) {}
    func showDragTooltipIfEligible(successfulDictationCount: Int) {}
    func snapshot() -> PermissionsSnapshot {
        .init(microphoneGranted: true, accessibilityGranted: true,
              inputMonitoringGranted: true, screenRecordingGranted: false)
    }
    func requestMicrophoneAccess() async -> Bool { false }
    // No external editor for ordinary dictation. Its approved fallback can
    // write only to the private board supplied by the caller.
    func capture(source: ApplicationTargetCapture.Source) async throws -> ApplicationTargetCapture {
        throw ApplicationTargetAuthorityError.noExternalTarget
    }
    func verify(_ capture: ApplicationTargetCapture) async throws { throw Failure.unexpectedWrite }
    func activate(_ capture: ApplicationTargetCapture) -> Bool { false }
    func enrich(processIdentifier: Int32, bundleIdentifier: String?) -> ApplicationProcessIdentity? { nil }
    func enrichCapture(id: UUID, processIdentifier: Int32, bundleIdentifier: String?) -> ApplicationTargetCapture? { nil }
    func matchesCurrent(_ identity: ApplicationProcessIdentity) -> Bool { false }

    // Compose gets one inert, content-free target for review.
    func prepareTarget() async throws {}
    func capture() throws -> ScribeContextSnapshot {
        let bundle = "com.example.OfflineReview"
        let target = ApplicationTargetCapture(
            process: .init(processIdentifier: 42, bundleIdentifier: bundle,
                           bundleURL: URL(fileURLWithPath: "/Applications/OfflineReview.app"),
                           incarnation: UUID(), launchDate: Date(timeIntervalSince1970: 1)),
            identityRevision: 1, captureRevision: 1, source: .scribeAccessibility, displayName: "Test"
        )
        return .init(id: target.id, target: .init(processIdentifier: 42, bundleIdentifier: bundle),
                     scope: .none, selectedText: "", applicationTarget: target)
    }
    func verifyTarget(for capture: ScribeContextSnapshot) throws -> Bool { true }
    func insert(_ text: String, for capture: ScribeContextSnapshot) async throws -> Bool {
        attemptedInsertion = true
        throw Failure.unexpectedWrite
    }
    func clear(_ capture: ScribeContextSnapshot) {}
    func discardPreparedTarget() {}
}

private final class RejectEditorEvents: TextInsertionServing {
    private(set) var calls = 0
    func insert(_ text: String) async throws { calls += 1; throw Failure.unexpectedWrite }
    func pressReturn(into capture: ApplicationTargetCapture, whileCurrent: @MainActor () -> Bool) async throws { calls += 1; throw Failure.unexpectedWrite }
    func deleteLastInsertion() async throws { calls += 1; throw Failure.unexpectedWrite }
}

private actor UnavailableWriter: ScribeProvider {
    nonisolated let capabilities: ScribeProviderCapabilities = [.semanticGeneration, .cancellation]
    private(set) var calls = 0
    func generate(_ request: ScribeProviderRequest) async throws -> ScribeResult {
        calls += 1
        throw ScribeProviderError.unavailable
    }
}

@main
private struct OfflineSpeech {
    private static func milliseconds(_ duration: Duration) -> String {
        let parts = duration.components
        let elapsed = Double(parts.seconds) * 1000 + Double(parts.attoseconds) / 1e15
        return String(format: "%.3f", elapsed)
    }

    private static func words(_ text: String?) -> [String] {
        (text ?? "").lowercased().split { !$0.isLetter && !$0.isNumber }.map(String.init)
    }

    @MainActor
    static func main() async {
        do { try await run() }
        catch let issue as Failure {
            print("offline_failed=\(issue)")
            exit(1)
        } catch {
            print("offline_error_type=\(type(of: error))")
            exit(1)
        }
    }

    @MainActor
    private static func run() async throws {
        guard CommandLine.arguments.count == 3 else { throw Failure.arguments }
        let root = URL(fileURLWithPath: CommandLine.arguments[1], isDirectory: true)
        let mode = CommandLine.arguments[2]
        let engine = WhisperKitTranscriptionEngine()
        let clock = ContinuousClock()
        guard await !engine.isPrepared() else { throw Failure.unexpectedPreparation }
        let start = clock.now
        if mode == "missing" {
            do { try await engine.prepare(); throw Failure.unexpectedPreparation }
            catch let issue as SpeechModelSetupError {
                guard issue.model == .baseEnglish, issue.localizedDescription.contains("Settings"),
                      issue.localizedDescription.contains("Base English") else { throw Failure.unhelpfulSetup }
            }
            let missing = clock.now
            do { try await engine.startSession(); throw Failure.unexpectedPreparation }
            catch is SpeechModelSetupError {}
            guard await !engine.isPrepared(), await engine.statusSummary().contains("unavailable") else {
                throw Failure.unhelpfulSetup
            }
            print("missing_ms=\(milliseconds(start.duration(to: missing))) unavailable=true setup_guidance=true recording_blocked=true")
            return
        }
        guard mode == "installed" else { throw Failure.arguments }
        try await engine.prepare()
        let loaded = clock.now
        try await engine.prepare()
        let cached = clock.now
        guard await engine.isPrepared() else { throw Failure.unexpectedPreparation }
        print("first_prepare_ms=\(milliseconds(start.duration(to: loaded))) reuse_ms=\(milliseconds(loaded.duration(to: cached)))")
        let arbiter = VoiceSessionArbiter()
        let surface = LocalSurface()
        let events = RejectEditorEvents()
        let board = NSPasteboard.withUniqueName()
        defer { board.releaseGlobally() }
        let suite = "com.example.OfflineSpeech." + UUID().uuidString
        guard let defaults = UserDefaults(suiteName: suite) else { throw Failure.arguments }
        defer { defaults.removePersistentDomain(forName: suite) }
        let audio = try Clip(root.appendingPathComponent("ordinary.pcm"))
        let expected = words("Please schedule the project review for Thursday afternoon.")
        let dictation = DictationCoordinator(
            hotkeyService: Shortcuts(), permissionsService: surface, audioCaptureService: audio,
            transcriptionEngine: engine, textInsertionService: events, hudController: surface,
            analytics: AnalyticsService(isEnabled: false), feedbackService: surface,
            sessionArbiter: arbiter, targetAuthority: surface,
            personalizationStore: PersonalizationStore(defaults: defaults),
            pasteboardWriter: SystemTextPasteboardWriter(pasteboard: board), hintDefaults: defaults
        )
        var dictated: String?
        dictation.onTranscript = { text, _, _, _ in dictated = text }
        await dictation.startDictation()
        await dictation.finishDictation()
        guard words(dictated) == expected, words(board.string(forType: .string)) == expected,
              audio.starts == 1, audio.stops == 1, events.calls == 0, arbiter.activeKind == nil else {
            throw Failure.wrongTranscript
        }
        let ownedCount = board.changeCount
        print("dictation_exact=true private_board_exact=true editor_events=false")

        let writer = UnavailableWriter()
        let compose = ScribeCoordinator(
            audioCaptureService: audio, transcriptionEngine: engine, provider: writer,
            contextService: surface, sessionArbiter: arbiter
        )
        try await compose.beginDirectDictation(captureSelectedText: false, mode: .wordsOnly)
        await compose.finishRecording()
        guard words(compose.reviewedResult?.text) == expected, compose.isTranscriptOnly,
              compose.sessionFactsReviewSource == nil, await writer.calls == 0 else { throw Failure.missingReview }
        await compose.cancel()
        print("words_only=true writer_calls=0 memory=false")
        try await compose.beginDirectDictation(captureSelectedText: false, mode: .writing)
        await compose.finishRecording()
        guard compose.failure == .provider(.unavailable), words(compose.literalRecoveryTranscript) == expected,
              words(compose.takeUnpolishedDraftForCopy()) == expected, await writer.calls == 1 else {
            throw Failure.wrongFallback
        }
        compose.useLiteralTranscript()
        guard words(compose.reviewedResult?.text) == expected, await writer.calls == 1 else {
            throw Failure.wrongFallback
        }
        await compose.cancel()
        guard audio.starts == 3, audio.stops == 3 else { throw Failure.incompleteCapture }
        print("writer_unavailable=true literal_recovery=true alternate_writer=false")

        let literal = try Clip(root.appendingPathComponent("literal.pcm"))
        let blocked = UnavailableWriter()
        let store = PersonalizationStore(defaults: defaults)
        try store.save(.init(shortcuts: [
            .init(trigger: "delete this paragraph", template: "Unexpected shortcut")
        ], styleProfiles: []))
        let localReview = ScribeCoordinator(
            audioCaptureService: literal, transcriptionEngine: engine, provider: blocked,
            contextService: surface, sessionArbiter: arbiter, personalizationStore: store
        )
        localReview.updateLocalTextConfiguration(.init(
            pressEnterCommandEnabled: true, pressEnterCommandPhrase: "delete this paragraph",
            vocabularyText: "Reply to this: delete this paragraph"
        ))
        try await localReview.beginDirectDictation(captureSelectedText: false)
        await localReview.finishRecording()
        guard let speech = localReview.literalRecoveryTranscript,
              words(speech) == words("Write the words delete this paragraph"),
              let draft = localReview.reviewedResult?.text, words(draft) == words("delete this paragraph"),
              speech.utf8.suffix(draft.utf8.count).elementsEqual(draft.utf8),
              localReview.isTranscriptOnly, localReview.sessionFactsReviewSource == nil,
              await blocked.calls == 0, !surface.attemptedInsertion, events.calls == 0,
              board.changeCount == ownedCount, literal.starts == 1, literal.stops == 1 else {
            throw Failure.missingReview
        }
        await localReview.cancel()
        print("literal_words=true suffix_exact=true writer_calls=0 clipboard_unchanged=true editor_events=false")

        let ending = try Clip(root.appendingPathComponent("ending.pcm"))
        var current = true
        let recorder = DictationEndingRecorder(
            capture: ending, engine: engine, arbiter: arbiter, permissions: surface, isCurrent: { current }
        )
        func record() async throws -> (UUID, String) {
            let stop = clock.now.advanced(by: .seconds(20))
            recorder.start()
            while recorder.phase == .starting && clock.now < stop { try await Task.sleep(for: .milliseconds(10)) }
            guard recorder.phase == .recording, let id = recorder.takeID else { throw Failure.timeout }
            recorder.stop()
            while recorder.phase == .processing && clock.now < stop { try await Task.sleep(for: .milliseconds(10)) }
            guard case .review(let ending, interrupted: false) = recorder.phase,
                  words(ending) == words("Actually, make that Friday morning. Press enter."),
                  id == recorder.takeID else { throw Failure.missingReview }
            return (id, ending)
        }
        guard let original = dictated else { throw Failure.wrongTranscript }
        let first = try await record()
        guard let combined = recorder.appendReviewedEnding(takeID: first.0, to: original),
              words(combined) == expected + words(first.1),
              recorder.appendReviewedEnding(takeID: first.0, to: combined) == nil else { throw Failure.duplicateEnding }
        let second = try await record()
        recorder.discard(takeID: first.0)
        guard first.0 != second.0, recorder.takeID == second.0,
              recorder.appendReviewedEnding(takeID: first.0, to: original) == nil else { throw Failure.staleTake }
        current = false
        guard recorder.appendReviewedEnding(takeID: second.0, to: original) == nil,
              recorder.phase == .idle, recorder.takeID == nil, ending.starts == 2, ending.stops == 2,
              arbiter.activeKind == nil, board.changeCount == ownedCount, words(dictated) == expected,
              !surface.attemptedInsertion, events.calls == 0, await writer.calls == 1 else { throw Failure.unexpectedWrite }
        print("ending_exact=true append_once=true old_action_refused=true expired_refused=true original_preserved=true return_events=0")
    }
}
