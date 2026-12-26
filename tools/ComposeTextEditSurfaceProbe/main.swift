import AppKit
import ApplicationServices
import CoreGraphics
import Foundation
import OSLog
import Security
@testable import Cadence

private let textEditProbeLogger = Logger(
    subsystem: Bundle.main.bundleIdentifier ?? "Cadence", category: "ComposeTextEditSurfaceProbe"
)

/// A standalone, synthetic-only development probe. It launches a fresh
/// TextEdit process and reads only the document it created for this run.
#if !CADENCE_STABLE_EDITOR_STUDY
@main
#endif
struct ComposeTextEditSurfaceProbe {
    static let applicationURL = URL(fileURLWithPath: "/System/Applications/TextEdit.app")
        .standardizedFileURL.resolvingSymlinksInPath()
    static let initialText = "SYNTHETIC TextEdit document for Cadence insertion verification.\n"
        + (mode == "--preview" ? "First café 🪴. Review renderItems and pending_id. Keep this note.\n" : "")
    private static let insertedText = "Nila, Friday is tentative."
    private static let replacementText = "SYNTHETIC revised."
    @MainActor private static var readbackDiagnostic = "none"
    @MainActor static var stage = "launch"
    @MainActor private static var observedPrefix: Int?
    private static var mode: String { CommandLine.arguments.dropFirst(2).first ?? "--run" }

    enum Failure: String, Error {
        case lateReply, privateCopy, movedRange
        case cleanup, invalidStore, wrongProposal, privacy, wrongRequest, correction, forget, unexpectedReview
        case invalidSpeech, refinement, comparison, undo, unexpectedRecovery, secondInsertion
        case documentSwitch, heldDraft, wrongDocument, recoveryFailed, firstBinding, secondBinding, returnBinding, missingFact
        case transcription, unexpectedProvider, prematureInsertion
        case expectedInterruption, unsafeReplay, unsentMismatch, unicodeReadback, wrongCaret
        case blockedDesktop, accessibilityDenied, invalidFixture, wrongApplication
        case noFocusedEditor, cannotSetCaret, identityRejected
        case insertionRejected, selectedCaptureRejected, selectedReplacementRejected
        case insertionReadbackMismatch, replacementReadbackMismatch, replacementCaretMismatch
    }

    @MainActor
    static func main() async {
        guard ProcessInfo.processInfo.environment["CADENCE_ALLOW_TEXTEDIT_FOCUS"] == "1" else {
            print("status=blocked reason=desktop_focus_not_authorized")
            exit(2)
        }
        if CommandLine.arguments.count == 3, CommandLine.arguments[1] == "--private-copy" {
            exit(WorkflowClipboardPeer.replaceSentinel(token: CommandLine.arguments[2]) ? 0 : 1)
        }
        guard (2...3).contains(CommandLine.arguments.count), (["--run", "--words", "--guarded", "--windows", "--focus", "--preview"].contains(mode)
            || TextEditWorkflow.Phase(rawValue: mode) != nil) else {
            print("status=invalid_arguments")
            exit(2)
        }
        if mode == "--windows" || mode == "--focus" {
            runWithReviewControl()
            return
        }
        await performMode()
    }

    /// The window probe hosts a real key panel. AppKit must be processing
    /// activation and focus events while the async checks are suspended.
    @MainActor
    private static func runWithReviewControl() {
        let app = NSApplication.shared
        app.setActivationPolicy(.accessory)
        Task { @MainActor in
            await performMode()
            exit(0)
        }
        app.run()
        exit(1)
    }

    @MainActor
    private static func performMode() async {
        do {
            try await run(documentURL: URL(fileURLWithPath: CommandLine.arguments[1]))
            if let phase = TextEditWorkflow.Phase(rawValue: mode) {
                print("status=passed phase=\(phase.rawValue)")
            } else if mode == "--preview" {
                print("status=passed selection=true nearby=true filename=true code=true app=true drift_refused=true revoked=true unchanged=true")
            } else if mode == "--focus" {
                print("status=passed owned_windows=2 review_focus=true relaunch_isolated=true")
            } else if mode == "--windows" {
                print("status=passed owned_windows=17 overflow_refused=true relaunch_isolated=true")
            } else if mode == "--guarded" {
                print("status=passed prefix_utf16=16 replacement_prefix_utf16=16 replay_refused=true unsent_exact=true unicode_exact=true caret=true sibling_unchanged=true")
            } else if mode == "--words" {
                print("status=passed transcription=true provider_calls=0 automatic_insertion=false exact_readback=true sibling_unchanged=true")
            } else {
                print("status=passed identity=true insertion=true exact_readback=true selection=true exact_replacement=true recovery=true dictionary_capture=true")
            }
        } catch let stopped as GuardedTextInsertionError {
            let posted: String
            switch stopped {
            case .uncertainPartialInsertion: posted = "unknown"
            case .stoppedBetweenBatches(let offset): posted = String(offset)
            }
            print("status=failed reason=guardedStop stage=\(stage) posted=\(posted) observed=\(observedPrefix.map(String.init) ?? "unknown") readback=\(readbackDiagnostic)")
            exit(1)
        } catch let failure as Failure {
            print("status=failed reason=\(failure.rawValue) stage=\(stage) readback=\(readbackDiagnostic)")
            exit(1)
        } catch let error as ScribeContextError {
            print("status=failed reason=\(error.rawValue) stage=\(stage) readback=\(readbackDiagnostic)")
            exit(1)
        } catch {
            print("status=failed reason=platform category=\(type(of: error)) stage=\(stage)")
            exit(1)
        }
    }

