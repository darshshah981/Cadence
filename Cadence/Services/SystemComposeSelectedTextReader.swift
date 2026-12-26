import AppKit
import ApplicationServices
import Foundation

/// Native-field adapter. Normal capture reads only the authorized selection.
/// A separate user action can preview bounded ranges or the name of a saved
/// file. No path ever requests the full field value, clipboard or window title.
struct SystemComposeSelectedTextReader: ComposeSelectedTextReading {
    // A posted event may never reach the editor. Observe only the selected
    // range on the authorized field. Never read the replacement or document.
    func readSelectedRange(from target: ComposeContentCaptureTarget,
                           budget: ComposeContentCaptureBudget) async throws -> ComposeSelectedTextRange {
        guard budget.isValid else { throw ComposeContentCaptureFailure.invalidBudget }
        guard target.action.eligibility == .eligible, AXIsProcessTrusted() else {
            throw ComposeContentCaptureFailure.unsupportedSurface
        }
        let limiter = AttributeBudget(budget)
        let before = try Self.inspectTarget(target, limiter: limiter)
        let range = try Self.selectedRange(from: before.element, limiter: limiter)
        guard range.isValid else { throw ComposeContentCaptureFailure.invalidSelection }
        let after = try Self.inspectTarget(target, limiter: limiter)
        try before.validateSameField(as: after)
        try limiter.check()
        return range
    }

    func readSelectedText(
        from target: ComposeContentCaptureTarget,
        budget: ComposeContentCaptureBudget
    ) async throws -> ComposeSelectedTextRead {
        let work = Task.detached(priority: .utility) {
            try Self.performRead(from: target, budget: budget)
        }
        return try await withTaskCancellationHandler {
            try await work.value
        } onCancel: {
            work.cancel()
        }
    }

    func readPreview(_ kind: ComposeReviewPreview.Kind, for snapshot: ComposeContextSnapshot,
                     budget: ComposeContentCaptureBudget) async throws -> ComposeReviewPreview? {
        let work = Task.detached(priority: .userInitiated) {
            try Self.performPreview(kind, for: snapshot, budget: budget)
        }
        return try await withTaskCancellationHandler {
            try await work.value
        } onCancel: {
            work.cancel()
        }
    }

    private static func performPreview(_ kind: ComposeReviewPreview.Kind, for snapshot: ComposeContextSnapshot,
                                       budget: ComposeContentCaptureBudget) throws -> ComposeReviewPreview? {
        let target = snapshot.target
        guard budget.isValid, target.action.eligibility == .eligible, AXIsProcessTrusted(),
              target.source.process.bundleIdentifier == ComposeTextEditApplicationIdentity.bundleIdentifier,
              target.source.process.bundleURL == ComposeTextEditApplicationIdentity.bundleURL,
              target.source.recognitionSignature?.role == "AXTextArea",
              snapshot.selectedRange.isValid, snapshot.selectedRange.length > 0,
              snapshot.selectedRange.length == snapshot.selectedText.utf16.count,
              snapshot.selectedText.utf8.count <= budget.maximumUTF8Bytes else { return nil }
        let limiter = AttributeBudget(budget)
        func boundField() throws -> InspectedTarget {
            let field = try inspectTarget(target, limiter: limiter, allowReviewFocus: true)
            guard try selectedRange(from: field.element, limiter: limiter) == snapshot.selectedRange,
                  AXIsProcessTrusted(),
                  let value = try attribute(kAXSelectedTextAttribute as CFString,
                                            from: field.element, limiter: limiter) as? String,
                  value.utf8.elementsEqual(snapshot.selectedText.utf8) else {
                throw ComposeContentCaptureFailure.selectionChanged
            }
            return field
        }
        let field = try boundField()
        let result: ComposeReviewPreview?
        switch kind {
        case .application:
            guard let app = NSRunningApplication(processIdentifier: target.source.process.processIdentifier),
                  app.launchDate == target.source.process.launchDate,
                  let name = app.localizedName, let bundle = app.bundleIdentifier else { return nil }
            result = .application(name: name, bundleID: bundle)
        case .code:
            result = .identifiers(in: snapshot.selectedText)
        case .filename:
            guard let document = try stringAttribute(kAXDocumentAttribute as CFString,
                                                     from: field.window, limiter: limiter) else { return nil }
            result = .filename(localDocument: document)
        case .nearby:
            guard let count = try attribute(kAXNumberOfCharactersAttribute as CFString,
                                            from: field.element, limiter: limiter) as? Int,
                  let ranges = ComposeReviewPreview.adjacentRanges(selection: snapshot.selectedRange,
                                                                  total: count) else { return nil }
            let before = try excerpt(ranges.before, in: field.element, limiter: limiter)
            let after = try excerpt(ranges.after, in: field.element, limiter: limiter)
            result = .nearby(before: before, after: after)
        }
        try field.validateSameField(as: boundField())
        try limiter.check()
        return result
    }

