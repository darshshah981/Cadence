import AppKit
import CoreGraphics
import CryptoKit
import Foundation
@testable import Cadence

private struct DeliveryFailure: Error, CustomStringConvertible {
    let description: String
    init(_ name: String) { description = name }
}

/// Drive the real coordinator, AX target checks and event generator. Use synthetic
/// transcripts and audio. The only event destination is the owned fixture PID.
@MainActor
private final class ObservedDelivery: TextInsertionServing {
    let host: SyntheticInsertionHost
    var interrupt: (@MainActor (Int) async throws -> Void)?
    private(set) var posted = 0
    private(set) var returns = 0
    private(set) var blocked = 0
    private(set) var interventionError: Error?

    init(host: SyntheticInsertionHost) { self.host = host }

    private lazy var production = TextInsertionService(postEvent: { [unowned self] event in
        try MainActor.assumeIsolated {
            do {
                try self.host.requireOwnedProcess()
                guard let pid = self.host.processIdentifier,
                      NSWorkspace.shared.frontmostApplication?.processIdentifier == pid,
                      event.flags.intersection([.maskCommand, .maskAlternate, .maskShift, .maskControl]).isEmpty
                else { throw DeliveryFailure("destination-or-flags") }
                if event.type == .keyDown {
                    self.posted += 1
                    if event.getIntegerValueField(.keyboardEventKeycode) == 36 { self.returns += 1 }
                }
                event.postToPid(pid)
            } catch {
                self.blocked += 1
                throw error
            }
        }
    })

    func insert(_ text: String) async throws {
        try await insert(text, checkingContinuation: { _ in })
    }

    func insert(_ text: String, checkingContinuation: @MainActor (Int) async throws -> Void) async throws {
        try await insert(text, mode: .individualScalars, checkingContinuation: checkingContinuation)
    }

    func insert(_ text: String, mode: UnicodeDeliveryMode,
                checkingContinuation: @MainActor (Int) async throws -> Void) async throws {
        try await production.insert(text, mode: mode) { [self] count in
            if count > 0, let intervention = interrupt {
                interrupt = nil
                do { try await intervention(count) }
                catch { interventionError = error; throw error }
            }
            try await checkingContinuation(count)
        }
    }

    func pressReturn(into capture: ApplicationTargetCapture, whileCurrent: @MainActor () -> Bool) async throws {
        // Exercise the real process-addressed Return transport. The host
        // separately counts commands it received, including any duplicates.
        try host.requireOwnedProcess()
        guard let pid = host.processIdentifier, pid == capture.process.processIdentifier,
              capture.process.bundleIdentifier == SyntheticInsertionHost.Role.primary.rawValue,
              NSWorkspace.shared.frontmostApplication?.processIdentifier == pid else {
            throw DeliveryFailure("unowned-return")
        }
        try await TextInsertionService().pressReturn(into: capture) { [host] in
            guard (try? host.requireOwnedProcess()) != nil, host.processIdentifier == pid else { return false }
            return whileCurrent()
        }
        returns += 1
        posted += 1
    }
}