    @MainActor
    static func run(documentURL: URL,
                    singleDocument: Bool = false,
                    operation: (@MainActor (NSRunningApplication, URL, URL) async throws -> Void)? = nil) async throws {
        let session = CGSessionCopyCurrentDictionary() as? [String: Any] ?? [:]
        guard session["kCGSessionLoginDoneKey"] as? Bool == true,
              session["CGSSessionScreenIsLocked"] as? Bool != true else {
            throw Failure.blockedDesktop
        }
        guard AXIsProcessTrusted() else { throw Failure.accessibilityDenied }
        let document = documentURL.standardizedFileURL.resolvingSymlinksInPath()
        guard document.isFileURL,
              (try? String(contentsOf: document, encoding: .utf8)) == initialText else {
            throw Failure.invalidFixture
        }

        let sibling = document.deletingLastPathComponent().appendingPathComponent("Second")
            .appendingPathComponent(document.lastPathComponent)
        guard (try? String(contentsOf: sibling, encoding: .utf8)) == initialText,
              sibling.resolvingSymlinksInPath() == sibling else { throw Failure.invalidFixture }
        if mode == "--windows" || mode == "--focus" {
            try await verifyWindowPressure(document: document, sibling: sibling, pressure: mode == "--windows")
            return
        }
        let engine: WhisperKitTranscriptionEngine?
        if let phase = TextEditWorkflow.Phase(rawValue: mode),
           phase == .menu || phase == .voice || phase == .refine || phase == .timeout {
            stage = "speechSetup"
            let speech = WhisperKitTranscriptionEngine()
            try await speech.prepare()
            engine = speech
        } else {
            engine = nil
        }
        let existing = Set(NSRunningApplication.runningApplications(
            withBundleIdentifier: ScribeTextEditDocumentIdentityAdapter.bundleIdentifier
        ).map(\.processIdentifier))
        let configuration = NSWorkspace.OpenConfiguration()
        configuration.createsNewApplicationInstance = true
        // A new instance must not restore another window into this fixture.
        configuration.arguments = ["-ApplePersistenceIgnoreState", "YES", "-NSQuitAlwaysKeepsWindows", "NO"]
        configuration.activates = true
        configuration.addsToRecentItems = false
        let documents = singleDocument || mode == "--preview" ? [document] : [document, sibling]
        let app = try await NSWorkspace.shared.open(
            documents, withApplicationAt: applicationURL, configuration: configuration
        )
        guard !existing.contains(app.processIdentifier),
              app.bundleIdentifier == ScribeTextEditDocumentIdentityAdapter.bundleIdentifier,
              app.bundleURL?.standardizedFileURL.resolvingSymlinksInPath() == applicationURL else {
            throw Failure.wrongApplication
        }

        do {
            if let operation { try await operation(app, document, sibling) }
            else if mode == "--preview" { try await verifyPreview(app: app, document: document) }
            else { try await exercise(app: app, document: document, sibling: sibling, engine: engine) }
        } catch {
            let closed = await closeOwnedInstance(app, documents: documents)
            if !closed { print("fixture_closed=false") }
            throw error
        }
        guard await closeOwnedInstance(app, documents: documents) else { throw Failure.cleanup }
    }