    private static func excerpt(_ range: ComposeSelectedTextRange, in field: AXUIElement,
                                limiter: AttributeBudget) throws -> String {
        guard range.isValid, range.length <= ComposeReviewPreview.contextLimit else {
            throw ComposeContentCaptureFailure.contextTooLarge
        }
        if range.length == 0 { return "" }
        var query = CFRange(location: range.location, length: range.length)
        var value: CFTypeRef?
        let timeout = try limiter.messageTimeoutSeconds()
        guard AXIsProcessTrusted(), let parameter = AXValueCreate(.cfRange, &query),
              AXUIElementSetMessagingTimeout(field, timeout) == .success,
              AXUIElementCopyParameterizedAttributeValue(
                  field, kAXStringForRangeParameterizedAttribute as CFString, parameter, &value
              ) == .success, let text = value as? String, text.utf16.count == range.length else {
            throw ComposeContentCaptureFailure.unsupportedAttribute
        }
        try limiter.check()
        return text
    }

    private static func performRead(
        from target: ComposeContentCaptureTarget,
        budget: ComposeContentCaptureBudget
    ) throws -> ComposeSelectedTextRead {
        guard budget.isValid else { throw ComposeContentCaptureFailure.invalidBudget }
        guard target.action.eligibility == .eligible else {
            throw ComposeContentCaptureFailure.unsupportedSurface
        }
        guard AXIsProcessTrusted() else {
            throw ComposeContentCaptureFailure.policy(.missingPlatformPermission)
        }
        let limiter = AttributeBudget(budget)
        let before = try inspectTarget(target, limiter: limiter)
        let rangeBefore = try selectedRange(from: before.element, limiter: limiter)
        guard rangeBefore.isValid else { throw ComposeContentCaptureFailure.invalidSelection }
        guard rangeBefore.length > 0 else { throw ComposeContentCaptureFailure.noSelection }
        // UTF-8 requires at least as many bytes as UTF-16 code units. Reject an
        // obviously oversized selection before asking AX for its text value.
        guard rangeBefore.length <= budget.maximumUTF8Bytes else {
            throw ComposeContentCaptureFailure.contextTooLarge
        }
        guard AXIsProcessTrusted() else {
            throw ComposeContentCaptureFailure.policy(.missingPlatformPermission)
        }
        guard let text = try attribute(
            kAXSelectedTextAttribute as CFString, from: before.element, limiter: limiter
        ) as? String else { throw ComposeContentCaptureFailure.unsupportedAttribute }
        guard text.utf8.count <= budget.maximumUTF8Bytes else {
            throw ComposeContentCaptureFailure.contextTooLarge
        }
        let after = try inspectTarget(target, limiter: limiter)
        try before.validateSameField(as: after)
        let rangeAfter = try selectedRange(from: after.element, limiter: limiter)
        try limiter.check()
        return ComposeSelectedTextRead(
            identityBefore: before.identity, identityAfter: after.identity,
            rangeBefore: rangeBefore, rangeAfter: rangeAfter, text: text
        )
    }