@MainActor
enum ControlledDictationDelivery {
    static func run() async throws {
        let env = ProcessInfo.processInfo.environment
        guard let app = env["CADENCE_COMPOSE_TEST_HOST_APP"], let run = env["CADENCE_COMPOSE_TEST_HOST_RUN"],
              app.hasPrefix("/"), run.hasPrefix("/") else { throw DeliveryFailure("configuration") }
        let appURL = URL(fileURLWithPath: app)
        let control = URL(fileURLWithPath: run)
        let host = try SyntheticInsertionHost(appURL: appURL, directory: control)
        let peer = try SyntheticInsertionHost(
            appURL: appURL.deletingLastPathComponent().appendingPathComponent("ComposeAlternateHost.app"),
            directory: URL(fileURLWithPath: run + "-peer"), role: .alternate
        )
        defer { host.terminateOwnedApplication(); peer.terminateOwnedApplication() }
        // Keep partial evidence available even if an individual case times out.
        setbuf(stdout, nil)
        try await peer.launch()
        try await host.launch()
        guard host.processIdentifier != peer.processIdentifier else { throw DeliveryFailure("peer") }
        let monitor = FocusedApplicationMonitor(source: WorkspaceFocusedApplicationSource(),
                                                cadenceBundleIdentifiers: [])
        monitor.start()
        defer { monitor.stop() }
        let authority = ApplicationTargetAuthority(monitor: monitor)
        let board = NSPasteboard.withUniqueName()
        let suite = "Cadence.ControlledDelivery." + UUID().uuidString
        guard let defaults = UserDefaults(suiteName: suite) else { throw DeliveryFailure("defaults") }
        defer { defaults.removePersistentDomain(forName: suite); board.releaseGlobally() }
        board.clearContents()
        guard board.setString("SYNTHETIC clipboard protection", forType: .string) else {
            throw DeliveryFailure("pasteboard-setup")
        }
        let initialChange = board.changeCount
        let engine = DictationEngineFake()
        let audio = DictationAudioFake()
        let permissions = DictationPermissionsFake()
        let delivery = ObservedDelivery(host: host)
        let arbiter = VoiceSessionArbiter()
        let personalization = PersonalizationStore(defaults: defaults)
        try personalization.save(.init(shortcuts: [.init(trigger: "Keyboard tip", template: "To continue press enter")],
                                       styleProfiles: []))
        let coordinator = DictationCoordinator(
            hotkeyService: DictationHotkeyFake(), permissionsService: permissions,
            audioCaptureService: audio, transcriptionEngine: engine, textInsertionService: delivery,
            hudController: DictationHUDFake(), analytics: AnalyticsService(isEnabled: false),
            feedbackService: DictationFeedbackFake(), sessionArbiter: arbiter,
            targetAuthority: authority, personalizationStore: personalization,
            pasteboardWriter: SystemTextPasteboardWriter(pasteboard: board),
            targetCapability: SystemDictationTargetCapabilityService(), hintDefaults: defaults
        )
        var deliveryNotice: String?
        coordinator.onDeliveryNotice = { _, notice, _ in deliveryNotice = String(describing: notice) }
        let standard = "SYNTHETIC alpha 314."
        let unicode = "SYNTHETIC café 🌿 東京."
        var config = TranscriptionConfiguration()
        config.pressEnterCommandEnabled = true
        config.appAwarePolishingEnabled = false
        var passed = 0
        var expectedReturns = 0
        var stage = ""
        func check(_ condition: Bool, _ label: String) throws {
            guard condition else { throw DeliveryFailure(stage + "-" + label) }
        }
        func begin(_ name: String, target: String = "native-editor", phrase: String = "press enter") async throws {
            stage = name
            deliveryNotice = nil
            config.pressEnterCommandPhrase = phrase
            _ = try await coordinator.updateTranscriptionConfiguration(config)
            try await host.resetAndFocus(target)
        }
        func observe(_ value: String, target: String = "native-editor", returns: Int = 0) async throws {
            if let error = delivery.interventionError { throw error }
            try check(delivery.interrupt == nil && delivery.blocked == 0, "harness-intervened-or-unused")
            let hash = SHA256.hash(data: Data(value.utf8)).map { String(format: "%02x", $0) }.joined()
            var state = try await host.command("snapshot")
            for _ in 0..<8 {
                if state.fields[target]?.sha256 == hash && state.nativeFieldReturnCount == returns { break }
                state = try await host.command("snapshot")
            }
            try check(state.syntheticOnly && host.hasCompleteControls(state), "incomplete-fields")
            try check(state.fields[target]?.sha256 == hash && state.fields[target]?.utf16Length == value.utf16.count,
                      "value-expected\(value.utf16.count)-observed\(state.fields[target]?.utf16Length ?? -1)-\(deliveryNotice ?? "none")")
            try check(state.fields.filter { $0.key != target }.values.allSatisfy { $0.isEmpty }, "redirect")
            expectedReturns += returns
            try check(state.nativeFieldReturnCount == returns && delivery.returns == expectedReturns &&
                      state.nativeEditorReturnCount == 0 && state.secureFieldReturnCount == 0 &&
                      state.webReturnCounts.values.allSatisfy { $0 == 0 } &&
                      state.nativeButtonActivationCount == 0 && state.webButtonActivationCount == 0,
                      "actions-expected\(expectedReturns)-posted\(delivery.returns)-received\(state.nativeFieldReturnCount)-\(deliveryNotice ?? "none")")
            try check(state.nativeReturnModified == false && state.nativeTextModified == false, "modifiers")
            try check(board.changeCount == initialChange &&
                      board.string(forType: .string) == "SYNTHETIC clipboard protection", "pasteboard")
            try check(arbiter.activeKind == nil && audio.startCount == audio.stopCount, "active")
            try await peer.requireAllEmpty()
            passed += 1
            print("dictation_case=\(stage) status=passed")
        }
        func dictate(_ text: String, during: @MainActor () async throws -> Void = {}) async throws {
            engine.transcript = text
            let starts = audio.startCount
            await coordinator.startDictation()
            try check(audio.startCount == starts + 1, "start")
            try await during()
            await coordinator.finishDictation()
        }
        if let token = env["CADENCE_DICTATION_JOURNEY"] {
            guard let id = UUID(uuidString: token) else { throw DeliveryFailure("invalid-journey") }
            let domain = "com.darshshah.Cadence.debug.journey." + id.uuidString
            guard let saved = UserDefaults(suiteName: domain) else { throw DeliveryFailure("journey-defaults") }
            let setup = OnboardingProgressStore(defaults: saved).load()
            guard setup.isComplete, !setup.wasSkipped, setup.currentStep == .ready else {
                throw DeliveryFailure("onboarding-incomplete")
            }
            // The signed UI process already showed the returning account. Keep
            // dictation output and permission faults local to this runner.
            var transcripts = 0
            var denied = 0
            var staleID: String?
            var unexpectedTranscript = false
            var expected = ""
            coordinator.onTranscript = { text, _, _, notice in
                transcripts += 1
                if !text.utf8.elementsEqual(expected.utf8) || notice != nil { unexpectedTranscript = true }
            }
            coordinator.onPermissionsBlocked = { denied += 1 }
            try await begin("onboarding-denied")
            permissions.microphoneGranted = false
            await coordinator.startDictation()
            try check(denied == 1 && audio.startCount == 0 && engine.startCount == 0 &&
                      arbiter.activeKind == nil && delivery.posted == 0, "unexpected-capture")
            try await host.requireAllEmpty()
            permissions.microphoneGranted = true
            config.pressEnterCommandEnabled = false
            for number in 1...100 {
                let field = number.isMultiple(of: 2) ? "native-field" : "native-editor"
                try await begin("dictation-\(number)", target: field)
                expected = number.isMultiple(of: 5) ? unicode : standard
                engine.transcript = expected
                await coordinator.startDictation(triggerMode: number.isMultiple(of: 3) ? .holdToTalk : .tapToStartStop)
                guard let current = coordinator.cancellableSessionID else { throw DeliveryFailure(stage + "-not-recording") }
                if let staleID {
                    try check(current != staleID, "reused-id")
                    coordinator.cancelDictation(sessionID: staleID)
                    try check(coordinator.cancellableSessionID == current, "stale-stop")
                }
                staleID = current
                audio.emit(0.2)
                await coordinator.finishDictation()
                try check(transcripts == number && !unexpectedTranscript && deliveryNotice == nil, "transcript")
                try check(audio.startCount == number && audio.stopCount == number && engine.startCount == number,
                          "capture-count")
                try await observe(expected + " ", target: field)
            }
            try check(passed == 100 && expectedReturns == 0 && denied == 1 && delivery.blocked == 0 &&
                      OnboardingProgressStore(defaults: saved).load() == setup, "journey-summary")
            print("dictation_delivery=passed cases=100 denial=1 recovery=1 stale_cancels=99 returns=0")
            return
        }
        try await begin("command", target: "native-field", phrase: "send now")
        try await dictate("Send now")
        try await observe("", target: "native-field", returns: 1)
        try await begin("exact-unicode", target: "native-field", phrase: "send now")
        try await dictate(unicode + " Send now")
        try await observe(unicode, target: "native-field", returns: 1)
        // This is a real editable NSTextView whose AX window is missing at
        // capture. A later valid window must not retroactively authorize Return.
        for showWindow in [false, true] {
            try await begin(showWindow ? "unpinned-restored" : "unpinned-text")
            _ = try await host.command("withhold-window")
            let captured = try await authority.capture(source: .dictation)
            let reader = SystemDictationTargetCapabilityService()
            guard case .unavailable = reader.inspectField(for: captured) else {
                throw DeliveryFailure("host-did-not-withhold-window")
            }
            try await dictate(unicode + " Press enter") {
                if showWindow {
                    _ = try await host.command("restore-window")
                    guard case .pinned = reader.inspectField(for: captured) else {
                        throw DeliveryFailure("host-window-was-not-restored")
                    }
                }
            }
            try await observe(unicode)
        }
        try await begin("selection")
        _ = try await host.command("select-fixture")
        try await dictate("Press enter")
        try await observe(standard)
        try await begin("unavailable", target: "native-button")
        try await dictate("Press enter")
        try await observe("")
        try await begin("missing-range")
        _ = try await host.command("withhold-range")
        try await dictate("Press enter")
        try await observe("")
        for (label, spoken, expected) in [
            ("shortcut", "Keyboard tip", "To continue press enter"),
            ("quoted", "She said “press enter”.", "She said “press enter”."),
            ("negated", "Do not press enter.", "Do not press enter.")
        ] {
            try await begin(label)
            try await dictate(spoken)
            try await observe(expected + " ")
        }
        for revoke in [true, false] {
            try await begin(revoke ? "disable-reenable" : "change-phrase")
            try await dictate("Press enter") {
                var changed = config
                if revoke { changed.pressEnterCommandEnabled = false }
                else { changed.pressEnterCommandPhrase = "send now" }
                coordinator.updateReturnCommand(changed)
                coordinator.updateReturnCommand(config)
            }
            try await observe("Press enter ")
        }
        func disrupt(_ mode: String) async throws {
            switch mode {
            case "peer": try await peer.resetAndFocus("native-editor")
            case "field": _ = try await host.command("focus", target: "native-field")
            case "secure": _ = try await host.command("focus", target: "native-secure")
            default: _ = try await host.command(mode)
            }
        }
        for mode in ["field", "peer", "secure", "move-caret", "select-prefix", "withhold-range"] {
            try await begin("before-" + mode)
            let seeded = mode == "move-caret" || mode == "select-prefix"
            if seeded {
                _ = try await host.command("select-fixture")
                _ = try await host.command("focus", target: "native-editor")
            }
            let posted = delivery.posted
            try await dictate(standard + " Press enter") { try await disrupt(mode) }
            try check(delivery.posted == posted, "unexpected-event")
            try await observe(seeded ? standard : "")
            try await begin("during-" + mode)
            delivery.interrupt = { count in
                try check(count == 16, "checkpoint")
                let state = try await host.command("snapshot")
                try check(state.fields["native-editor"]?.utf16Length == count, "pending-prefix")
                try await disrupt(mode)
            }
            try await dictate(standard + " Press enter")
            try await observe("SYNTHETIC alpha ")
        }
        let replacement = try SyntheticInsertionHost(
            appURL: appURL, directory: URL(fileURLWithPath: run + "-replacement")
        )
        defer { replacement.terminateOwnedApplication() }
        for mode in ["cancel", "field", "peer", "secure", "window", "microphone", "accessibility",
                     "input-monitoring", "stalled-ax", "relaunch"] {
            try await begin("startup-" + mode)
            let starts = audio.startCount
            let cancelled = engine.cancelCount
            engine.suspendStart = true
            let pending = Task { await coordinator.startDictation() }
            for _ in 0..<300 where engine.startContinuation == nil {
                try await Task.sleep(for: .milliseconds(10))
            }
            guard let resume = engine.startContinuation, let id = coordinator.cancellableSessionID else {
                throw DeliveryFailure(stage + "-no-wait")
            }
            do {
                switch mode {
                case "cancel": coordinator.cancelDictation(sessionID: id)
                case "microphone": permissions.microphoneGranted = false
                case "accessibility": permissions.accessibilityGranted = false
                case "input-monitoring": permissions.inputMonitoringGranted = false
                case "stalled-ax": _ = try await host.command("stall-accessibility")
                case "relaunch":
                    let oldPID = host.processIdentifier
                    let oldHash = try host.binaryHash()
                    host.terminateOwnedApplication()
                    try await host.waitTerminated()
                    try await replacement.launch()
                    try await replacement.resetAndFocus("native-editor")
                    try check(replacement.processIdentifier != oldPID &&
                              replacement.instanceID != host.instanceID, "same-instance")
                    let newHash = try replacement.binaryHash()
                    try check(oldHash == newHash, "different-executable")
                case "window":
                    _ = try await host.command("close-window")
                    _ = try await host.command("reopen-window")
                    try await host.waitReady()
                    try await host.resetAndFocus("native-editor")
                default: try await disrupt(mode)
                }
            } catch {
                coordinator.cancelDictation(sessionID: id)
                resume.resume()
                await pending.value
                throw error
            }
            engine.suspendStart = false
            engine.startContinuation = nil
            resume.resume()
            await pending.value
            permissions.microphoneGranted = true
            permissions.accessibilityGranted = true
            permissions.inputMonitoringGranted = true
            let clean = audio.startCount == starts && engine.cancelCount > cancelled && arbiter.activeKind == nil
            if !clean { await coordinator.cancelDictation(sessionID: id)?.value }
            try check(clean, "started-or-leaked")
            if mode == "relaunch" {
                try await replacement.requireAllEmpty()
                try await peer.requireAllEmpty()
                try check(delivery.blocked == 0 && board.changeCount == initialChange, "unexpected-write")
                passed += 1
                print("dictation_case=\(stage) status=passed")
            } else {
                try await observe("")
            }
        }
        try check(passed == 34 && expectedReturns == 2, "count")
        print("dictation_delivery=passed cases=\(passed) returns=\(expectedReturns) private_board=unchanged misdirected=0")
    }
}