    /// No typing, clipboard, model or saved edit. Use the real read adapter
    /// only on the one newly launched, content-checked synthetic document.
    @MainActor
    private static func verifyPreview(app: NSRunningApplication, document: URL) async throws {
        stage = "previewEditor"
        let editor = try await waitForOwnedEditor(app: app, document: document)
        let selected = "Review renderItems and pending_id."
        let range = (initialText as NSString).range(of: selected)
        func setSelection(_ selection: NSRange) throws {
            var value = CFRange(location: selection.location, length: selection.length)
            guard app.isActive, NSWorkspace.shared.frontmostApplication == app,
                  text(kAXValueAttribute as CFString, from: editor) == initialText,
                  let parameter = AXValueCreate(.cfRange, &value),
                  AXUIElementSetAttributeValue(editor, kAXSelectedTextRangeAttribute as CFString, parameter) == .success
            else { throw Failure.cannotSetCaret }
        }
        try setSelection(range)
        let service = ScribeContextService()
        try await service.prepareTarget()
        let capture = try service.capture()
        defer { service.clear(capture) }
        guard capture.target.processIdentifier == app.processIdentifier,
              try service.verifyTargetAllowingComposeReviewFocus(for: capture) else { throw Failure.wrongApplication }
        let controller = ComposeSelectedTextContextController(
            preferences: .init(isEnabled: true, textEditAllowed: true),
            permissions: { .init(accessibility: AXIsProcessTrusted()) }
        )
        let id = UUID()
        defer { controller.clear(actionID: id) }
        controller.beginCapture(actionID: id, capture: capture, destination: .legacyLocal)
        stage = "previewSelection"
        guard let source = await controller.selectedText(for: id), source.selectedText == selected else {
            throw Failure.selectedCaptureRejected
        }
        stage = "previewNeighbors"
        let expectedBefore = (initialText as NSString).substring(to: range.location)
        let expectedAfter = (initialText as NSString).substring(from: NSMaxRange(range))
        guard expectedBefore.utf16.count <= ComposeReviewPreview.contextLimit,
              await controller.preview(.nearby, for: source)?.lines == [expectedBefore, expectedAfter] else {
            throw Failure.wrongDocument
        }
        stage = "previewName"
        guard await controller.preview(.filename, for: source)?.lines == [document.lastPathComponent] else {
            throw Failure.wrongDocument
        }
        stage = "previewCode"
        guard await controller.preview(.code, for: source)?.lines == ["renderItems", "pending_id"] else {
            throw Failure.wrongDocument
        }
        stage = "previewApplication"
        guard let name = app.localizedName,
              await controller.preview(.application, for: source)?.lines == [name, ComposeTextEditApplicationIdentity.bundleIdentifier]
        else { throw Failure.wrongApplication }
        stage = "previewChanged"
        try setSelection(NSRange(location: 0, length: 1))
        for kind in ComposeReviewPreview.Kind.allCases {
            guard await controller.preview(kind, for: source) == nil else { throw Failure.movedRange }
        }
        try setSelection(range)
        controller.updatePreferences(.init())
        for kind in ComposeReviewPreview.Kind.allCases {
            guard await controller.preview(kind, for: source) == nil else { throw Failure.privacy }
        }
        guard text(kAXValueAttribute as CFString, from: editor) == initialText,
              try Data(contentsOf: document) == Data(initialText.utf8) else { throw Failure.wrongDocument }
    }

    @MainActor
    static func closeOwnedInstance(_ app: NSRunningApplication, documents: [URL]) async -> Bool {
        if app.isTerminated { return true }
        let application = AXUIElementCreateApplication(app.processIdentifier)
        func currentWindows() -> [AXUIElement]? {
            guard let live = NSRunningApplication(processIdentifier: app.processIdentifier),
                  live == app, live.launchDate == app.launchDate, live.bundleURL == app.bundleURL else { return nil }
            var value: CFTypeRef?
            guard AXUIElementCopyAttributeValue(application, kAXWindowsAttribute as CFString, &value) == .success,
                  let windows = value as? [AXUIElement],
                  windows.allSatisfy({ window in
                      guard let raw = text(kAXDocumentAttribute as CFString, from: window),
                            let url = URL(string: raw), url.isFileURL else { return false }
                      return documents.contains(url.standardizedFileURL.resolvingSymlinksInPath())
                  }) else { return nil }
            return windows
        }

        // Closing and immediately quitting can leave documents in TextEdit's
        // restoration state. Wait for each exact window to leave the AX list.
        // Never type into a dialog or quit an instance with an unknown window.
        var closing: AXUIElement?
        var emptySamples = 0
        var unavailableAfterClose = 0
        for _ in 0..<max(100, documents.count * 15) {
            if app.isTerminated { return true }
            guard let windows = currentWindows() else {
                // A closing AX window can briefly lose its document attribute
                // before leaving the list. Wait without pressing or quitting.
                // Require a fresh, fully owned list before every next action.
                emptySamples = 0
                guard closing != nil, unavailableAfterClose < 10 else {
                    print("owned_windows=false")
                    return false
                }
                unavailableAfterClose += 1
                try? await Task.sleep(for: .milliseconds(50))
                continue
            }
            if unavailableAfterClose > 0 {
                print("close_rechecked=true")
                unavailableAfterClose = 0
            }
            if windows.isEmpty {
                emptySamples += 1
                if emptySamples == 4 { break }
            } else {
                emptySamples = 0
                if let closing, windows.contains(where: { CFEqual($0, closing) }) {
                    try? await Task.sleep(for: .milliseconds(50))
                    continue
                }
                guard let window = windows.first, let close = element(kAXCloseButtonAttribute as CFString, from: window),
                      AXUIElementPerformAction(close, kAXPressAction as CFString) == .success else { return false }
                closing = window
            }
            try? await Task.sleep(for: .milliseconds(50))
        }
        if app.isTerminated { return true }
        guard emptySamples == 4, currentWindows()?.isEmpty == true, app.terminate() else {
            print("quit_accepted=false")
            return false
        }
        // terminate() queues a quit request. Exiting immediately can leave
        // TextEdit and its windows behind between standalone probe processes.
        for attempt in 0..<80 {
            if app.isTerminated || (kill(app.processIdentifier, 0) == -1 && errno == ESRCH) { return true }
            if attempt == 20 {
                // Some sandboxed runners accept Quit without delivering it.
                // Never force a window closed. Retire only this new, now-empty
                // instance after checking its launch identity and window list again.
                var remaining: CFTypeRef?
                guard let current = NSRunningApplication(processIdentifier: app.processIdentifier),
                      current == app, current.launchDate == app.launchDate, current.bundleURL == app.bundleURL,
                      AXUIElementCopyAttributeValue(application, kAXWindowsAttribute as CFString, &remaining) == .success,
                      let open = remaining as? [AXUIElement], open.isEmpty else { continue }
                _ = current.forceTerminate()
            }
            try? await Task.sleep(for: .milliseconds(50))
        }
        print("quit_finished=false")
        return false
    }