    /// Explicit dictionary action only. A read-only surface can supply a
    /// selection. No Compose action, insertion target or provider is created.
    static func dictionarySelection(in app: NSRunningApplication) throws -> String? {
        guard AXIsProcessTrusted() else { throw SelectionCaptureError.unavailable }
        let budget = ComposeContentCaptureBudget(maximumUTF8Bytes: VocabularyTextAppender.maximumBytes,
                                                 timeoutMilliseconds: 100, maximumMetadataNodes: 16)
        let limiter = AttributeBudget(budget)
        let pid = app.processIdentifier
        let application = AXUIElementCreateApplication(pid)
        func focused() throws -> (field: AXUIElement, window: AXUIElement, range: ComposeSelectedTextRange) {
            guard !app.isTerminated, app.isActive else { throw SelectionCaptureError.unavailable }
            let field = try elementAttribute(kAXFocusedUIElementAttribute as CFString, from: application, limiter: limiter)
            var owner: pid_t = 0
            guard AXUIElementGetPid(field, &owner) == .success, owner == pid else {
                throw SelectionCaptureError.unavailable
            }
            let window = try elementAttribute(kAXWindowAttribute as CFString, from: field, limiter: limiter)
            var windowPID: pid_t = 0
            guard AXUIElementGetPid(window, &windowPID) == .success, windowPID == pid else {
                throw SelectionCaptureError.unavailable
            }
            _ = try inspectMetadata(from: field, owner: pid, limiter: limiter, dictionaryOnly: true)
            let range = try selectedRange(from: field, limiter: limiter)
            guard range.isValid, range.length <= budget.maximumUTF8Bytes else {
                throw SelectionCaptureError.unavailable
            }
            return (field, window, range)
        }
        let before = try focused()
        guard before.range.length > 0 else { return nil }
        guard AXIsProcessTrusted(), !app.isTerminated, app.isActive, let text = try attribute(kAXSelectedTextAttribute as CFString,
            from: before.field, limiter: limiter) as? String,
            text.utf8.count <= budget.maximumUTF8Bytes, text.utf16.count == before.range.length else {
            throw SelectionCaptureError.unavailable
        }
        let after = try focused()
        try limiter.check()
        guard AXIsProcessTrusted(), app.isActive, !app.isTerminated, CFEqual(before.field, after.field),
              CFEqual(before.window, after.window), before.range == after.range else {
            throw SelectionCaptureError.unavailable
        }
        return text
    }

    private struct InspectedTarget {
        let identity: ComposeContentSourceIdentity
        let element: AXUIElement
        let window: AXUIElement

        func validateSameField(as other: Self) throws {
            guard CFEqual(element, other.element), CFEqual(window, other.window) else {
                throw ComposeContentCaptureFailure.targetChanged
            }
        }
    }

    private static func inspectTarget(
        _ target: ComposeContentCaptureTarget, limiter: AttributeBudget, allowReviewFocus: Bool = false
    ) throws -> InspectedTarget {
        func hasFocus(_ app: NSRunningApplication) -> Bool {
            app.isActive || (allowReviewFocus && NSRunningApplication.current.isActive)
        }
        try limiter.check()
        let process = target.source.process
        guard let expectedLaunchDate = process.launchDate,
              let app = NSRunningApplication(processIdentifier: process.processIdentifier),
              !app.isTerminated, hasFocus(app),
              app.bundleIdentifier == process.bundleIdentifier,
              app.bundleURL?.standardizedFileURL.resolvingSymlinksInPath() == process.bundleURL,
              app.launchDate == expectedLaunchDate else {
            throw ComposeContentCaptureFailure.targetChanged
        }
        // A timeout on a system-wide AX object changes the process-wide AX
        // default. Use a fresh application reference and verify activation so
        // this adapter cannot alter the existing insertion service's timing.
        let application = AXUIElementCreateApplication(process.processIdentifier)
        let element = try elementAttribute(kAXFocusedUIElementAttribute as CFString, from: application, limiter: limiter)
        var pid: pid_t = 0
        guard AXUIElementGetPid(element, &pid) == .success,
              pid == process.processIdentifier,
              target.action.captureID == target.source.captureID,
              target.action.target == target.source.target,
              target.source.target.bundleIdentifier == process.bundleIdentifier,
              target.source.target.processIdentifier == pid else {
            throw ComposeContentCaptureFailure.targetChanged
        }
        let window = try elementAttribute(kAXWindowAttribute as CFString, from: element, limiter: limiter)
        var windowPID: pid_t = 0
        guard AXUIElementGetPid(window, &windowPID) == .success, windowPID == pid else {
            throw ComposeContentCaptureFailure.targetChanged
        }
        let token = "\(pid):\(CFHash(window)):\(CFHash(element))"
        guard token == target.source.verificationToken else {
            throw ComposeContentCaptureFailure.targetChanged
        }
        let signature = try inspectMetadata(from: element, owner: pid, limiter: limiter)
        guard signature == target.source.recognitionSignature else {
            throw ComposeContentCaptureFailure.targetChanged
        }
        guard AXIsProcessTrusted() else {
            throw ComposeContentCaptureFailure.policy(.missingPlatformPermission)
        }
        guard hasFocus(app), !app.isTerminated else { throw ComposeContentCaptureFailure.targetChanged }
        return InspectedTarget(identity: target.source, element: element, window: window)
    }

