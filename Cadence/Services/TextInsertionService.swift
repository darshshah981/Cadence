import AppKit
import ApplicationServices
import Foundation

enum UnicodeDeliveryMode: Equatable, Sendable {
    case individualScalars
    case boundedText
    case pinnedTextEdit
}

protocol TextInsertionServing: AnyObject {
    func insert(_ text: String) async throws
    @MainActor func insert(_ text: String, checkingContinuation: @MainActor (_ postedUTF16Count: Int) async throws -> Void) async throws
    @MainActor func insert(_ text: String, mode: UnicodeDeliveryMode,
                           checkingContinuation: @MainActor (_ postedUTF16Count: Int) async throws -> Void) async throws
    @MainActor func insert(_ text: String, into capture: ApplicationTargetCapture, mode: UnicodeDeliveryMode,
                           checkingContinuation: @MainActor (_ postedUTF16Count: Int) async throws -> Void) async throws
    @MainActor func pressReturn(into capture: ApplicationTargetCapture, whileCurrent: @MainActor () -> Bool) async throws
}

extension TextInsertionServing {
    @MainActor
    func insert(_ text: String, into capture: ApplicationTargetCapture, mode: UnicodeDeliveryMode,
                checkingContinuation: @MainActor (_ postedUTF16Count: Int) async throws -> Void) async throws {
        try await insert(text, mode: mode, checkingContinuation: checkingContinuation)
    }

    @MainActor
    func insert(_ text: String, mode: UnicodeDeliveryMode,
                checkingContinuation: @MainActor (_ postedUTF16Count: Int) async throws -> Void) async throws {
        try await insert(text, checkingContinuation: checkingContinuation)
    }

    // Single-effect adapters have no continuation. Streaming adapters must
    // recheck the target after yielding and before posting any more text.
    @MainActor
    func insert(_ text: String, checkingContinuation: @MainActor (_ postedUTF16Count: Int) async throws -> Void) async throws {
        try await insert(text)
    }
}

/// Ephemeral AX identity and range metadata. Never reads editor values or selection text.
enum DictationFieldInspection {
    case secure, verificationFailed
    case unavailable
    case pinned(isCurrent: @MainActor () -> Bool, readRange: @MainActor () throws -> NSRange?)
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

/// The original range is immutable. Only preflight distinguishes a temporary
/// gap from a rejected read. After any write, both fail the progress check.
@MainActor
struct DictationSelectionPin {
    let original: NSRange
    private let read: @MainActor () throws -> NSRange?

    private func readRange() -> NSRange? { try? read() }

    private static func isValid(_ range: NSRange) -> Bool {
        range.location >= 0 && range.location != NSNotFound && range.length >= 0
            && range.length <= Int.max - range.location
    }

    init?(readRange: @escaping @MainActor () -> NSRange?) {
        guard let range = readRange() else { return nil }
        self.init(original: range, readRange: readRange)
    }

    private init?(original range: NSRange, readRange: @escaping @MainActor () throws -> NSRange?) {
        guard Self.isValid(range) else { return nil }
        self.original = range
        self.read = readRange
    }

    /// An editor can omit a range. A malformed or ambiguous selection must
    /// never be treated as permission to fall back to unobserved typing.
    static func capture(_ read: @escaping @MainActor () throws -> NSRange?) throws -> Self? {
        guard let range = try read() else { return nil }
        guard let pin = Self(original: range, readRange: read) else {
            throw CadenceError.fieldVerificationFailed
        }
        return pin
    }

    var isUnchanged: Bool { readRange() == original }

    enum StartingPosition {
        case unchanged, differentCaret, differentSelection
        case unreadable(DictationCursorReadError)
    }

    /// Report the observation without throwing past the caller's field and
    /// cancellation checks. An unreadable cursor never authorizes a post.
    func startingPosition() -> StartingPosition {
        let range: NSRange?
        do { range = try read() }
        catch let error as DictationCursorReadError { return .unreadable(error) }
        catch { return .unreadable(.invalid) }
        guard let current = range else { return .unreadable(.unavailable) }
        guard Self.isValid(current) else { return .unreadable(.invalid) }
        if current == original { return .unchanged }
        return original.length == 0 && current.length == 0 ? .differentCaret : .differentSelection
    }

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

/// Fixed, content-free categories for the pre-delivery decision and local log.
enum DictationCursorReadError: String, Error {
    case timedOut, unavailable, invalid
}

/// Used only when the shortcut had no readable range. A later empty
/// position can constrain ordinary typing but cannot authorize a replacement,
/// an automatic Return, a destination change or larger keyboard events.
@MainActor
struct DictationCaretRecovery {
    private let readRange: @MainActor () throws -> NSRange?
    private var firstObservation: Result<DictationSelectionPin?, Error>?
    private var requiresRange: Bool