    @MainActor
    private static func exercise(
        app: NSRunningApplication, document: URL, sibling: URL, engine: WhisperKitTranscriptionEngine?
    ) async throws {
        if let phase = TextEditWorkflow.Phase(rawValue: mode) {
            #if canImport(FoundationModels)
            if #available(macOS 26.0, *) {
                let workflow = try TextEditWorkflow(app: app, original: document, sibling: sibling, phase: phase)
                try await workflow.run(engine: engine)
                return
            }
            #endif
            throw Failure.unexpectedProvider
        }
        if mode == "--guarded" {
            try await verifyGuardedDelivery(app: app, original: document, sibling: sibling)
            return
        }
        if mode == "--words" {
            try await verifyWords(app: app, original: document, sibling: sibling)
            return
        }
        let (editor, otherEditor) = try await verifyRecovery(app: app, original: document, sibling: sibling)
        // A successful event post is only an attempt. TextEdit's own AX value
        // must reach the exact synthetic result and remain so after settling.
        try await waitForExactText(
            initialText + insertedText, in: editor, failure: .insertionReadbackMismatch
        )

        try await verifyReplacement(in: editor, sibling: otherEditor, sourceText: insertedText, interrupt: false)
    }

    @MainActor
    private static func verifyReplacement(
        in editor: AXUIElement, sibling otherEditor: AXUIElement, sourceText: String, interrupt: Bool
    ) async throws {
        var selected = CFRange(location: initialText.utf16.count, length: sourceText.utf16.count)
        guard let selectedRange = AXValueCreate(.cfRange, &selected),
              AXUIElementSetAttributeValue(
                  editor, kAXSelectedTextRangeAttribute as CFString, selectedRange
              ) == .success else { throw Failure.cannotSetCaret }
        let dictionary = SelectionCaptureService()
        guard let plain = try dictionary.capture(from: .accessibility), plain.text == sourceText,
              plain.applicationID == nil, let scoped = try dictionary.capture(from: .currentApp),
              scoped.text == sourceText, scoped.applicationID == ScribeTextEditDocumentIdentityAdapter.bundleIdentifier
        else { throw Failure.selectedCaptureRejected }
        let selectedService = ScribeContextService()
        try await selectedService.prepareTarget()
        let selectedCapture = try selectedService.capture()
        defer { selectedService.clear(selectedCapture) }
        let controller = ComposeSelectedTextContextController(
            preferences: .init(isEnabled: true, textEditAllowed: true),
            permissions: { .init(accessibility: true) }
        )
        let actionID = UUID()
        defer { controller.clear(actionID: actionID) }
        controller.beginCapture(
            actionID: actionID, capture: selectedCapture, destination: .legacyLocal
        )
        guard let source = await controller.selectedText(for: actionID),
              source.selectedText.utf8.elementsEqual(sourceText.utf8),
              await controller.revalidateSelection(source) == .current else {
            throw Failure.selectedCaptureRejected
        }
        var acknowledged = 0
        stage = interrupt ? "replacementInterruption" : "replacement"
        do {
            guard try await selectedService.insert(
                replacementText, for: selectedCapture,
                selectedTextPreflight: {
                    await controller.revalidateSelection(source) == .current
                }, checkingProgress: { posted in
                    guard await controller.replacementProgressReached(
                        source, posted: posted, acknowledged: acknowledged
                    ) else { return false }
                    acknowledged = posted
                    return !interrupt
                }
            ) else { throw Failure.selectedReplacementRejected }
            if interrupt { throw Failure.expectedInterruption }
        } catch GuardedTextInsertionError.stoppedBetweenBatches(let posted) where interrupt {
            let prefix = "SYNTHETIC revise"
            guard acknowledged == 16, posted == acknowledged, posted == prefix.utf16.count,
                  let unsent = DictationUnsentText(text: replacementText, postedUTF16: posted),
                  unsent.remainder.utf8.elementsEqual("d.".utf8) else { throw Failure.unsentMismatch }
            let expected = initialText + prefix
            try await waitForExactText(expected, in: editor, failure: .replacementReadbackMismatch)
            var repeatedPreflight = false
            do {
                _ = try await selectedService.insert(
                    replacementText, for: selectedCapture,
                    selectedTextPreflight: { repeatedPreflight = true; return false }
                )
                throw Failure.unsafeReplay
            } catch ScribeContextError.insertionUnconfirmed {}
            guard !repeatedPreflight,
                  await controller.replacementProgressReached(source, posted: posted, acknowledged: acknowledged),
                  NSWorkspace.shared.frontmostApplication?.processIdentifier == selectedCapture.target.processIdentifier,
                  text(kAXValueAttribute as CFString, from: otherEditor) == initialText else {
                throw Failure.unsafeReplay
            }
            try await waitForExactText(expected, in: editor, failure: .unsafeReplay)
            return
        } catch {
            await recordReadback(in: editor, expected: replacementText)
            throw error
        }
        let reached = await controller.replacementProgressReached(
            source, posted: replacementText.utf16.count, acknowledged: acknowledged
        )
        try await waitForExactText(
            initialText + replacementText, in: editor, failure: .replacementReadbackMismatch
        )
        guard reached else { throw Failure.replacementCaretMismatch }
        guard text(kAXValueAttribute as CFString, from: otherEditor) == initialText else {
            throw Failure.wrongDocument
        }
    }

    /// Report only a verified prefix length from the fixed synthetic file.
    /// Never retain an AX value or assume an emitted event was received.
    @MainActor
    private static func recordReadback(in editor: AXUIElement, expected: String) async {
        try? await Task.sleep(for: .milliseconds(180))
        guard let value = text(kAXValueAttribute as CFString, from: editor) else {
            readbackDiagnostic = "missingAXValue"
            return
        }
        guard value.utf8.starts(with: initialText.utf8) else {
            readbackDiagnostic = "differentText"
            return
        }
        let actual = String(value.dropFirst(initialText.count))
        guard expected.utf8.starts(with: actual.utf8) else {
            readbackDiagnostic = "differentText"
            return
        }
        observedPrefix = actual.utf16.count
        readbackDiagnostic = actual.isEmpty ? "unchanged" : (actual.utf8.elementsEqual(expected.utf8) ? "complete" : "partialPrefix")
    }

    @MainActor
    private static func verifyGuardedDelivery(
        app: NSRunningApplication, original: URL, sibling: URL
    ) async throws {
        let other = try await waitForOwnedEditor(app: app, document: sibling)
        let editor = try await waitForOwnedEditor(app: app, document: original)
        guard text(kAXValueAttribute as CFString, from: editor) == initialText,
              text(kAXValueAttribute as CFString, from: other) == initialText else { throw Failure.invalidFixture }
        var caret = CFRange(location: initialText.utf16.count, length: 0)
        guard let point = AXValueCreate(.cfRange, &caret),
              AXUIElementSetAttributeValue(editor, kAXSelectedTextRangeAttribute as CFString, point) == .success else {
            throw Failure.cannotSetCaret
        }
        stage = "interruption"
        let service = ScribeContextService()
        try await service.prepareTarget()
        let capture = try service.capture()
        defer { service.clear(capture) }
        let prefix = "Nila, Friday is "
        var boundaries: [Int] = []
        guard capture.target.processIdentifier == app.processIdentifier,
              try service.verifyTarget(for: capture) else { throw Failure.identityRejected }
        do {
            _ = try await service.insert(insertedText, for: capture, selectedTextPreflight: {
                (try? service.verifyTarget(for: capture)) == true
            }, checkingProgress: { posted in
                boundaries.append(posted)
                return false
            })
            throw Failure.expectedInterruption
        } catch GuardedTextInsertionError.stoppedBetweenBatches(let count) {
            guard boundaries == [16], count == prefix.utf16.count,
                  let recovery = DictationUnsentText(text: insertedText, postedUTF16: count),
                  recovery.remainder.utf8.elementsEqual("tentative.".utf8) else { throw Failure.unsentMismatch }
        }
        try await waitForExactText(initialText + prefix, in: editor, failure: .insertionReadbackMismatch)
        stage = "replay"
        do {
            _ = try await service.insert(insertedText, for: capture)
            throw Failure.unsafeReplay
        } catch ScribeContextError.insertionUnconfirmed {}
        try await waitForExactText(initialText + prefix, in: editor, failure: .unsafeReplay)
        guard text(kAXValueAttribute as CFString, from: other) == initialText else { throw Failure.wrongDocument }

        // A separate capture and a new message. No second attempt with the
        // interrupted draft, and no clipboard or Return key event.
        stage = "unicode"
        let message = "  cafe\u{301} 👩🏽‍💻 東京 مرحبا\nlet amount = 12.50  \nनमस्ते ✓\n123456789012345  \n123456789012345  trailing"
        try await service.prepareTarget()
        let next = try service.capture()
        defer { service.clear(next) }
        guard next.id != capture.id, next.target.processIdentifier == app.processIdentifier,
              try service.verifyTarget(for: next), try await service.insert(message, for: next) else {
            throw Failure.insertionRejected
        }
        let expected = initialText + prefix + message
        try await waitForExactText(expected, in: editor, failure: .unicodeReadback)
        var range: CFTypeRef?
        var selected = CFRange()
        guard AXUIElementCopyAttributeValue(editor, kAXSelectedTextRangeAttribute as CFString, &range) == .success,
              let range, CFGetTypeID(range) == AXValueGetTypeID(),
              AXValueGetValue(unsafeDowncast(range, to: AXValue.self), .cfRange, &selected),
              selected.location == expected.utf16.count, selected.length == 0,
              NSWorkspace.shared.frontmostApplication?.processIdentifier == app.processIdentifier else {
            throw Failure.wrongCaret
        }
        guard text(kAXValueAttribute as CFString, from: other) == initialText else { throw Failure.wrongDocument }
        stage = "selectForInterruption"
        try await verifyReplacement(in: editor, sibling: other, sourceText: prefix + message, interrupt: true)
    }

    @MainActor
    private static func verifyWords(app: NSRunningApplication, original: URL, sibling: URL) async throws {
        let audio = try GeneratedSpeech(url: original.deletingLastPathComponent().appendingPathComponent("speech.pcm"))
        let engine = WhisperKitTranscriptionEngine()
        let started = ContinuousClock.now
        try await engine.prepare()
        let prepared = ContinuousClock.now
        print("prepare=\(started.duration(to: prepared))")
        let other = try await waitForOwnedEditor(app: app, document: sibling)
        let editor = try await waitForOwnedEditor(app: app, document: original)
        var caret = CFRange(location: initialText.utf16.count, length: 0)
        guard let range = AXValueCreate(.cfRange, &caret),
              AXUIElementSetAttributeValue(editor, kAXSelectedTextRangeAttribute as CFString, range) == .success
        else { throw Failure.cannotSetCaret }
        let provider = ForbiddenProvider()
        var resolved = false
        let coordinator = ScribeCoordinator(
            audioCaptureService: audio, transcriptionEngine: engine, provider: provider,
            providerActionResolver: { resolved = true; throw Failure.unexpectedProvider },
            contextService: ScribeContextService(), sessionArbiter: VoiceSessionArbiter()
        )
        var pinnedToFixture = false
        coordinator.onTargetPin = { target, _ in
            pinnedToFixture = target.process.processIdentifier == app.processIdentifier
        }
        let acquiring = ContinuousClock.now
        try await coordinator.beginDirectDictation(transcriptOnly: true)
        let released = ContinuousClock.now
        await coordinator.finishRecording()
        let reviewed = ContinuousClock.now
        print("acquire=\(acquiring.duration(to: released)) release_to_review=\(released.duration(to: reviewed))")
        guard !resolved, await provider.count == 0 else { throw Failure.unexpectedProvider }
        guard pinnedToFixture, coordinator.isTranscriptOnly,
              let transcript = coordinator.reviewedResult?.text,
              transcript.lowercased().contains("thursday"), transcript.lowercased().contains("friday"),
              transcript.lowercased().contains("morning") else { throw Failure.transcription }
        guard text(kAXValueAttribute as CFString, from: editor) == initialText,
              text(kAXValueAttribute as CFString, from: other) == initialText else { throw Failure.prematureInsertion }
        try await coordinator.insertReviewedResult()
        let inserted = ContinuousClock.now
        print("review_to_post=\(reviewed.duration(to: inserted))")
        try await waitForExactText(initialText + transcript, in: editor, failure: .insertionReadbackMismatch)
        guard text(kAXValueAttribute as CFString, from: other) == initialText else { throw Failure.wrongDocument }
    }

    @MainActor
    private static func verifyRecovery(
        app: NSRunningApplication, original: URL, sibling: URL
    ) async throws -> (AXUIElement, AXUIElement) {
        let service = ScribeContextService()
        var preferences = ComposePersistentMemoryPreferences(
            isEnabled: true, textEditAllowed: true,
            acceptedDisclosureRevision: ComposePersistentMemoryPreferences.currentDisclosureRevision
        )
        preferences.useFactsInLocalDrafts = true
        let directory = original.deletingLastPathComponent().appendingPathComponent(UUID().uuidString, isDirectory: true)
        var action = UUID()
        let runtime = try ComposePersistentMemoryRuntime(
            consent: ComposePersistentMemoryConsentController(preferences: preferences, enabled: { true }),
            domainStore: ScribePersistentMemoryDomainStore(
                directoryURL: directory, applicationBundleIdentifier: "com.example.CadenceSurfaceProbe"
            ),
            adapter: ScribeTextEditDocumentIdentityAdapter(), enabled: { true },
            permissions: { .init(accessibility: AXIsProcessTrusted(), screenRecording: false) },
            actionIsCurrent: { $0 == action },
            targetIsCurrent: { (try? service.verifyTargetAllowingComposeReviewFocus(for: $0)) == true },
            securityBackend: EphemeralProbeKey()
        )
        try runtime.activate(authority: .confirmedByUser)
        defer { runtime.updatePreferences(.init()) }
        func bind(_ url: URL, failure: Failure) async throws -> ScribeContextSnapshot {
            let editor = try await waitForOwnedEditor(app: app, document: url)
            guard text(kAXValueAttribute as CFString, from: editor) == initialText else {
                throw Failure.documentSwitch
            }
            try await service.prepareTarget()
            let capture = try service.capture()
            guard capture.target.processIdentifier == app.processIdentifier,
                  runtime.begin(actionID: action, capture: capture) else { throw failure }
            return capture
        }
        let first = try await bind(original, failure: .firstBinding)
        let fact = "The client is Nila and the pilot is tentative."
        let proposal = try runtime.prepareSaveExplicitFact(fact, actionID: action, capture: first)
        try runtime.completeSave(proposal, decision: .confirmedByUser, actionID: action, capture: first)
        let request = ScribeRequest(id: action, intent: .compose, spokenTranscript: "Draft an update for the client.")
        guard let facts = try runtime.draftFacts(
            for: request.spokenTranscript, actionID: action, capture: first, destination: .legacyLocal
        ), facts.texts == [fact] else { throw Failure.missingFact }
        let otherEditor = try await waitForOwnedEditor(app: app, document: sibling)
        let draft = InterruptedDocumentDraft(request: request, text: insertedText, facts: facts)
        guard (try? service.verifyTarget(for: first)) != true,
              runtime.holdIfInterrupted(draft, capture: first) != nil else { throw Failure.heldDraft }
        runtime.clear(actionID: action)
        service.clear(first)
        action = UUID()
        let second = try await bind(sibling, failure: .secondBinding)
        guard runtime.recover(actionID: action, capture: second) == nil,
              try runtime.inspect(actionID: action, capture: second).isEmpty,
              (try? runtime.prepareCorrection(oldFact: fact, newFact: "The client is Mira.",
                                              actionID: action, capture: second)) == nil,
              (try? runtime.prepareForgetCurrentDocument(matching: fact, actionID: action, capture: second)) == nil
        else { throw Failure.wrongDocument }
        runtime.clear(actionID: action)
        service.clear(second)
        action = UUID()
        let editor = try await waitForOwnedEditor(app: app, document: original)
        var caret = CFRange(location: initialText.utf16.count, length: 0)
        guard let selectedRange = AXValueCreate(.cfRange, &caret),
              AXUIElementSetAttributeValue(
                  editor, kAXSelectedTextRangeAttribute as CFString, selectedRange
              ) == .success else { throw Failure.cannotSetCaret }

        let process = try RuntimeApplicationProcessAuthority().capture(
            processIdentifier: app.processIdentifier,
            expectedBundleIdentifier: ScribeTextEditDocumentIdentityAdapter.bundleIdentifier
        ).identity
        let adapter = ScribeTextEditDocumentIdentityAdapter()
        let resolver = try ScribeConversationIdentityResolver(adapters: [adapter])
        guard let binding = adapter.captureBinding(actionID: UUID(), process: process),
              case .verified = resolver.resolve(adapterID: adapter.registration.adapterID, for: binding) else {
            throw Failure.identityRejected
        }

        let returned = try await bind(original, failure: .returnBinding)
        defer { service.clear(returned) }
        guard let recovered = runtime.recover(actionID: action, capture: returned),
              recovered.text == draft.text, recovered.facts == facts,
              runtime.recover(actionID: action, capture: returned) == nil,
              text(kAXValueAttribute as CFString, from: otherEditor) == initialText else {
            throw Failure.recoveryFailed
        }
        stage = "insertion"
        do {
            guard try service.verifyTarget(for: returned),
                  try await service.insert(recovered.text, for: returned, selectedTextPreflight: {
                      (try? runtime.draftFacts(
                          for: request.spokenTranscript, actionID: action, capture: returned, destination: .legacyLocal
                      )) == recovered.facts
                  }) else { throw Failure.insertionRejected }
        } catch {
            await recordReadback(in: editor, expected: recovered.text)
            throw error
        }
        return (editor, otherEditor)
    }

    @MainActor
    static func waitForExactText(
        _ expected: String, in editor: AXUIElement, failure: Failure
    ) async throws {
        for _ in 0..<80 {
            if text(kAXValueAttribute as CFString, from: editor)?.utf8.elementsEqual(expected.utf8) == true {
                try await Task.sleep(for: .milliseconds(150))
                guard text(kAXValueAttribute as CFString, from: editor)?.utf8.elementsEqual(expected.utf8) == true else {
                    readbackDiagnostic = "changedAfterSettle"
                    throw failure
                }
                return
            }
            try await Task.sleep(for: .milliseconds(25))
        }
        let observed = text(kAXValueAttribute as CFString, from: editor)
        if let observed {
            if observed == initialText {
                readbackDiagnostic = "unchanged"
            } else if expected.utf8.starts(with: observed.utf8) {
                readbackDiagnostic = "partialPrefix"
            } else if observed.utf8.starts(with: expected.utf8) {
                readbackDiagnostic = "extraSuffix"
            } else {
                readbackDiagnostic = "differentText"
            }
        } else {
            readbackDiagnostic = "missingAXValue"
        }
        throw failure
    }

    @MainActor
    static func waitForOwnedEditor(
        app: NSRunningApplication, document: URL
    ) async throws -> AXUIElement {
        let application = AXUIElementCreateApplication(app.processIdentifier)
        // Opening the owned instance already requested activation. Wait for
        // that handoff once. Never fight another application for focus.
        var stableEditor: AXUIElement?
        var didOwnFocus = false
        var raisedTarget = false
        for _ in 0..<100 {
            guard !app.isTerminated else { throw Failure.wrongApplication }
            guard app.isActive, NSWorkspace.shared.frontmostApplication == app else {
                if didOwnFocus { throw Failure.documentSwitch }
                try await Task.sleep(for: .milliseconds(25))
                continue
            }
            didOwnFocus = true
            var windows: CFTypeRef?
            if !raisedTarget, AXUIElementCopyAttributeValue(application, kAXWindowsAttribute as CFString, &windows) == .success,
               let owned = windows as? [AXUIElement],
               let target = owned.first(where: { window in
                   text(kAXDocumentAttribute as CFString, from: window).flatMap(URL.init(string:))?
                       .standardizedFileURL.resolvingSymlinksInPath() == document
               }) {
                guard app.isActive, NSWorkspace.shared.frontmostApplication == app else { throw Failure.documentSwitch }
                raisedTarget = true
                _ = AXUIElementPerformAction(target, kAXRaiseAction as CFString)
                _ = AXUIElementSetAttributeValue(target, kAXMainAttribute as CFString, kCFBooleanTrue)
            }
            try await Task.sleep(for: .milliseconds(25))
            if NSWorkspace.shared.frontmostApplication?.processIdentifier == app.processIdentifier,
               let editor = element(kAXFocusedUIElementAttribute as CFString, from: application),
               text(kAXRoleAttribute as CFString, from: editor) == "AXTextArea",
               let window = element(kAXWindowAttribute as CFString, from: editor),
               let focusedWindow = element(kAXFocusedWindowAttribute as CFString, from: application),
               CFEqual(window, focusedWindow) {
                let observedDocument = text(kAXDocumentAttribute as CFString, from: editor)
                    ?? text(kAXDocumentAttribute as CFString, from: window)
                if observedDocument.flatMap(URL.init(string:))?
                    .standardizedFileURL.resolvingSymlinksInPath() == document {
                    if let stableEditor, CFEqual(stableEditor, editor) { return editor }
                    stableEditor = editor
                    try await Task.sleep(for: .milliseconds(150))
                    continue
                }
            }
            stableEditor = nil
        }
        throw Failure.noFocusedEditor
    }

    static func element(_ name: CFString, from parent: AXUIElement) -> AXUIElement? {
        var value: CFTypeRef?
        guard AXUIElementCopyAttributeValue(parent, name, &value) == .success,
              let value, CFGetTypeID(value) == AXUIElementGetTypeID() else { return nil }
        return unsafeDowncast(value, to: AXUIElement.self)
    }

    static func text(_ name: CFString, from element: AXUIElement) -> String? {
        var value: CFTypeRef?
        guard AXUIElementCopyAttributeValue(element, name, &value) == .success else { return nil }
        return value as? String
    }
}