    private static func inspectMetadata(
        from element: AXUIElement, owner: pid_t, limiter: AttributeBudget, dictionaryOnly: Bool = false
    ) throws -> TargetRecognitionSignature {
        let role = try stringAttribute(kAXRoleAttribute as CFString, from: element, limiter: limiter)
        let subrole = try stringAttribute(kAXSubroleAttribute as CFString, from: element, limiter: limiter, optional: true)
        try rejectSecure(role: role, subrole: subrole)
        guard role?.isEmpty == false,
              dictionaryOnly || ["AXTextField", "AXTextArea", "AXComboBox"].contains(role ?? "") else {
            throw ComposeContentCaptureFailure.unsupportedSurface
        }
        if let editableValue = try attribute("AXEditableAncestor" as CFString, from: element, limiter: limiter, optional: true) {
            guard CFGetTypeID(editableValue) == AXUIElementGetTypeID() else {
                throw ComposeContentCaptureFailure.unsupportedSurface
            }
            let editable = unsafeDowncast(editableValue, to: AXUIElement.self)
            var editablePID: pid_t = 0
            guard AXUIElementGetPid(editable, &editablePID) == .success, editablePID == owner else {
                throw ComposeContentCaptureFailure.targetChanged
            }
            try rejectSecure(
                role: stringAttribute(kAXRoleAttribute as CFString, from: editable, limiter: limiter),
                subrole: stringAttribute(kAXSubroleAttribute as CFString, from: editable, limiter: limiter, optional: true)
            )
        }

        var identifiers: [String?] = []
        func signature() throws -> TargetRecognitionSignature {
            guard let result = TargetRecognitionSignature(
                observedRole: role, subrole: subrole, identifierPath: identifiers
            ) else { throw ComposeContentCaptureFailure.metadataBudgetExceeded }
            return result
        }
        var visited: [AXUIElement] = []
        var current = element
        for index in 0..<limiter.budget.maximumMetadataNodes {
            guard !visited.contains(where: { CFEqual($0, current) }) else {
                throw ComposeContentCaptureFailure.metadataBudgetExceeded
            }
            var nodePID: pid_t = 0
            guard AXUIElementGetPid(current, &nodePID) == .success, nodePID == owner else {
                throw ComposeContentCaptureFailure.targetChanged
            }
            visited.append(current)
            let ancestorRole = try stringAttribute(kAXRoleAttribute as CFString, from: current, limiter: limiter)
            let ancestorSubrole = try stringAttribute(kAXSubroleAttribute as CFString, from: current, limiter: limiter, optional: true)
            try rejectSecure(role: ancestorRole, subrole: ancestorSubrole)
            if !dictionaryOnly, index < TargetRecognitionSignature.maximumDepth {
                identifiers.append(try stringAttribute(
                    kAXIdentifierAttribute as CFString, from: current, limiter: limiter, optional: true
                ))
            }
            if ancestorRole == "AXApplication" {
                return try signature()
            }
            guard let parent = try attribute(kAXParentAttribute as CFString, from: current, limiter: limiter, optional: true) else {
                // A window is a valid terminal ancestry boundary on apps that
                // omit its application parent. Unknown early termination fails.
                guard ancestorRole == "AXWindow" else {
                    throw ComposeContentCaptureFailure.unsupportedSurface
                }
                return try signature()
            }
            guard CFGetTypeID(parent) == AXUIElementGetTypeID() else {
                throw ComposeContentCaptureFailure.unsupportedSurface
            }
            current = unsafeDowncast(parent, to: AXUIElement.self)
        }
        throw ComposeContentCaptureFailure.metadataBudgetExceeded
    }

