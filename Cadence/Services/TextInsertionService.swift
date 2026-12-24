import AppKit
import ApplicationServices
import Foundation

protocol TextInsertionServing: AnyObject {
    func insert(_ text: String) async throws
    @MainActor func insert(_ text: String, checkingContinuation: @MainActor (_ postedUTF16Count: Int) async throws -> Void) async throws
    @MainActor func pressReturn() async throws
    func deleteLastInsertion() async throws
}

extension TextInsertionServing {
    // Single-effect adapters have no continuation. Streaming adapters must
    // recheck the target after yielding and before posting any more text.
    @MainActor
    func insert(_ text: String, checkingContinuation: @MainActor (_ postedUTF16Count: Int) async throws -> Void) async throws {
        try await insert(text)
    }
}

/// Ephemeral AX identity and range metadata. Never reads editor values or selection text.
enum DictationFieldInspection {
    case secure
    case unavailable
    case pinned(isCurrent: @MainActor () -> Bool, readRange: @MainActor () -> NSRange?)
}

/// Both insertion paths observe only UTF-16 range metadata after posting.
/// A pending selection can collapse once. It cannot reappear, move behind
/// acknowledged text or jump past the end of the batch.
struct InsertionCaretProgress {
    enum Observation { case pending, confirmed, invalid }

    // Front-load the first retry without increasing the number of reads or
    // the total scheduled wait. Selected-text reads have a separate AX budget.
    static let dictationDelays = [2, 6, 9, 9, 9, 9, 9, 9, 9, 9]
    static let replacementDelays = [2, 10, 16, 22, 30]

    private let original: NSRange
    private let end: Int
    private var floor: Int
    private var selectionMayRemain: Bool

    init?(original: NSRange, posted: Int, acknowledged: Int) {
        guard original.location >= 0, original.location != NSNotFound,
              original.length >= 0, original.length <= Int.max - original.location,
              acknowledged >= 0, acknowledged <= posted,
              posted < Int.max - original.location,
              posted > 0 || original.length == 0 else { return nil }
        self.original = original
        end = original.location + posted
        floor = original.location + acknowledged
        selectionMayRemain = acknowledged == 0
    }

    mutating func observe(_ range: NSRange) -> Observation {
        if range.length != 0 {
            return selectionMayRemain && range == original ? .pending : .invalid
        }
        guard (floor...end).contains(range.location) else { return .invalid }
        selectionMayRemain = false
        floor = range.location
        return floor == end ? .confirmed : .pending
    }
}

/// Only use a range if the editor exposed it when recording started.
/// Once pinned, a missing range is a failed check, not a weaker fallback.
@MainActor
struct DictationSelectionPin {
    let original: NSRange
    let readRange: @MainActor () -> NSRange?

    init?(readRange: @escaping @MainActor () -> NSRange?) {
        guard let range = readRange(), range.location >= 0, range.location != NSNotFound,
              range.length >= 0, range.length <= Int.max - range.location else { return nil }
        self.original = range
        self.readRange = readRange
    }

    var isUnchanged: Bool { readRange() == original }

    private func expectedCaret(afterUTF16Count length: Int) -> Int? {
        guard length >= 0 else { return nil }
        guard length < Int.max - original.location, length > 0 || original.length == 0 else { return nil }
        return original.location + length
    }

    func matchesInsertion(of text: String) -> Bool {
        matchesProgress(postedUTF16Count: text.utf16.count)
    }

    func matchesProgress(postedUTF16Count: Int) -> Bool {
        guard let expected = expectedCaret(afterUTF16Count: postedUTF16Count) else { return false }
        return readRange() == NSRange(location: expected, length: 0)
    }

    func awaitInsertion(of text: String, fieldIsCurrent: @MainActor () -> Bool) async -> Bool {
        await awaitProgress(postedUTF16Count: text.utf16.count, fieldIsCurrent: fieldIsCurrent)
    }