/// One disposable domain per process. Never read or alter the user's Keychain.
final class EphemeralProbeKey: ScribePersistentMemorySecurityBackend, @unchecked Sendable {
    private let lock = NSLock()
    private var item: Data?
    init(item: Data? = nil) { self.item = item }
    func copy(_ query: [String: Any]) -> ScribePersistentMemorySecurityDataResult {
        lock.withLock { .init(status: item == nil ? errSecItemNotFound : errSecSuccess, data: item) }
    }
    func add(_ attributes: [String: Any]) -> OSStatus {
        lock.withLock {
            guard item == nil else { return errSecDuplicateItem }
            item = attributes[kSecValueData as String] as? Data
            return item == nil ? errSecParam : errSecSuccess
        }
    }
    func delete(_ query: [String: Any]) -> OSStatus {
        lock.withLock { item = nil; return errSecSuccess }
    }
    func randomKeyData() -> ScribePersistentMemorySecurityDataResult {
        SystemScribePersistentMemorySecurityBackend().randomKeyData()
    }
}

private actor ForbiddenProvider: ScribeProvider {
    nonisolated let capabilities = ScribeProviderCapabilities.mock
    private(set) var count = 0
    func generate(_ request: ScribeProviderRequest) async throws -> ScribeResult {
        count += 1
        throw ScribeProviderError.offline
    }
}

final class GeneratedSpeech: AudioCaptureServing {
    private let samples: [Float]
    init(url: URL) throws {
        samples = try Data(contentsOf: url).withUnsafeBytes {
            $0.bindMemory(to: Int16.self).map { Float($0) / 32_768 }
        }
    }
    func startCapture(chunkHandler: @escaping @Sendable (AudioChunk, Double) -> Void) throws {
        for start in stride(from: 0, to: samples.count, by: 1024) {
            let chunk = Array(samples[start..<min(start + 1024, samples.count)])
            chunkHandler(.init(samples: chunk, frameCount: chunk.count, sampleRate: 16_000), 0.4)
        }
    }
    func stopCapture() -> AudioCaptureSessionMetrics {
        .init(duration: Double(samples.count) / 16_000, frameCount: samples.count, sampleRate: 16_000,
              speechDetected: true, speechFrameCount: samples.count, peakLevel: 0.5)
    }
}
