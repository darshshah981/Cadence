import ApplicationServices
import CoreGraphics
import Foundation
import Testing
@testable import Cadence

private final class RecordingTextEventPoster: UnicodeTextEventPosting {
    private(set) var fragments: [String] = []
    func post(_ scalar: Unicode.Scalar) throws { Issue.record("Unexpected scalar post") }
    func postText(_ text: String) throws { fragments.append(text) }
}

struct TextInsertionCapabilityTests {
    @Test @MainActor
    func cursorReadPrefersTheSingleRangeAndCanUseOneAlternative() throws {
        typealias Service = SystemDictationTargetCapabilityService
        var raw = CFRange(location: 11, length: 0)
        let caret = try #require(AXValueCreate(.cfRange, &raw))
        let expected = NSRange(location: 11, length: 0)
        var calls = [String]()
        let direct = try Service.selectionRange { key in
            calls.append(key as String)
            return (.success, caret)
        }
        #expect(direct == expected)
        #expect(calls == ["AXSelectedTextRange"])
        for missing in [AXError.noValue, .attributeUnsupported, .notImplemented] {
            calls = []
            let fallback = try Service.selectionRange { key in
                calls.append(key as String)
                return key as String == "AXSelectedTextRange" ? (missing, nil) : (.success, [caret] as NSArray)
            }
            #expect(fallback == expected)
            #expect(calls == ["AXSelectedTextRange", "AXSelectedTextRanges"])
            let absent = try Service.selectionRange { _ in (missing, nil) }
            #expect(absent == nil)
        }
    }