    /// Allow queued events to catch up only within the current batch.
    /// A cursor that moves behind acknowledged text cannot be a pending prefix.
    func awaitProgress(
        postedUTF16Count: Int, acknowledged: Int = 0, fieldIsCurrent: @MainActor () -> Bool
    ) async -> Bool {
        guard var progress = InsertionCaretProgress(
            original: original, posted: postedUTF16Count, acknowledged: acknowledged
        ) else { return false }
        let clock = ContinuousClock()
        let deadline = clock.now.advanced(by: .milliseconds(80))
        var delays = InsertionCaretProgress.dictationDelays.makeIterator()
        while !Task.isCancelled, fieldIsCurrent(), let range = readRange() {
            switch progress.observe(range) {
            case .confirmed:
                // A pinned element can still answer after it loses focus
                // during the AX read. Its offset alone cannot authorize a post.
                return !Task.isCancelled && fieldIsCurrent()
            case .invalid: return false
            case .pending: break
            }
            guard clock.now < deadline, let delay = delays.next() else { return false }
            do { try await clock.sleep(until: min(deadline, clock.now.advanced(by: .milliseconds(delay)))) }
            catch { return false }
        }
        return false
    }
}

@MainActor
protocol DictationTargetCapabilityServing: AnyObject {
    func inspectField(for capture: ApplicationTargetCapture) -> DictationFieldInspection
    func assessFocusedElement(
        for capture: ApplicationTargetCapture
    ) -> DictationTargetCapabilityAssessment
}

extension DictationTargetCapabilityServing {
    func inspectField(for capture: ApplicationTargetCapture) -> DictationFieldInspection {
        assessFocusedElement(for: capture).reason == .secureTextRole ? .secure : .unavailable
    }
}

enum DictationTargetCapabilityReason: String, Equatable, Sendable {
    case accessibilityUnavailable
    case focusedElementUnavailable
    case roleUnavailable
    case selectedTextSettable
    case standardTextRole
    case editableAncestor
    case webTextCursorHint
    case secureTextRole
    case nonTextRole
    case unrecognizedRole
}

enum DictationTargetCapabilityAssessment: Equatable, Sendable {
    case editable(DictationTargetCapabilityReason)
    case notEditable(DictationTargetCapabilityReason)
    case unknown(DictationTargetCapabilityReason)

    var reason: DictationTargetCapabilityReason {
        switch self {
        case .editable(let reason), .notEditable(let reason), .unknown(let reason):
            return reason
        }
    }

    var isDefinitelyNotEditable: Bool {
        if case .notEditable = self { return true }
        return false
    }

    // An unknown custom editor can retain its guarded backup route. Loss
    // of a previously known editing capability cannot silently enter it.
    func permitsContinuation(from initial: Self) -> Bool {
        guard reason != .accessibilityUnavailable, !isDefinitelyNotEditable else { return false }
        if case .unknown = self { return self == initial }
        return true
    }

    var needsClipboardBackup: Bool {
        if case .unknown = self { return true }
        return false
    }

    var supportsCommandReturn: Bool {
        if case .editable = self { return true }
        return false
    }
}

struct FocusedTextElementCapability: Equatable, Sendable {
    let role: String?
    let selectedTextIsSettable: Bool
    var editableAncestorIsEditable = false
    var hasTextCursorHint = false
    var subrole: String? = nil
    var hasSecureEditableAncestor = false
}

enum DictationTargetCapabilityPolicy {
    private static let textRoles: Set<String> = [
        "AXTextField",
        "AXTextArea",
        "AXComboBox"
    ]
    private static let nonTextRoles: Set<String> = [
        "AXButton",
        "AXCheckBox",
        "AXImage",
        "AXLink",
        "AXList",
        "AXMenuBar",
        "AXMenuItem",
        "AXOutline",
        "AXRadioButton",
        "AXScrollBar",
        "AXSlider",
        "AXStaticText",
        "AXTabGroup",
        "AXTable",
        "AXToolbar",
        "AXWindow"
    ]