    private static func rejectSecure(role: String?, subrole: String?) throws {
        guard role != "AXSecureTextField", subrole != "AXSecureTextField" else {
            throw ComposeContentCaptureFailure.secureField
        }
    }

    private static func selectedRange(
        from element: AXUIElement, limiter: AttributeBudget
    ) throws -> ComposeSelectedTextRange {
        guard let value = try attribute(kAXSelectedTextRangeAttribute as CFString, from: element, limiter: limiter),
              CFGetTypeID(value) == AXValueGetTypeID() else {
            throw ComposeContentCaptureFailure.unsupportedAttribute
        }
        let rangeValue = unsafeDowncast(value, to: AXValue.self)
        var range = CFRange()
        guard AXValueGetType(rangeValue) == .cfRange,
              AXValueGetValue(rangeValue, .cfRange, &range) else {
            throw ComposeContentCaptureFailure.invalidSelection
        }
        return ComposeSelectedTextRange(location: range.location, length: range.length)
    }

    private static func elementAttribute(
        _ name: CFString, from element: AXUIElement, limiter: AttributeBudget
    ) throws -> AXUIElement {
        guard let value = try attribute(name, from: element, limiter: limiter),
              CFGetTypeID(value) == AXUIElementGetTypeID() else {
            throw ComposeContentCaptureFailure.unsupportedSurface
        }
        return unsafeDowncast(value, to: AXUIElement.self)
    }

    private static func stringAttribute(
        _ name: CFString, from element: AXUIElement, limiter: AttributeBudget, optional: Bool = false
    ) throws -> String? {
        guard let value = try attribute(name, from: element, limiter: limiter, optional: optional) else { return nil }
        guard let string = value as? String else { throw ComposeContentCaptureFailure.unsupportedSurface }
        return string
    }

    private static func attribute(
        _ name: CFString, from element: AXUIElement, limiter: AttributeBudget, optional: Bool = false
    ) throws -> CFTypeRef? {
        try limiter.check()
        let timeout = try limiter.messageTimeoutSeconds()
        guard AXUIElementSetMessagingTimeout(element, timeout) == .success else {
            throw ComposeContentCaptureFailure.readFailed
        }
        var value: CFTypeRef?
        let status = AXUIElementCopyAttributeValue(element, name, &value)
        try limiter.check()
        if optional && (status == .attributeUnsupported || status == .noValue) { return nil }
        switch status {
        case .success: return value
        case .attributeUnsupported, .notImplemented: throw ComposeContentCaptureFailure.unsupportedAttribute
        case .noValue: throw ComposeContentCaptureFailure.noSelection
        case .invalidUIElement: throw ComposeContentCaptureFailure.targetChanged
        case .cannotComplete: throw ComposeContentCaptureFailure.timedOut
        case .apiDisabled: throw ComposeContentCaptureFailure.policy(.missingPlatformPermission)
        default: throw ComposeContentCaptureFailure.readFailed
        }
    }

    private final class AttributeBudget {
        let budget: ComposeContentCaptureBudget
        private let start = DispatchTime.now().uptimeNanoseconds

        init(_ budget: ComposeContentCaptureBudget) { self.budget = budget }

        func check() throws {
            try Task.checkCancellation()
            let now = DispatchTime.now().uptimeNanoseconds
            guard now >= start, now - start < UInt64(budget.timeoutMilliseconds) * 1_000_000 else {
                throw ComposeContentCaptureFailure.timedOut
            }
        }

        func messageTimeoutSeconds() throws -> Float {
            try check()
            let elapsed = DispatchTime.now().uptimeNanoseconds - start
            let maximum = UInt64(budget.timeoutMilliseconds) * 1_000_000
            guard elapsed < maximum else { throw ComposeContentCaptureFailure.timedOut }
            let remaining = maximum - elapsed
            return Float(min(remaining, UInt64(budget.attributeTimeoutMilliseconds) * 1_000_000)) / 1_000_000_000
        }
    }
}