    init(readRange: @escaping @MainActor () throws -> NSRange?, requiresRange: Bool = false) {
        self.readRange = readRange
        self.requiresRange = requiresRange
    }

    mutating func observeWhenListening() {
        guard firstObservation == nil else { return }
        do { firstObservation = .success(try DictationSelectionPin.capture(readRange)) }
        catch DictationCursorReadError.timedOut { requiresRange = true }
        catch { firstObservation = .failure(error) }
    }

    var matchesAfterAppSwitch: Bool {
        guard case .success(let pin?) = firstObservation else { return false }
        return pin.original.length == 0 && pin.isUnchanged
    }

    func pinForTyping() throws -> DictationSelectionPin? {
        let pin: DictationSelectionPin?
        do { pin = try firstObservation?.get() ?? DictationSelectionPin.capture(readRange) }
        catch let error as DictationCursorReadError { throw error }
        catch { throw DictationCursorReadError.invalid }
        guard let pin else {
            guard !requiresRange else { throw DictationCursorReadError.unavailable }
            return nil
        }
        guard pin.original.length == 0 else { throw CadenceError.selectionMoved }
        return pin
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
        switch assessFocusedElement(for: capture).reason {
        case .secureTextRole: return .secure
        case .fieldVerificationFailed, .accessibilityUnavailable: return .verificationFailed
        default: return .unavailable
        }
    }
}

enum DictationTargetCapabilityReason: String, Equatable, Sendable {
    case accessibilityUnavailable
    case focusedElementUnavailable
    case fieldVerificationFailed
    case roleUnavailable
    case selectedTextSettable
    case nativeTextArea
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
        if initial == .editable(.nativeTextArea) { return self == initial }
        guard reason != .accessibilityUnavailable, reason != .fieldVerificationFailed, !isDefinitelyNotEditable else { return false }
        if case .unknown = self { return self == initial }
        return initial.unicodeDeliveryMode != .boundedText || unicodeDeliveryMode == .boundedText
    }

    // Custom controls can implement only a single-scalar keydown handler.
    // A cursor hint or editable ancestor does not establish text input support.
    var unicodeDeliveryMode: UnicodeDeliveryMode {
        switch self {
        case .editable(.standardTextRole), .editable(.selectedTextSettable), .editable(.nativeTextArea): return .boundedText
        default: return .individualScalars
        }
    }