    static func assess(
        _ capability: FocusedTextElementCapability,
        bundleIdentifier _: String
    ) -> DictationTargetCapabilityAssessment {
        guard capability.role != "AXSecureTextField",
              capability.subrole != "AXSecureTextField",
              !capability.hasSecureEditableAncestor else {
            return .notEditable(.secureTextRole)
        }
        guard let role = capability.role else {
            return .unknown(.roleUnavailable)
        }
        if capability.selectedTextIsSettable {
            return .editable(.selectedTextSettable)
        }
        if textRoles.contains(role) {
            return .editable(.standardTextRole)
        }
        if capability.editableAncestorIsEditable {
            return .editable(.editableAncestor)
        }
        // Some web composers expose a containing button instead of the actual
        // editor. A text-cursor hint makes that role inconclusive, not confirmed
        // editable: attempt typing with clipboard backup, but never press Return.
        if role == "AXButton", capability.hasTextCursorHint {
            return .unknown(.webTextCursorHint)
        }
        if nonTextRoles.contains(role) {
            return .notEditable(.nonTextRole)
        }
        return .unknown(.unrecognizedRole)
    }
}

@MainActor
final class SystemDictationTargetCapabilityService: DictationTargetCapabilityServing {
    // Keep the pre-recording path limited to non-content metadata. Only set timeouts
    // on these local AX references, never on the system-wide object.
    func inspectField(for capture: ApplicationTargetCapture) -> DictationFieldInspection {
        guard AXIsProcessTrusted() else { return .unavailable }
        let app = AXUIElementCreateApplication(capture.process.processIdentifier)
        guard AXUIElementSetMessagingTimeout(app, 0.01) == .success,
              let field = elementAttribute(kAXFocusedUIElementAttribute as CFString, from: app) else { return .unavailable }
        func secure(_ element: AXUIElement) -> Bool {
            guard AXUIElementSetMessagingTimeout(element, 0.01) == .success else { return false }
            return stringAttribute(kAXRoleAttribute as CFString, from: element) == "AXSecureTextField"
                || stringAttribute(kAXSubroleAttribute as CFString, from: element) == "AXSecureTextField"
        }
        if secure(field) || elementAttribute("AXEditableAncestor" as CFString, from: field).map(secure) == true {
            return .secure
        }
        let pid = capture.process.processIdentifier
        var owner: pid_t = 0
        guard AXUIElementGetPid(field, &owner) == .success, owner == pid,
              let window = elementAttribute(kAXWindowAttribute as CFString, from: field) else {
            return .unavailable
        }
        return .pinned(isCurrent: { [weak self] in
            guard let self, AXIsProcessTrusted(),
                  let current = self.elementAttribute(kAXFocusedUIElementAttribute as CFString, from: app),
                  CFEqual(field, current),
                  AXUIElementSetMessagingTimeout(current, 0.01) == .success,
                  let currentWindow = self.elementAttribute(kAXWindowAttribute as CFString, from: current),
                  CFEqual(currentWindow, window) else { return false }
            return NSWorkspace.shared.frontmostApplication?.processIdentifier == pid
        }, readRange: {
            Self.cursorRange(in: field)
        })
    }

    static func cursorRange(in field: AXUIElement) -> NSRange? {
        guard AXIsProcessTrusted(), AXUIElementSetMessagingTimeout(field, 0.01) == .success else { return nil }
        var raw: CFTypeRef?
        guard AXUIElementCopyAttributeValue(field, kAXSelectedTextRangeAttribute as CFString, &raw) == .success,
              let raw, CFGetTypeID(raw) == AXValueGetTypeID() else { return nil }
        let value = unsafeDowncast(raw, to: AXValue.self)
        var range = CFRange()
        guard AXValueGetType(value) == .cfRange, AXValueGetValue(value, .cfRange, &range),
              range.location >= 0, range.length >= 0 else { return nil }
        return NSRange(location: range.location, length: range.length)
    }