    @Test @MainActor
    func ambiguousMalformedAndFailedCursorReadsNeverBecomeUnobservedTyping() throws {
        typealias Service = SystemDictationTargetCapabilityService
        var raw = CFRange(location: 7, length: 0)
        let caret = try #require(AXValueCreate(.cfRange, &raw))
        var invalid = CFRange(location: NSNotFound, length: 1)
        let bad = try #require(AXValueCreate(.cfRange, &invalid))
        for alternative: CFTypeRef in [[caret, caret] as NSArray, [bad] as NSArray, ["invalid"] as NSArray, caret] {
            #expect(throws: CadenceError.self) {
                _ = try Service.selectionRange { key in
                    key as String == "AXSelectedTextRange" ? (.noValue, nil) : (.success, alternative)
                }
            }
        }
        #expect(throws: DictationCursorReadError.self) {
            _ = try Service.selectionRange { _ in (.cannotComplete, nil) }
        }
        for status in [AXError.invalidUIElement, .success] {
            var attemptedAlternative = false
            #expect(throws: CadenceError.self) {
                _ = try Service.selectionRange { key in
                    if key as String == "AXSelectedTextRange" { return (status, nil) }
                    attemptedAlternative = true
                    return (.success, [caret] as NSArray)
                }
            }
            #expect(!attemptedAlternative)
        }
    }

    @Test @MainActor
    func bulkMetadataPreservesPositionsAndRejectsTransportErrors() throws {
        typealias Capability = SystemDictationTargetCapabilityService
        func encoded(_ error: AXError) throws -> AXValue {
            var value = error
            return try #require(AXValueCreate(.axError, &value))
        }
        let secure = "AXSecureTextField" as CFString
        for absent in [AXError.attributeUnsupported, .noValue, .notImplemented] {
            let answer = try Capability.unpackMetadata([secure, kCFNull!, try encoded(absent)] as CFArray,
                                                       expectedCount: 3)
            #expect(answer[0] as? String == "AXSecureTextField")
            #expect(answer[1] == nil && answer[2] == nil)
        }
        for failure in [AXError.cannotComplete, .invalidUIElement, .apiDisabled, .failure, .success] {
            let values = [secure, try encoded(failure)] as CFArray
            #expect(throws: (any Error).self) { try Capability.unpackMetadata(values, expectedCount: 2) }
        }
        var selection = CFRange(location: 0, length: 1)
        let wrong = try #require(AXValueCreate(.cfRange, &selection))
        #expect(throws: (any Error).self) { try Capability.unpackMetadata([wrong] as CFArray, expectedCount: 1) }
        #expect(throws: (any Error).self) { try Capability.unpackMetadata([secure] as CFArray, expectedCount: 2) }
        #expect(throws: (any Error).self) { try Capability.unpackMetadata(nil, expectedCount: 2) }
    }

    @Test
    func processBoundTextRequiresAQualifiedEditorAndExactLaunch() {
        let bundle = "com.apple.TextEdit"
        let path = URL(fileURLWithPath: "/Applications/TestEditor.app")
        let launch = Date(timeIntervalSince1970: 123_456)
        let target = ApplicationProcessIdentity(processIdentifier: 51, bundleIdentifier: bundle, bundleURL: path,
                                                incarnation: UUID(), launchDate: launch)
        let guardrail = VerifiedTextDestination(process: target)
        func observed(pid: Int32 = 51, app: String = "com.apple.TextEdit", url: URL? = nil,
                      time: Date? = nil) -> RuntimeApplicationProcessSnapshot {
            RuntimeApplicationProcessSnapshot(processIdentifier: pid, bundleIdentifier: app, bundleURL: url ?? path,
                                              displayName: nil, launchDate: time ?? launch)
        }
        for id in [bundle, "com.google.Chrome", "com.google.Chrome.beta"] {
            #expect(VerifiedTextDestination.supports(id, mode: .boundedText))
            #expect(!VerifiedTextDestination.supports(id, mode: .individualScalars))
        }
        #expect(!VerifiedTextDestination.supports("com.google.Chrome.helper", mode: .boundedText))
        #expect(guardrail.matches(observed(), frontmost: 51))
        #expect(!guardrail.matches(observed(), frontmost: 52))
        #expect(!guardrail.matches(observed(), frontmost: nil))
        #expect(!guardrail.matches(nil, frontmost: 51))
        #expect(!guardrail.matches(observed(pid: 52), frontmost: 51))
        #expect(!guardrail.matches(observed(app: "com.apple.TextEdit.helper"), frontmost: 51))
        #expect(!guardrail.matches(observed(url: path.appendingPathComponent("copy")), frontmost: 51))
        #expect(!guardrail.matches(observed(time: launch.addingTimeInterval(1)), frontmost: 51))
        let undated = ApplicationProcessIdentity(processIdentifier: 51, bundleIdentifier: bundle,
                                                 bundleURL: path, incarnation: UUID())
        #expect(!VerifiedTextDestination(process: undated).matches(observed(), frontmost: 51))
    }

    @MainActor @Test
    func boundDeliveryNeverIgnoresAnInjectedTransportOrRetriesItGlobally() async throws {
        let target = ApplicationProcessIdentity(processIdentifier: 99, bundleIdentifier: "com.apple.TextEdit",
                                                bundleURL: URL(fileURLWithPath: "/Applications/TestEditor.app"),
                                                incarnation: UUID(), launchDate: Date())
        let capture = ApplicationTargetCapture(process: target, identityRevision: 1, captureRevision: 1,
                                               source: .scribeAccessibility)
        let recorder = RecordingTextEventPoster()
        let delivery: any TextInsertionServing = TextInsertionService(
            isAccessibilityTrusted: { true }, postEvent: { _ in Issue.record("Unexpected global event") },
            unicodePosterFactory: { recorder }
        )
        try await delivery.insert("Synthetic café 🌿", into: capture, mode: .boundedText) { _ in }
        #expect(recorder.fragments.joined() == "Synthetic café 🌿")
        var calls = 0
        let stopped = TextInsertionService(isAccessibilityTrusted: { true }, postEvent: { _ in
            calls += 1
            throw ApplicationTargetAuthorityError.targetChanged
        })
        await #expect(throws: ApplicationTargetAuthorityError.targetChanged) {
            try await stopped.insert("One batch", into: capture, mode: .boundedText) { _ in }
        }
        #expect(calls == 1)
    }

    @MainActor @Test
    func returnRevalidatesBeforeTheFirstEventAndNeverReplaysAnUncertainCommand() async throws {
        let target = ApplicationProcessIdentity(
            processIdentifier: 51, bundleIdentifier: "example.invalid.editor",
            bundleURL: URL(fileURLWithPath: "/Applications/TestEditor.app"),
            incarnation: UUID(), launchDate: Date()
        )
        let capture = ApplicationTargetCapture(process: target, identityRevision: 1, captureRevision: 1,
                                               source: .scribeAccessibility)
        var events = [CGEventType]()
        var current = true
        let service = TextInsertionService(isAccessibilityTrusted: { true }, postEvent: { event in
            #expect(event.getIntegerValueField(.keyboardEventKeycode) == 36)
            #expect(event.flags.isEmpty)
            events.append(event.type)
            if event.type == .keyDown { current = false }
        })
        do {
            try await service.pressReturn(into: capture, whileCurrent: { false })
            Issue.record("A stale command must not be posted")
        } catch let error as CadenceError {
            #expect(error == .returnSkipped)
        }
        #expect(events.isEmpty)
        try await service.pressReturn(into: capture, whileCurrent: { current })
        #expect(events == [.keyDown, .keyUp])
        #expect(!current)

        events = []
        let interrupted = TextInsertionService(isAccessibilityTrusted: { true }, postEvent: { event in
            events.append(event.type)
            if event.type == .keyUp { throw ApplicationTargetAuthorityError.targetChanged }
        })
        await #expect(throws: GuardedTextInsertionError.uncertainPartialInsertion) {
            try await interrupted.pressReturn(into: capture, whileCurrent: { true })
        }
        #expect(events == [.keyDown, .keyUp])

        events = []
        let refused = TextInsertionService(isAccessibilityTrusted: { true }, postEvent: { event in
            events.append(event.type)
            throw ApplicationTargetAuthorityError.targetChanged
        })
        do {
            try await refused.pressReturn(into: capture, whileCurrent: { true })
            Issue.record("A first-event refusal must be reported")
        } catch let error as CadenceError {
            #expect(error == .returnSkipped)
        }
        #expect(events == [.keyDown])
    }

    @MainActor @Test
    func deniedKeyUpInFirstFragmentIsAnUncertainWrite() async throws {
        var events: [CGEventType] = []
        let interrupted = TextInsertionService(isAccessibilityTrusted: { true }, postEvent: { event in
            events.append(event.type)
            if event.type == .keyUp { throw ApplicationTargetAuthorityError.targetChanged }
        })
        await #expect(throws: GuardedTextInsertionError.uncertainPartialInsertion) {
            try await interrupted.insert("First fragment", mode: .boundedText) { _ in }
        }
        #expect(events == [.keyDown, .keyUp])
    }

    @Test
    func onlyConfirmedTextInputGetsMultiCharacterEvents() {
        let conventional: [DictationTargetCapabilityAssessment] = [
            .editable(.selectedTextSettable), .editable(.standardTextRole)
        ]
        let other: [DictationTargetCapabilityAssessment] = [
            .unknown(.webTextCursorHint), .unknown(.unrecognizedRole), .editable(.editableAncestor)
        ]
        #expect(conventional.allSatisfy { $0.unicodeDeliveryMode == .boundedText })
        #expect(other.allSatisfy { $0.unicodeDeliveryMode == .individualScalars })
        for standard in conventional {
            #expect(other.allSatisfy { !$0.permitsContinuation(from: standard) })
        }
    }

    @MainActor @Test
    func largerEventsRequireTheirDestinationAndStopAtTheFirstRejectedCheckpoint() async throws {
        let poster = RecordingTextEventPoster()
        let service = TextInsertionService(isAccessibilityTrusted: { true }, unicodePosterFactory: { poster })
        let app = ApplicationProcessIdentity(processIdentifier: 42, bundleIdentifier: "com.apple.TextEdit",
            bundleURL: URL(fileURLWithPath: "/System/Applications/TextEdit.app"), incarnation: UUID(), launchDate: Date())
        func capture(_ source: ApplicationTargetCapture.Source) -> ApplicationTargetCapture {
            .init(process: app, identityRevision: 1, captureRevision: 2, source: source)
        }
        let prefix = String(repeating: "x", count: 60) + "🌿  "
        let suffix = "e\u{301} and a second line\r\n東京"
        let text = prefix + suffix
        await #expect(throws: ApplicationTargetAuthorityError.targetChanged) {
            try await service.insert(text, mode: .pinnedTextEdit) { _ in }
        }
        await #expect(throws: ApplicationTargetAuthorityError.targetChanged) {
            try await service.insert(text, into: capture(.scribeAccessibility), mode: .pinnedTextEdit) { _ in }
        }
        #expect(poster.fragments.isEmpty)
        await #expect(throws: GuardedTextInsertionError.stoppedBetweenBatches(postedUTF16: 64)) {
            try await service.insert(text, into: capture(.dictation), mode: .pinnedTextEdit) { count in
                #expect(count == 64)
                throw CadenceError.selectionMoved
            }
        }
        #expect(poster.fragments == [prefix])
        #expect(DictationUnsentText(text: text, postedUTF16: 64)?.remainder.utf8.elementsEqual(suffix.utf8) == true)
    }

    @MainActor @Test
    func boundedTextEventsRetainWhitespaceAndGraphemesWithExactProgress() async throws {
        let poster = RecordingTextEventPoster()
        let service = TextInsertionService(isAccessibilityTrusted: { true }, unicodePosterFactory: { poster })
        let prefix = String(repeating: "a", count: 13) + "  "
        let text = prefix + "👩🏽‍💻 e\u{301} 東京\r\nlet n = 12.50  \n" + "x" + String(repeating: "\u{301}", count: 40)
        var boundaries: [Int] = []
        try await service.insert(text, mode: .boundedText) { count in
            #expect(count == poster.fragments.joined().utf16.count)
            boundaries.append(count)
        }
        #expect(poster.fragments.joined().utf8.elementsEqual(text.utf8))
        #expect(poster.fragments.allSatisfy { !$0.isEmpty && $0.utf16.count <= 16 })
        #expect(poster.fragments.first == prefix)
        #expect(poster.fragments[1].hasPrefix("👩🏽‍💻"))
        #expect(poster.fragments.contains { $0.hasSuffix("\r") })
        #expect(poster.fragments.contains("\n"))
        #expect(boundaries.count + 1 == poster.fragments.count)
        #expect(boundaries == boundaries.sorted())
    }

    @MainActor @Test
    func rejectedTextCheckpointReportsOnlyTheUnattemptedSuffix() async throws {
        let poster = RecordingTextEventPoster()
        let service = TextInsertionService(isAccessibilityTrusted: { true }, unicodePosterFactory: { poster })
        let prefix = "Nila, Friday is "
        let sentence = prefix + "tentative."
        await #expect(throws: GuardedTextInsertionError.stoppedBetweenBatches(postedUTF16: 16)) {
            try await service.insert(sentence, mode: .boundedText) { _ in throw CadenceError.selectionMoved }
        }
        #expect(poster.fragments == [prefix])
        #expect(DictationUnsentText(text: sentence, postedUTF16: 16)?.remainder == "tentative.")
    }

    @MainActor @Test
    func interruptedBatchKeepsJoinedEmojiInTheRecoverableSuffix() async throws {
        let poster = FailingUnicodeScalarPoster(failOnCall: Int.max)
        let service = TextInsertionService(isAccessibilityTrusted: { true }, unicodePosterFactory: { poster })
        let prefix = String(repeating: "a", count: 15)
        let suffix = "👩🏽‍💻 review"
        let text = prefix + suffix
        await #expect(throws: GuardedTextInsertionError.stoppedBetweenBatches(postedUTF16: 15)) {
            try await service.insert(text) { _ in throw CadenceError.selectionMoved }
        }
        let count = poster.posted.reduce(0) { $0 + $1.utf16.count }
        #expect(DictationUnsentText(text: text, postedUTF16: count)?.remainder == suffix)
    }

    @MainActor @Test
    func stableCheckpointsPreserveUnicodeAndRecheckBeforeEachNewLine() async throws {
        let poster = FailingUnicodeScalarPoster(failOnCall: Int.max)
        let service = TextInsertionService(isAccessibilityTrusted: { true }, unicodePosterFactory: { poster })
        let text = "Hello\n" + String(repeating: "e\u{301}🌿", count: 15) + "\n終わり"
        var checks: [Int] = []
        try await service.insert(text) { units in
            checks.append(poster.posted.count)
            #expect(units == poster.posted.reduce(0) { $0 + $1.utf16.count })
        }
        #expect(poster.posted == Array(text.unicodeScalars))
        // The old offset 16 split an e from its combining accent.
        #expect(checks == [6, 21, 36, 52])
    }

    @MainActor @Test
    func permissionRevocationStopsAnInFlightPost() async throws {
        let poster = FailingUnicodeScalarPoster(failOnCall: Int.max)
        let service = TextInsertionService(
            isAccessibilityTrusted: { poster.posted.isEmpty }, unicodePosterFactory: { poster }
        )
        let text = "Line one\nDo not post the rest"
        let boundary = "Line one\n".utf16.count
        await #expect(throws: GuardedTextInsertionError.stoppedBetweenBatches(postedUTF16: boundary)) {
            try await service.insert(text)
        }
        #expect(DictationUnsentText(text: text, postedUTF16: boundary)?.remainder == "Do not post the rest")
        #expect(poster.posted == Array("Line one\n".unicodeScalars))
    }

    @Test
    func emojiIsOneCompleteUnicodeScalarInEachKeyboardEvent() throws {
        let poster = try SystemUnicodeScalarEventPoster()
        let scalar = "🌿".unicodeScalars.first!
        let events = try poster.events(for: scalar)
        #expect(events.count == 2)
        for event in events {
            var units = [UInt16](repeating: 0, count: 2)
            var length = 0
            units.withUnsafeMutableBufferPointer { buffer in
                event.keyboardGetUnicodeString(maxStringLength: buffer.count, actualStringLength: &length,
                                               unicodeString: buffer.baseAddress!)
            }
            #expect(length == 2)
            #expect(units == Array("🌿".utf16))
        }
    }

    @Test
    func failureAfterOnePostedUnicodeCharacterIsUncertain() async throws {
        let poster = FailingUnicodeScalarPoster(failOnCall: 2)
        let service = TextInsertionService(
            isAccessibilityTrusted: { true }, unicodePosterFactory: { poster }
        )

        await #expect(throws: GuardedTextInsertionError.uncertainPartialInsertion) {
            try await service.insert("AB")
        }
        #expect(poster.posted == Array("A".unicodeScalars))
    }

    @Test
    func failureBeforeAnyUnicodeCharacterPreservesTheOriginalError() async throws {
        let poster = FailingUnicodeScalarPoster(failOnCall: 1)
        let service = TextInsertionService(
            isAccessibilityTrusted: { true }, unicodePosterFactory: { poster }
        )

        await #expect(throws: CadenceError.eventSourceUnavailable) {
            try await service.insert("AB")
        }
        #expect(poster.posted.isEmpty)
    }

    @Test
    func cancelledBeforeInsertionEmitsNoKeyboardEvents() async throws {
        let poster = FailingUnicodeScalarPoster(failOnCall: Int.max)
        let service = TextInsertionService(
            isAccessibilityTrusted: { true }, unicodePosterFactory: { poster }
        )
        let task = Task {
            withUnsafeCurrentTask { $0?.cancel() }
            try await service.insert("AB")
        }
        await #expect(throws: CancellationError.self) { try await task.value }
        #expect(poster.posted.isEmpty)
    }

    @Test
    func cancellationAfterOneCharacterStopsPostingAndReportsUncertainty() async throws {
        let poster = CancelAfterFirstUnicodeScalarPoster()
        let service = TextInsertionService(
            isAccessibilityTrusted: { true }, unicodePosterFactory: { poster }
        )
        await #expect(throws: GuardedTextInsertionError.uncertainPartialInsertion) {
            try await service.insert("AB")
        }
        #expect(poster.posted == Array("A".unicodeScalars))
    }

    @Test
    func secureSubroleOverridesTextRoleSettableTextAndCursorHints() {
        for role in ["AXTextField", "AXButton", nil] {
            let assessment = DictationTargetCapabilityPolicy.assess(
                .init(role: role, selectedTextIsSettable: true, hasTextCursorHint: true, subrole: "AXSecureTextField"),
                bundleIdentifier: "com.cadence.synthetic"
            )
            #expect(assessment == .notEditable(.secureTextRole))
            #expect(!assessment.supportsCommandReturn)
        }
    }

    @Test
    func secureEditableAncestorPreventsTypingIntoItsDescendant() {
        #expect(DictationTargetCapabilityPolicy.assess(
            .init(role: "AXStaticText", selectedTextIsSettable: true, editableAncestorIsEditable: true, hasSecureEditableAncestor: true),
            bundleIdentifier: "com.cadence.synthetic"
        ) == .notEditable(.secureTextRole))
    }

    @Test
    func webComposerWithButtonRoleAndTextCursorIsNotDefinitelyNonEditable() {
        let capability = FocusedTextElementCapability(
            role: "AXButton",
            selectedTextIsSettable: false,
            hasTextCursorHint: true
        )
        let assessment = DictationTargetCapabilityPolicy.assess(
            capability, bundleIdentifier: "com.meta.endo"
        )
        #expect(!assessment.isDefinitelyNotEditable)
        #expect(assessment.needsClipboardBackup)
        #expect(!assessment.supportsCommandReturn)
    }

    @Test
    func ordinaryButtonWithoutTextCursorStillCopies() {
        #expect(DictationTargetCapabilityPolicy.assess(
            .init(role: "AXButton", selectedTextIsSettable: false),
            bundleIdentifier: "com.meta.endo"
        ) == .notEditable(.nonTextRole))
    }

    @Test
    func terminalTextAreaAcceptsKeyboardInsertionWithoutSettableTextAttributes() {
        let capability = FocusedTextElementCapability(
            role: "AXTextArea",
            selectedTextIsSettable: false
        )

        #expect(DictationTargetCapabilityPolicy.assess(
            capability,
            bundleIdentifier: "com.apple.Terminal"
        ) == .editable(.standardTextRole))
    }

    @Test
    func standardTextAreaAcceptsKeyboardInsertionWithoutSettableAttributes() {
        let capability = FocusedTextElementCapability(
            role: "AXTextArea",
            selectedTextIsSettable: false
        )

        #expect(DictationTargetCapabilityPolicy.assess(
            capability,
            bundleIdentifier: "com.apple.Safari"
        ) == .editable(.standardTextRole))
    }

    @Test
    func editableAncestorAllowsInsertionForWebEditorFocusedDescendant() {
        let capability = FocusedTextElementCapability(
            role: "AXStaticText",
            selectedTextIsSettable: false,
            editableAncestorIsEditable: true
        )

        #expect(DictationTargetCapabilityPolicy.assess(
            capability,
            bundleIdentifier: "com.apple.Safari"
        ) == .editable(.editableAncestor))
    }

    @Test
    func terminalSecureFieldStillFailsClosed() {
        let capability = FocusedTextElementCapability(
            role: "AXSecureTextField",
            selectedTextIsSettable: true,
            hasTextCursorHint: true
        )

        #expect(DictationTargetCapabilityPolicy.assess(
            capability,
            bundleIdentifier: "com.apple.Terminal"
        ) == .notEditable(.secureTextRole))
    }

    @Test
    func focusedWindowWithoutTextControlStillCopies() {
        let capability = FocusedTextElementCapability(
            role: "AXWindow",
            selectedTextIsSettable: false
        )

        #expect(DictationTargetCapabilityPolicy.assess(
            capability,
            bundleIdentifier: "com.apple.Safari"
        ) == .notEditable(.nonTextRole))
    }

    @Test
    func unrecognizedCustomEditorRoleRemainsUnknownInsteadOfCopyOnly() {
        let capability = FocusedTextElementCapability(
            role: "AXWebArea",
            selectedTextIsSettable: false
        )

        #expect(DictationTargetCapabilityPolicy.assess(
            capability,
            bundleIdentifier: "com.openai.codex"
        ) == .unknown(.unrecognizedRole))
    }
}

private final class FailingUnicodeScalarPoster: UnicodeScalarEventPosting {
    let failOnCall: Int
    private(set) var posted: [Unicode.Scalar] = []
    private var calls = 0

    init(failOnCall: Int) { self.failOnCall = failOnCall }

    func post(_ scalar: Unicode.Scalar) throws {
        calls += 1
        if calls == failOnCall { throw CadenceError.eventSourceUnavailable }
        posted.append(scalar)
    }
}

private final class CancelAfterFirstUnicodeScalarPoster: UnicodeScalarEventPosting {
    private(set) var posted: [Unicode.Scalar] = []

    func post(_ scalar: Unicode.Scalar) throws {
        posted.append(scalar)
        if posted.count == 1 {
            withUnsafeCurrentTask { $0?.cancel() }
        }
    }
}