    func dictationMode(for capture: ApplicationTargetCapture, selection: NSRange?) -> UnicodeDeliveryMode {
        guard self == .editable(.nativeTextArea), selection?.length == 0,
              VerifiedTextDestination.isSystemTextEditDictation(capture) else { return unicodeDeliveryMode }
        return .pinnedTextEdit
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
    private static let fieldReadTimeout: Float = 0.025
    // A native editor can spend a frame or more processing a Unicode event.
    // Bound each pinned read by the existing cursor acknowledgement window.
    // A missing answer still stops the write. Never replay a posted batch.
    private static let pinnedReadTimeout: Float = 0.080
    private struct FieldMetadata {
        let app: AXUIElement
        let field: AXUIElement
        let role: String?
        let subrole: String?
        let ancestorRole: String?
        let secure: Bool
    }

    private enum InspectionError: Error { case unavailable }

    // An optional attribute may be absent in a custom editor. A timeout,
    // malformed value or owner change is a failed check, even if another
    // attribute would otherwise classify the field as editable.
    private func metadata(_ name: CFString, on element: AXUIElement) throws -> CFTypeRef? {
        var value: CFTypeRef?
        switch AXUIElementCopyAttributeValue(element, name, &value) {
        case .attributeUnsupported, .noValue, .notImplemented: return nil
        case .success:
            guard let value else { throw InspectionError.unavailable }
            return value
        default: throw InspectionError.unavailable
        }
    }

    // AX reports a per-position error or CFNull for an unsupported optional
    // attribute. A transport failure must never look like an absent secure role.
    static func unpackMetadata(_ raw: CFArray?, expectedCount: Int) throws -> [CFTypeRef?] {
        guard let raw, expectedCount > 0, CFArrayGetCount(raw) == expectedCount else {
            throw InspectionError.unavailable
        }
        return try (raw as NSArray).map { item -> CFTypeRef? in
            let value = item as CFTypeRef
            if CFGetTypeID(value) == CFNullGetTypeID() { return nil }
            guard CFGetTypeID(value) == AXValueGetTypeID() else { return value }
            let encoded = unsafeDowncast(value, to: AXValue.self)
            var error = AXError.failure
            guard AXValueGetType(encoded) == .axError, AXValueGetValue(encoded, .axError, &error)
            else { throw InspectionError.unavailable }
            switch error {
            case .attributeUnsupported, .noValue, .notImplemented: return nil
            default: throw InspectionError.unavailable
            }
        }
    }

    private func metadata(_ names: [CFString], on element: AXUIElement) throws -> [CFTypeRef?] {
        var values: CFArray?
        switch AXUIElementCopyMultipleAttributeValues(element, names as CFArray, [], &values) {
        case .success:
            return try Self.unpackMetadata(values, expectedCount: names.count)
        case .notImplemented, .attributeUnsupported:
            // Preserve the single-attribute path in editors without bulk reads.
            return try names.map { try metadata($0, on: element) }
        default:
            throw InspectionError.unavailable
        }
    }

    private func verifiedField(for capture: ApplicationTargetCapture) throws -> FieldMetadata? {
        guard AXIsProcessTrusted() else { throw InspectionError.unavailable }
        let pid = capture.process.processIdentifier
        let app = AXUIElementCreateApplication(pid)
        guard AXUIElementSetMessagingTimeout(app, Self.fieldReadTimeout) == .success else { throw InspectionError.unavailable }
        func element(_ raw: CFTypeRef?) throws -> AXUIElement? {
            guard let raw else { return nil }
            guard CFGetTypeID(raw) == AXUIElementGetTypeID() else { throw InspectionError.unavailable }
            let item = unsafeDowncast(raw, to: AXUIElement.self)
            var owner: pid_t = 0
            guard AXUIElementGetPid(item, &owner) == .success, owner == pid,
                  AXUIElementSetMessagingTimeout(item, Self.fieldReadTimeout) == .success else { throw InspectionError.unavailable }
            return item
        }
        func label(_ raw: CFTypeRef?) throws -> String? {
            guard let raw else { return nil }
            guard let string = raw as? String else { throw InspectionError.unavailable }
            return string
        }
        guard let field = try element(metadata(kAXFocusedUIElementAttribute as CFString, on: app)) else { return nil }
        // One metadata request for this element on every check. Never cache a
        // role or read text, selection or an editor label as part of this batch.
        let roles = [kAXRoleAttribute as CFString, kAXSubroleAttribute as CFString]
        let values = try metadata(roles + ["AXEditableAncestor" as CFString], on: field)
        let role = try label(values[0])
        let subrole = try label(values[1])
        var secure = role == "AXSecureTextField" || subrole == "AXSecureTextField"
        var ancestorRole: String? = nil
        if !secure, let ancestor = try element(values[2]) {
            let ancestorValues = try metadata(roles, on: ancestor)
            ancestorRole = try label(ancestorValues[0])
            let ancestorSubrole = try label(ancestorValues[1])
            secure = ancestorRole == "AXSecureTextField" || ancestorSubrole == "AXSecureTextField"
        }
        return FieldMetadata(app: app, field: field, role: role, subrole: subrole,
                             ancestorRole: ancestorRole, secure: secure)
    }

    func inspectField(for capture: ApplicationTargetCapture) -> DictationFieldInspection {
        let observed: FieldMetadata?
        do { observed = try verifiedField(for: capture) }
        catch { return .verificationFailed }
        guard let observed else { return .unavailable }
        guard !observed.secure else { return .secure }
        let field = observed.field
        let app = observed.app
        let pid = capture.process.processIdentifier
        let window: AXUIElement
        do {
            guard let raw = try metadata(kAXWindowAttribute as CFString, on: field) else { return .unavailable }
            guard CFGetTypeID(raw) == AXUIElementGetTypeID() else { return .verificationFailed }
            window = unsafeDowncast(raw, to: AXUIElement.self)
            var owner: pid_t = 0
            guard AXUIElementGetPid(window, &owner) == .success, owner == pid else { return .verificationFailed }
        } catch { return .verificationFailed }
        return .pinned(isCurrent: { [weak self] in
            guard let self, AXIsProcessTrusted(),
                  AXUIElementSetMessagingTimeout(app, Self.pinnedReadTimeout) == .success,
                  let current = self.elementAttribute(kAXFocusedUIElementAttribute as CFString, from: app),
                  CFEqual(field, current),
                  AXUIElementSetMessagingTimeout(current, Self.pinnedReadTimeout) == .success,
                  let currentWindow = self.elementAttribute(kAXWindowAttribute as CFString, from: current),
                  CFEqual(currentWindow, window) else { return false }
            return NSWorkspace.shared.frontmostApplication?.processIdentifier == pid
        }, readRange: {
            try Self.dictationCursorRange(in: field)
        })
    }

    private static func dictationCursorRange(in field: AXUIElement) throws -> NSRange? {
        guard AXIsProcessTrusted(), AXUIElementSetMessagingTimeout(field, Self.pinnedReadTimeout) == .success
        else { throw CadenceError.fieldVerificationFailed }
        return try selectionRange { name in
            var raw: CFTypeRef?
            let status = AXUIElementCopyAttributeValue(field, name, &raw)
            return (status, raw)
        }
    }

    /// Try the plural attribute only when the editor omits the ordinary range.
    /// Never choose one of several carets or mask an AX transport failure.
    static func selectionRange(read: (CFString) -> (AXError, CFTypeRef?)) throws -> NSRange? {
        func value(_ name: CFString) throws -> CFTypeRef? {
            let (status, raw) = read(name)
            switch status {
            case .cannotComplete: throw DictationCursorReadError.timedOut
            case .noValue, .attributeUnsupported, .notImplemented: return nil
            case .success:
                guard let raw else { throw CadenceError.fieldVerificationFailed }
                return raw
            default: throw CadenceError.fieldVerificationFailed
            }
        }
        let candidate: CFTypeRef
        if let primary = try value(kAXSelectedTextRangeAttribute as CFString) {
            candidate = primary
        } else {
            guard let raw = try value(kAXSelectedTextRangesAttribute as CFString) else { return nil }
            guard let ranges = raw as? NSArray else { throw CadenceError.fieldVerificationFailed }
            guard ranges.count > 0 else { return nil }
            guard ranges.count == 1 else { throw CadenceError.fieldVerificationFailed }
            candidate = ranges[0] as CFTypeRef
        }
        guard let range = decodedRange(candidate) else { throw CadenceError.fieldVerificationFailed }
        return range
    }

    static func cursorRange(in field: AXUIElement) -> NSRange? {
        guard AXIsProcessTrusted(), AXUIElementSetMessagingTimeout(field, Self.pinnedReadTimeout) == .success else { return nil }
        var raw: CFTypeRef?
        guard AXUIElementCopyAttributeValue(field, kAXSelectedTextRangeAttribute as CFString, &raw) == .success,
              let raw else { return nil }
        return decodedRange(raw)
    }

    private static func decodedRange(_ raw: CFTypeRef) -> NSRange? {
        guard CFGetTypeID(raw) == AXValueGetTypeID() else { return nil }
        let value = unsafeDowncast(raw, to: AXValue.self)
        var range = CFRange()
        guard AXValueGetType(value) == .cfRange, AXValueGetValue(value, .cfRange, &range),
              range.location >= 0, range.location != NSNotFound, range.length >= 0,
              range.length <= Int.max - range.location else { return nil }
        return NSRange(location: range.location, length: range.length)
    }

    func assessFocusedElement(
        for capture: ApplicationTargetCapture
    ) -> DictationTargetCapabilityAssessment {
        guard AXIsProcessTrusted() else {
            return .unknown(.accessibilityUnavailable)
        }

        let observed: FieldMetadata?
        do { observed = try verifiedField(for: capture) }
        catch { return .unknown(.fieldVerificationFailed) }
        guard let observed else { return .unknown(.focusedElementUnavailable) }
        guard !observed.secure else { return .notEditable(.secureTextRole) }
        let focusedElement = observed.field
        let role = observed.role
        // A find box, title field or custom control in the same process is
        // not the document editor. Never promote it based on the bundle alone.
        if role == kAXTextAreaRole as String, VerifiedTextDestination.isSystemTextEditDictation(capture) {
            return .editable(.nativeTextArea)
        }
        return DictationTargetCapabilityPolicy.assess(
            FocusedTextElementCapability(
                role: role,
                selectedTextIsSettable: isSettable(
                    kAXSelectedTextAttribute as CFString,
                    on: focusedElement
                ),
                editableAncestorIsEditable: observed.ancestorRole != nil,
                hasTextCursorHint: role == "AXButton" && hasTextCursorHint(focusedElement),
                subrole: observed.subrole,
                hasSecureEditableAncestor: false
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

/// Send a bounded text fragment as one Unicode event pair. Sending two
/// spaces as separate keystrokes can invoke an editor's period shortcut.
protocol UnicodeTextEventPosting: UnicodeScalarEventPosting {
    func postText(_ text: String) throws
}

struct SystemUnicodeScalarEventPoster: UnicodeTextEventPosting {
    private let source: CGEventSource
    private let postEvent: (CGEvent) throws -> Void

    init(postEvent: @escaping (CGEvent) throws -> Void = { $0.post(tap: .cghidEventTap) }) throws {
        self.postEvent = postEvent
        guard let source = CGEventSource(stateID: .hidSystemState) else {
            throw CadenceError.eventSourceUnavailable
        }
        self.source = source
    }

    func events(for scalar: Unicode.Scalar) throws -> [CGEvent] {
        try events(forText: String(scalar))
    }

    private func events(forText text: String) throws -> [CGEvent] {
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
        let units = Array(text.utf16)
        units.withUnsafeBufferPointer { buffer in
            keyDown.keyboardSetUnicodeString(stringLength: buffer.count, unicodeString: buffer.baseAddress!)
            keyUp.keyboardSetUnicodeString(stringLength: buffer.count, unicodeString: buffer.baseAddress!)
        }
        // Check the encoding before either half of a larger pair escapes.
        // An editor's final caret alone cannot establish byte fidelity.
        if units.count > 16 {
            var retrieved = [UniChar](repeating: 0, count: units.count)
            for event in [keyDown, keyUp] {
                var length = 0
                event.keyboardGetUnicodeString(maxStringLength: units.count, actualStringLength: &length,
                                               unicodeString: &retrieved)
                guard length == units.count, retrieved == units else { throw CadenceError.eventSourceUnavailable }
            }
        }
        return [keyDown, keyUp]
    }

    func post(_ scalar: Unicode.Scalar) throws {
        try postText(String(scalar))
    }

    func postText(_ text: String) throws {
        try autoreleasepool {
            let pair = try events(forText: text)
            try postEvent(pair[0])
            // Key-down alone can commit the text. A denied key-up on the
            // very first fragment must never look like a preflight refusal.
            do { try postEvent(pair[1]) }
            catch { throw GuardedTextInsertionError.uncertainPartialInsertion }
        }
    }
}

/// The active editor has already been verified by the coordinator. Address
/// events to that same process, so a focus handoff during posting cannot
/// redirect an in-flight fragment to an unrelated app. Limit this transport
/// to standard inputs whose real receivers we exercise in the delivery study.
struct VerifiedTextDestination {
    let process: ApplicationProcessIdentity

    static func isSystemTextEditDictation(_ capture: ApplicationTargetCapture) -> Bool {
        let process = capture.process
        return capture.source == .dictation && process.launchDate != nil && process.processIdentifier > 0
            && process.bundleIdentifier == ComposeTextEditApplicationIdentity.bundleIdentifier
            && process.bundleURL == ComposeTextEditApplicationIdentity.bundleURL
    }

    static func supports(_ bundle: String, mode: UnicodeDeliveryMode) -> Bool {
        if mode == .pinnedTextEdit { return bundle == ComposeTextEditApplicationIdentity.bundleIdentifier }
        guard mode == .boundedText else { return false }
        switch bundle {
        case "com.apple.TextEdit", "com.google.Chrome", "com.google.Chrome.beta": return true
        default: return false
        }
    }

    func matches(_ current: RuntimeApplicationProcessSnapshot?, frontmost: pid_t?) -> Bool {
        guard let current, let launch = process.launchDate, process.processIdentifier > 0,
              frontmost == process.processIdentifier,
              current.processIdentifier == process.processIdentifier,
              current.bundleIdentifier == process.bundleIdentifier,
              current.launchDate == launch, let url = current.bundleURL else { return false }
        return url.standardizedFileURL.resolvingSymlinksInPath() == process.bundleURL
    }

    @MainActor
    func makeEventPoster() -> @MainActor (CGEvent) throws -> Void {
        let source = WorkspaceRuntimeApplicationProcessSource()
        let pid = process.processIdentifier
        return { event in
            try Task.checkCancellation()
            guard AXIsProcessTrusted(),
                  matches(source.process(processIdentifier: pid),
                          frontmost: NSWorkspace.shared.frontmostApplication?.processIdentifier)
            else { throw ApplicationTargetAuthorityError.targetChanged }
            event.postToPid(pid)
        }
    }

    @MainActor
    func makePoster() throws -> SystemUnicodeScalarEventPoster {
        let post = makeEventPoster()
        return try SystemUnicodeScalarEventPoster { event in
            try MainActor.assumeIsolated { try post(event) }
        }
    }
}

final class TextInsertionService: TextInsertionServing {
    private let isAccessibilityTrusted: () -> Bool
    private let unicodePosterFactory: @MainActor (VerifiedTextDestination?) throws -> any UnicodeScalarEventPosting
    private let injectedPostEvent: ((CGEvent) throws -> Void)?

    init(
        isAccessibilityTrusted: @escaping () -> Bool = { AXIsProcessTrusted() },
        postEvent: ((CGEvent) throws -> Void)? = nil,
        unicodePosterFactory: (() throws -> any UnicodeScalarEventPosting)? = nil
    ) {
        self.isAccessibilityTrusted = isAccessibilityTrusted
        self.injectedPostEvent = postEvent
        self.unicodePosterFactory = { destination in
            // Injected transports own every event, including their failures.
            if let unicodePosterFactory { return try unicodePosterFactory() }
            if let postEvent { return try SystemUnicodeScalarEventPoster(postEvent: postEvent) }
            if let destination { return try destination.makePoster() }
            return try SystemUnicodeScalarEventPoster()
        }
    }

    func insert(_ text: String) async throws {
        try await insert(text, checkingContinuation: { _ in })
    }

    @MainActor
    func insert(_ text: String, checkingContinuation: @MainActor (_ postedUTF16Count: Int) async throws -> Void) async throws {
        try await insert(text, mode: .individualScalars, checkingContinuation: checkingContinuation)
    }

    @MainActor
    func insert(_ text: String, mode: UnicodeDeliveryMode,
                checkingContinuation: @MainActor (_ postedUTF16Count: Int) async throws -> Void) async throws {
        try await deliver(text, mode: mode, destination: nil, checkingContinuation: checkingContinuation)
    }

    @MainActor
    func insert(_ text: String, into capture: ApplicationTargetCapture, mode: UnicodeDeliveryMode,
                checkingContinuation: @MainActor (_ postedUTF16Count: Int) async throws -> Void) async throws {
        guard mode != .pinnedTextEdit || VerifiedTextDestination.isSystemTextEditDictation(capture)
        else { throw ApplicationTargetAuthorityError.targetChanged }
        let process = capture.process
        let destination = VerifiedTextDestination.supports(process.bundleIdentifier, mode: mode)
            ? VerifiedTextDestination(process: process) : nil
        try await deliver(text, mode: mode, destination: destination, checkingContinuation: checkingContinuation)
    }

    @MainActor
    private func deliver(_ text: String, mode: UnicodeDeliveryMode, destination: VerifiedTextDestination?,
                         checkingContinuation: @MainActor (_ postedUTF16Count: Int) async throws -> Void) async throws {
        try Task.checkCancellation()
        guard isAccessibilityTrusted() else { throw CadenceError.accessibilityPermissionMissing }
        guard mode != .pinnedTextEdit || destination != nil else { throw ApplicationTargetAuthorityError.targetChanged }
        let poster = try unicodePosterFactory(destination)
        let textPoster = mode == .individualScalars ? nil : poster as? any UnicodeTextEventPosting
        var postedUTF16Count = 0
        var checkpoint: Int?
        var pending = ""
        var batchCount = 0
        // On a growing TextEdit line the editor wait accumulates per event.
        // Only an empty, pinned dictation caret in the system app qualifies for
        // larger events. Check the cursor and owner after every fragment.
        let batchLimit = mode == .pinnedTextEdit && textPoster != nil ? 64 : 16
        var previousWasLineBreak = false

        func flushText() throws {
            guard let textPoster, !pending.isEmpty else { return }
            try Task.checkCancellation()
            // A throwing poster may have emitted an event. Only a boundary
            // before its first call is evidence that a suffix was untouched.
            checkpoint = nil
            try textPoster.postText(pending)
            postedUTF16Count += pending.utf16.count
            pending.removeAll(keepingCapacity: true)
        }

        func changeBatch() async throws {
            try flushText()
            checkpoint = postedUTF16Count
            await Task.yield()
            try Task.checkCancellation()
            guard isAccessibilityTrusted() else { throw CadenceError.accessibilityPermissionMissing }
            try await checkingContinuation(postedUTF16Count)
            try Task.checkCancellation()
            guard isAccessibilityTrusted() else { throw CadenceError.accessibilityPermissionMissing }
            batchCount = 0
            previousWasLineBreak = false
        }

        do {
            for character in text {
                // Bound real event payloads in UTF-16. Scalar-only adapters
                // keep their original per-scalar cancellation and checkpoints.
                let width = textPoster == nil ? character.unicodeScalars.count : String(character).utf16.count
                if batchCount > 0 && (previousWasLineBreak || width > batchLimit - batchCount) {
                    try await changeBatch()
                }
                if textPoster != nil, width <= batchLimit, !character.isNewline {
                    pending.append(character)
                    batchCount += width
                    continue
                }
                // Preserve a checkpoint between CR and LF. Very long
                // graphemes can exceed the event limit, but a surrogate pair
                // can never be split into separate events.
                for scalar in character.unicodeScalars {
                    let units = textPoster == nil ? 1 : scalar.utf16.count
                    if previousWasLineBreak || units > batchLimit - batchCount {
                        try await changeBatch()
                    }
                    try Task.checkCancellation()
                    if textPoster != nil {
                        pending.unicodeScalars.append(scalar)
                    } else {
                        checkpoint = nil
                        try poster.post(scalar)
                        postedUTF16Count += scalar.utf16.count
                    }
                    batchCount += units
                    previousWasLineBreak = scalar == "\n" || scalar == "\r"
                }
            }
            try flushText()
        } catch {
            if let checkpoint { throw GuardedTextInsertionError.stoppedBetweenBatches(postedUTF16: checkpoint) }
            guard postedUTF16Count == 0 else { throw GuardedTextInsertionError.uncertainPartialInsertion }
            throw error
        }
    }

    @MainActor
    func pressReturn(into capture: ApplicationTargetCapture, whileCurrent: @MainActor () -> Bool) async throws {
        try Task.checkCancellation()
        guard isAccessibilityTrusted() else {
            throw CadenceError.accessibilityPermissionMissing
        }
        let keyCode: CGKeyCode = 36
        guard let source = CGEventSource(stateID: .hidSystemState),
              let keyDown = CGEvent(keyboardEventSource: source, virtualKey: keyCode, keyDown: true),
              let keyUp = CGEvent(keyboardEventSource: source, virtualKey: keyCode, keyDown: false) else {
            throw CadenceError.eventSourceUnavailable
        }

        keyDown.flags = []
        keyUp.flags = []
        // A spoken command may submit a draft. Never send it to whichever
        // process happens to be frontmost when the event queue drains.
        let destination = VerifiedTextDestination(process: capture.process)
        let post: @MainActor (CGEvent) throws -> Void
        if let injectedPostEvent { post = injectedPostEvent } else { post = destination.makeEventPoster() }
        guard whileCurrent(), !Task.isCancelled else { throw CadenceError.returnSkipped }
        do { try post(keyDown) } catch { throw CadenceError.returnSkipped }
        // Return itself can move the caret. Recheck the process, but never
        // replay a key-down when the release is refused.
        do { try post(keyUp) } catch { throw GuardedTextInsertionError.uncertainPartialInsertion }
    }
}