    func assessFocusedElement(
        for capture: ApplicationTargetCapture
    ) -> DictationTargetCapabilityAssessment {
        guard AXIsProcessTrusted() else {
            return .unknown(.accessibilityUnavailable)
        }

        let application = AXUIElementCreateApplication(capture.process.processIdentifier)
        var owner: pid_t = 0
        guard let focusedElement = elementAttribute(kAXFocusedUIElementAttribute as CFString, from: application),
              AXUIElementGetPid(focusedElement, &owner) == .success,
              owner == capture.process.processIdentifier else {
            return .unknown(.focusedElementUnavailable)
        }
        let role = stringAttribute(kAXRoleAttribute as CFString, from: focusedElement)
        let subrole = stringAttribute(kAXSubroleAttribute as CFString, from: focusedElement)
        let editableAncestor = elementAttribute(
            "AXEditableAncestor" as CFString,
            from: focusedElement
        )
        let secureAncestor = editableAncestor.map {
            stringAttribute(kAXRoleAttribute as CFString, from: $0) == "AXSecureTextField"
                || stringAttribute(kAXSubroleAttribute as CFString, from: $0) == "AXSecureTextField"
        } ?? false
        return DictationTargetCapabilityPolicy.assess(
            FocusedTextElementCapability(
                role: role,
                selectedTextIsSettable: isSettable(
                    kAXSelectedTextAttribute as CFString,
                    on: focusedElement
                ),
                editableAncestorIsEditable: editableAncestor.flatMap {
                    stringAttribute(kAXRoleAttribute as CFString, from: $0)
                }.map { $0 != "AXSecureTextField" } ?? false,
                hasTextCursorHint: role == "AXButton" && hasTextCursorHint(focusedElement),
                subrole: subrole,
                hasSecureEditableAncestor: secureAncestor
            ),
            bundleIdentifier: capture.process.bundleIdentifier
        )
    }

    private func hasTextCursorHint(_ element: AXUIElement) -> Bool {
        // Read only non-content accessibility metadata. Do not inspect editor
        // values, selected text, surrounding content, or an app-specific label.
        var value: CFTypeRef?
        guard AXUIElementCopyAttributeValue(
            element, "AXDOMClassList" as CFString, &value
        ) == .success, let classes = value as? [String] else { return false }
        return classes.contains("cursor-text")
    }

    private func isSettable(_ attribute: CFString, on element: AXUIElement) -> Bool {
        var settable = DarwinBoolean(false)
        return AXUIElementIsAttributeSettable(
            element,
            attribute,
            &settable
        ) == .success && settable.boolValue
    }

    private func stringAttribute(
        _ attribute: CFString,
        from element: AXUIElement
    ) -> String? {
        var value: CFTypeRef?
        guard AXUIElementCopyAttributeValue(
            element,
            attribute,
            &value
        ) == .success else {
            return nil
        }
        return value as? String
    }

    private func elementAttribute(
        _ attribute: CFString,
        from element: AXUIElement
    ) -> AXUIElement? {
        var value: CFTypeRef?
        guard AXUIElementCopyAttributeValue(
            element,
            attribute,
            &value
        ) == .success,
        let value,
        CFGetTypeID(value) == AXUIElementGetTypeID() else {
            return nil
        }
        return unsafeBitCast(value, to: AXUIElement.self)
    }
}

enum GuardedTextInsertionError: Error, Equatable, Sendable {
    case uncertainPartialInsertion
    // The prior events may still be queued. No event for the suffix was attempted.
    case stoppedBetweenBatches(postedUTF16: Int)
}

protocol UnicodeScalarEventPosting {
    func post(_ scalar: Unicode.Scalar) throws
}

struct SystemUnicodeScalarEventPoster: UnicodeScalarEventPosting {
    private let source: CGEventSource

    init() throws {
        guard let source = CGEventSource(stateID: .hidSystemState) else {
            throw CadenceError.eventSourceUnavailable
        }
        self.source = source
    }

    func events(for scalar: Unicode.Scalar) throws -> [CGEvent] {
        guard let keyDown = CGEvent(keyboardEventSource: source, virtualKey: 0, keyDown: true),
              let keyUp = CGEvent(keyboardEventSource: source, virtualKey: 0, keyDown: false) else {
            throw CadenceError.eventSourceUnavailable
        }
        // A non-BMP scalar is a UTF-16 surrogate pair. Sending the halves as
        // separate key events lets editors observe invalid intermediate text.
        // A held shortcut modifier must not turn a Unicode event into a
        // keyboard command in the destination.
        keyDown.flags = []
        keyUp.flags = []
        let units = Array(String(scalar).utf16)
        units.withUnsafeBufferPointer { buffer in
            keyDown.keyboardSetUnicodeString(stringLength: buffer.count, unicodeString: buffer.baseAddress!)
            keyUp.keyboardSetUnicodeString(stringLength: buffer.count, unicodeString: buffer.baseAddress!)
        }
        return [keyDown, keyUp]
    }

    func post(_ scalar: Unicode.Scalar) throws {
        try autoreleasepool {
            for event in try events(for: scalar) {
                event.post(tap: .cghidEventTap)
            }
        }
    }
}

final class TextInsertionService: TextInsertionServing {
    private var hasLastInsertion = false
    private let isAccessibilityTrusted: () -> Bool
    private let unicodePosterFactory: () throws -> any UnicodeScalarEventPosting

    init(
        isAccessibilityTrusted: @escaping () -> Bool = { AXIsProcessTrusted() },
        unicodePosterFactory: @escaping () throws -> any UnicodeScalarEventPosting = {
            try SystemUnicodeScalarEventPoster()
        }
    ) {
        self.isAccessibilityTrusted = isAccessibilityTrusted
        self.unicodePosterFactory = unicodePosterFactory
    }

    func insert(_ text: String) async throws {
        try await insert(text, checkingContinuation: { _ in })
    }

    @MainActor
    func insert(_ text: String, checkingContinuation: @MainActor (_ postedUTF16Count: Int) async throws -> Void) async throws {
        try Task.checkCancellation()
        guard isAccessibilityTrusted() else { throw CadenceError.accessibilityPermissionMissing }
        let poster = try unicodePosterFactory()
        hasLastInsertion = false
        var posted = 0
        var postedUTF16Count = 0
        var previousWasLineBreak = false
        var checkpoint: Int?
        do {
            let batchLimit = 16
            var batchCount = 0
            for character in text {
                // Stop before a character that would straddle the next focus
                // check. A failed check can then leave a copyable suffix.
                // Keep the hard bound even for arbitrarily long combining
                // sequences, and still check between CR and LF.
                let scalars = character.unicodeScalars
                var startNewBatch = batchCount > 0 && scalars.count > batchLimit - batchCount
                for scalar in scalars {
                    if startNewBatch || batchCount == batchLimit || previousWasLineBreak {
                        await Task.yield()
                        try Task.checkCancellation()
                        guard isAccessibilityTrusted() else { throw CadenceError.accessibilityPermissionMissing }
                        checkpoint = postedUTF16Count
                        try await checkingContinuation(postedUTF16Count)
                        try Task.checkCancellation()
                        guard isAccessibilityTrusted() else { throw CadenceError.accessibilityPermissionMissing }
                        checkpoint = nil
                        batchCount = 0
                        startNewBatch = false
                    }
                    try Task.checkCancellation()
                    try poster.post(scalar)
                    posted += 1
                    batchCount += 1
                    postedUTF16Count += scalar.utf16.count
                    previousWasLineBreak = scalar == "\n" || scalar == "\r"
                }
            }
        } catch {
            if let checkpoint { throw GuardedTextInsertionError.stoppedBetweenBatches(postedUTF16: checkpoint) }
            guard posted == 0 else { throw GuardedTextInsertionError.uncertainPartialInsertion }
            throw error
        }
        hasLastInsertion = !text.isEmpty
    }

    func deleteLastInsertion() async throws {
        guard hasLastInsertion else { return }
        try postModifiedKeystroke(keyCode: 6, modifiers: .maskCommand)
        hasLastInsertion = false
    }

    @MainActor
    func pressReturn() async throws {
        try Task.checkCancellation()
        guard isAccessibilityTrusted() else {
            throw CadenceError.accessibilityPermissionMissing
        }
        try postModifiedKeystroke(keyCode: 36, modifiers: [])
    }

    private func postModifiedKeystroke(keyCode: CGKeyCode, modifiers: CGEventFlags) throws {
        guard let source = CGEventSource(stateID: .hidSystemState),
              let keyDown = CGEvent(keyboardEventSource: source, virtualKey: keyCode, keyDown: true),
              let keyUp = CGEvent(keyboardEventSource: source, virtualKey: keyCode, keyDown: false) else {
            throw CadenceError.eventSourceUnavailable
        }

        keyDown.flags = modifiers
        keyUp.flags = modifiers
        keyDown.post(tap: .cghidEventTap)
        keyUp.post(tap: .cghidEventTap)
    }
}
