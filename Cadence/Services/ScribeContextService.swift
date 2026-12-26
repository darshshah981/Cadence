import AppKit
import ApplicationServices
import CoreGraphics
import Foundation

enum ScribeContextError: String, Error, Equatable, Sendable {
    case accessibilityDenied
    case noFocusedTarget
    case noSelection
    case secureField
    case contextTooLarge
    case unsupportedSelection
    case invalidContent
    case targetChanged
    case selectionChanged
    case cursorUnverified
    case captureCleared
    case insertionUnconfirmed

    var userMessage: String {
        switch self {
        case .accessibilityDenied:
            return "Accessibility access is needed to verify where Cadence should write."
        case .noFocusedTarget:
            return "Cadence could not identify the app where you want to write."
        case .noSelection:
            return "Select text first, then try Respond or Edit again."
        case .secureField:
            return "Cadence does not read text from secure fields."
        case .contextTooLarge:
            return "The selection is too large. Select less than 32 KB of text."
        case .unsupportedSelection:
            return "This app does not expose selected text to Cadence."
        case .invalidContent:
            return "The selection contains content Cadence cannot safely use."
        case .targetChanged:
            return "Return to the original app and field before inserting. If the field has changed, copy the draft instead."
        case .cursorUnverified:
            return "Cadence couldn’t verify the original cursor. Nothing was typed. Copy the draft or start a new recording."
        case .selectionChanged:
            return "The original selection changed. Copy this draft or select the text and start a new Compose request."
        case .captureCleared:
            return "This Compose request has ended. Start a new request to continue."
        case .insertionUnconfirmed:
            return "Some text may already be in the editor. Check it before copying or pasting. Cadence won’t retry automatically."
        }
    }
}

struct ScribeAccessibilityReadSnapshot: Equatable, Sendable {
    let target: ScribeTargetIdentity
    let verificationToken: String
    let recognitionSignature: TargetRecognitionSignature?

    init(
        target: ScribeTargetIdentity,
        verificationToken: String,
        recognitionSignature: TargetRecognitionSignature? = nil
    ) {
        self.target = target
        self.verificationToken = verificationToken
        self.recognitionSignature = recognitionSignature
    }
}

@MainActor
protocol ScribeAccessibilityReading: AnyObject {
    var isTrusted: Bool { get }
    func pinFocusedTarget() throws
    func readPinnedSnapshot() throws -> ScribeAccessibilityReadSnapshot
    func readCurrentFocusSnapshot() throws -> ScribeAccessibilityReadSnapshot
    func readPinnedWindowFrame() -> CGRect?
    func pinnedCursorReader() -> (@MainActor () -> NSRange?)?
    func restorePinnedTargetFocus(processIdentifier: pid_t) throws
    func clearPinnedTarget()
}

extension ScribeAccessibilityReading {
    func readPinnedWindowFrame() -> CGRect? { nil }
    func pinnedCursorReader() -> (@MainActor () -> NSRange?)? { nil }
    func readCurrentFocusSnapshot() throws -> ScribeAccessibilityReadSnapshot {
        try readPinnedSnapshot()
    }

    func restorePinnedTargetFocus(processIdentifier _: pid_t) throws {}
}

enum ScribeCursorCopyReason {
    case missingRange, settingChanged, missingField

    var message: String {
        switch self {
        case .missingField: return "Copy only. Cadence could not identify the original field. Paste into the intended editor yourself."
        case .missingRange: return "Copy only. The editor didn’t provide a cursor position."
        case .settingChanged: return "Copy only. Cursor protection changed after recording began."
        }
    }
}

@MainActor
protocol ScribeContextServing: AnyObject {
    func observedInsertionProgress(for capture: ScribeContextSnapshot) -> Bool
    func cursorCopyReason(for capture: ScribeContextSnapshot) -> ScribeCursorCopyReason?
    func prepareTarget() async throws
    func validateRecordingTarget(_ capture: ScribeContextSnapshot, allowingReviewFocus: Bool) throws
    func capture() throws -> ScribeContextSnapshot
    func verifyTarget(for capture: ScribeContextSnapshot) throws -> Bool
    func verifyTargetAllowingComposeReviewFocus(for capture: ScribeContextSnapshot) throws -> Bool
    func pinnedWindowFrame(for capture: ScribeContextSnapshot) throws -> CGRect?
    func restoreTargetForContextRefresh(_ capture: ScribeContextSnapshot) async throws
    func insert(_ text: String, for capture: ScribeContextSnapshot) async throws -> Bool
    func insert(_ text: String, for capture: ScribeContextSnapshot,
                selectedTextPreflight: @escaping @MainActor () async -> Bool,
                checkingProgress: (@MainActor (Int) async -> Bool)?) async throws -> Bool
    func clear(_ capture: ScribeContextSnapshot)
    func discardPreparedTarget()
}

extension ScribeContextServing {
    // Event delivery alone cannot establish cursor progress.
    func observedInsertionProgress(for capture: ScribeContextSnapshot) -> Bool { false }

    func validateRecordingTarget(_ capture: ScribeContextSnapshot, allowingReviewFocus: Bool) throws {
        let valid = allowingReviewFocus
            ? try verifyTargetAllowingComposeReviewFocus(for: capture)
            : try verifyTarget(for: capture)
        guard valid else { throw ScribeContextError.targetChanged }
    }

    func cursorCopyReason(for _: ScribeContextSnapshot) -> ScribeCursorCopyReason? { nil }

    func insert(_ text: String, for capture: ScribeContextSnapshot,
                selectedTextPreflight: @escaping @MainActor () async -> Bool) async throws -> Bool {
        try await insert(text, for: capture, selectedTextPreflight: selectedTextPreflight, checkingProgress: nil)
    }

    func pinnedWindowFrame(for _: ScribeContextSnapshot) throws -> CGRect? { nil }
    func verifyTargetAllowingComposeReviewFocus(for capture: ScribeContextSnapshot) throws -> Bool {
        try verifyTarget(for: capture)
    }
    func restoreTargetForContextRefresh(_ capture: ScribeContextSnapshot) async throws {
        throw ScribeContextError.unsupportedSelection
    }
    // Existing adapters do not gain selected-range replacement authority merely
    // by supporting ordinary insertion. They must implement this boundary.
    func insert(_ text: String, for capture: ScribeContextSnapshot,
                selectedTextPreflight: @escaping @MainActor () async -> Bool,
                checkingProgress: (@MainActor (Int) async -> Bool)?) async throws -> Bool {
        throw ScribeContextError.unsupportedSelection
    }
}

@MainActor
final class ScribeContextService: ScribeContextServing {
    nonisolated static let maximumContextUTF8Bytes = 32 * 1_024
    nonisolated static let defaultInsertionFocusSettleDelay: Duration = .milliseconds(500)

    private let reader: ScribeAccessibilityReading
    private let processAuthority: any RuntimeApplicationProcessAuthorizing
    private let targetAuthority: (any ApplicationTargetAuthorizing)?
    private let targetCapability: any DictationTargetCapabilityServing
    private let transientControlProcessIdentifier: pid_t
    private let insertionFocusSettleDelay: Duration
    private let focusAcquisitionRetryDelay: Duration
    private let textInsertion: TextInsertionServing
    private let frontmostProcessIdentifier: @MainActor () -> pid_t?
    private enum CaptureMode {
        case accessibilityElement
        case application
    }

    private struct ActiveCapture {
        let verificationToken: String
        let runtimeIdentity: ApplicationProcessIdentity
        let mode: CaptureMode
        let cursorPolicyID: UUID
        let fallbackFieldIsCurrent: (@MainActor () -> Bool)?
        var cursor: DictationSelectionPin?
        var observedFinalCursor = false
    }

    private var cursorPolicyID = UUID()
    var requiresOriginalCursor = false {
        didSet {
            guard requiresOriginalCursor != oldValue else { return }
            cursorPolicyID = UUID()
            for id in activeCaptures.keys { activeCaptures[id]?.cursor = nil }
        }
    }

    private var preparedApplicationTarget: ApplicationTargetCapture?
    private var activeCaptures: [UUID: ActiveCapture] = [:]
    private var insertionsInFlight: Set<UUID> = []
    private var insertionsAttempted: Set<UUID> = []

    convenience init() {
        self.init(
            reader: SystemScribeAccessibilityReader(),
            processAuthority: RuntimeApplicationProcessAuthority(),
            targetAuthority: nil
        )
    }

    convenience init(targetAuthority: any ApplicationTargetAuthorizing) {
        self.init(
            reader: SystemScribeAccessibilityReader(),
            processAuthority: RuntimeApplicationProcessAuthority(),
            targetAuthority: targetAuthority
        )
    }

    init(
        reader: ScribeAccessibilityReading,
        processAuthority: any RuntimeApplicationProcessAuthorizing,
        targetAuthority: (any ApplicationTargetAuthorizing)? = nil,
        targetCapability: (any DictationTargetCapabilityServing)? = nil,
        transientControlProcessIdentifier: pid_t = ProcessInfo.processInfo.processIdentifier,
        insertionFocusSettleDelay: Duration = ScribeContextService.defaultInsertionFocusSettleDelay,
        focusAcquisitionRetryDelay: Duration = .milliseconds(40),
        textInsertion: TextInsertionServing = TextInsertionService(),
        frontmostProcessIdentifier: @escaping @MainActor () -> pid_t? = {
            NSWorkspace.shared.frontmostApplication?.processIdentifier
        }
    ) {
        self.reader = reader
        self.processAuthority = processAuthority
        self.targetAuthority = targetAuthority
        self.targetCapability = targetCapability ?? SystemDictationTargetCapabilityService()
        self.transientControlProcessIdentifier = transientControlProcessIdentifier
        self.insertionFocusSettleDelay = insertionFocusSettleDelay
        self.focusAcquisitionRetryDelay = focusAcquisitionRetryDelay
        self.textInsertion = textInsertion
        self.frontmostProcessIdentifier = frontmostProcessIdentifier
    }

    func prepareTarget() async throws {
        guard reader.isTrusted else { throw ScribeContextError.accessibilityDenied }
        preparedApplicationTarget = nil
        if let targetAuthority {
            do {
                preparedApplicationTarget = try await targetAuthority.capture(
                    source: .scribeAccessibility
                )
            } catch ApplicationTargetAuthorityError.noExternalTarget {
                throw ScribeContextError.noFocusedTarget
            } catch ApplicationTargetAuthorityError.targetChanged {
                throw ScribeContextError.targetChanged
            }
            // Exact AX focus is preferred for restoration, but Scribe does not
            // read selected text. A known frontmost application is therefore
            // sufficient to begin when an editor does not publish a focused
            // accessibility element.
            do {
                try await pinFocusedTargetWithRetry()
            } catch ScribeContextError.noFocusedTarget {
                reader.clearPinnedTarget()
            }
        } else {
            try await pinFocusedTargetWithRetry()
        }
    }

    private func pinFocusedTargetWithRetry() async throws {
        // WebKit can publish document focus before the AX focused-element
        // attribute becomes readable. Retry only that transient absence;
        // permission, secure-field and other failures keep their own paths.
        for attempt in 0..<4 {
            try Task.checkCancellation()
            do {
                try reader.pinFocusedTarget()
                return
            } catch ScribeContextError.noFocusedTarget {
                reader.clearPinnedTarget()
                guard attempt < 3 else { throw ScribeContextError.noFocusedTarget }
                try await Task.sleep(for: focusAcquisitionRetryDelay)
            }
        }
    }

    func capture() throws -> ScribeContextSnapshot {
        guard reader.isTrusted else {
            throw ScribeContextError.accessibilityDenied
        }

        // Scribe is dictation-only.  In particular, never ask AX for selected
        // text: selection can contain unrelated private content and is not an
        // input to the model or insertion operation.
        let pinned: ScribeAccessibilityReadSnapshot?
        do {
            pinned = try reader.readPinnedSnapshot()
        } catch ScribeContextError.noFocusedTarget {
            pinned = nil
        }
        let prepared = preparedApplicationTarget
        let raw = pinned.flatMap { snapshot -> ScribeAccessibilityReadSnapshot? in
            guard let prepared else { return snapshot }
            guard snapshot.target.processIdentifier == prepared.process.processIdentifier,
                  snapshot.target.bundleIdentifier == nil
                    || snapshot.target.bundleIdentifier == prepared.process.bundleIdentifier
            else { return nil }
            return snapshot
        }
        // A positive AX observation of another process is a conflict, not
        // missing metadata. Never downgrade it to application-only authority.
        if pinned != nil && raw == nil { throw ScribeContextError.targetChanged }
        guard raw != nil || prepared != nil else {
            throw ScribeContextError.noFocusedTarget
        }

        let captureID = UUID()
        let expectedProcessIdentifier = raw?.target.processIdentifier
            ?? prepared!.process.processIdentifier
        let expectedBundleIdentifier = raw?.target.bundleIdentifier
            ?? prepared?.process.bundleIdentifier
        let resolved = try processAuthority.capture(
            processIdentifier: expectedProcessIdentifier,
            expectedBundleIdentifier: expectedBundleIdentifier
        )
        var retained = false
        defer { if !retained { processAuthority.release(resolved.identity) } }
        let monitorTarget = prepared.map {
            ApplicationTargetCapture(
                id: captureID,
                process: $0.process,
                identityRevision: $0.identityRevision,
                captureRevision: $0.captureRevision,
                source: .scribeAccessibility,
                displayName: $0.displayName
            )
        } ?? targetAuthority?.enrichCapture(
            id: captureID,
            processIdentifier: expectedProcessIdentifier,
            bundleIdentifier: expectedBundleIdentifier
        )
        let exactMonitorTarget = monitorTarget.flatMap {
            $0.process.processIdentifier == resolved.identity.processIdentifier
                && $0.process.bundleIdentifier == resolved.identity.bundleIdentifier
                && $0.process.bundleURL == resolved.identity.bundleURL
                && $0.process.launchDate == resolved.identity.launchDate
                ? $0 : nil
        }
        let applicationTarget = exactMonitorTarget ?? ApplicationTargetCapture(
            id: captureID, process: resolved.identity,
            identityRevision: 0, captureRevision: 0,
            source: .scribeAccessibility, displayName: resolved.displayName
        )
        let target = raw?.target ?? ScribeTargetIdentity(
            processIdentifier: expectedProcessIdentifier,
            bundleIdentifier: expectedBundleIdentifier
        )
        try validateCapability(for: applicationTarget, allowNoneditable: raw == nil)
        let verificationToken = raw?.verificationToken
            ?? "application:\(captureID.uuidString)"
        let capture = ScribeContextSnapshot(
            id: captureID,
            target: target,
            scope: .none,
            selectedText: "",
            verificationToken: verificationToken,
            // Cursor metadata stays in the insertion service, outside the
            // context snapshot, model inputs and recognition signature.
            selectionIdentity: nil,
            recognitionSignature: raw?.recognitionSignature,
            applicationTarget: applicationTarget
        )
        // Even if the full context reader could not pin an editor, the
        // metadata-only inspector may still identify its field and window.
        // Do not read the range or upgrade this to content access.
        let fallbackField: (@MainActor () -> Bool)?
        if raw == nil {
            switch targetCapability.inspectField(for: applicationTarget) {
            case .secure: throw ScribeContextError.secureField
            case .verificationFailed: throw ScribeContextError.targetChanged
            case .unavailable: fallbackField = nil
            case .pinned(let current, _): fallbackField = current
            }
        } else {
            fallbackField = nil
        }
        activeCaptures[capture.id] = ActiveCapture(
            verificationToken: verificationToken,
            runtimeIdentity: resolved.identity,
            mode: raw == nil ? .application : .accessibilityElement,
            cursorPolicyID: cursorPolicyID,
            fallbackFieldIsCurrent: fallbackField,
            cursor: requiresOriginalCursor && raw != nil
                ? reader.pinnedCursorReader().flatMap { DictationSelectionPin(readRange: $0) } : nil
        )
        retained = true
        preparedApplicationTarget = nil
        return capture
    }

    func verifyTarget(for capture: ScribeContextSnapshot) throws -> Bool {
        try verifyTarget(for: capture, allowingTransientControlFocus: false)
    }

    /// A user may focus Cadence's review button to confirm a proposal. Keep
    /// the original capture and process fence, allowing only that transient
    /// control focus; the memory adapter separately revalidates the same file
    /// and window before any durable write.
    func verifyTargetAllowingComposeReviewFocus(for capture: ScribeContextSnapshot) throws -> Bool {
        try verifyTarget(for: capture, allowingTransientControlFocus: true)
    }

    /// Read geometry only when the user explicitly requests screen context.
    /// Normal Compose capture and verification do no extra AX round trips.
    func pinnedWindowFrame(for capture: ScribeContextSnapshot) throws -> CGRect? {
        guard try verifyTarget(for: capture, allowingTransientControlFocus: true),
              activeCaptures[capture.id]?.mode == .accessibilityElement else {
            throw ScribeContextError.targetChanged
        }
        let frame = reader.readPinnedWindowFrame()
        guard try verifyTarget(for: capture, allowingTransientControlFocus: true) else {
            throw ScribeContextError.targetChanged
        }
        return frame
    }

    /// Explicit refresh restores only the already-pinned field. It cannot
    /// promote application-only insertion authority into source-reading access,
    /// retarget another editor, read content, or emit insertion events.
    func restoreTargetForContextRefresh(_ capture: ScribeContextSnapshot) async throws {
        let (active, focused) = try verifyInsertionAuthority(for: capture)
        guard active.mode == .accessibilityElement else { throw ScribeContextError.unsupportedSelection }
        try await ensurePinnedFocus(capture, alreadyFocused: focused)
    }

    /// Restore once. Only two observations of the same pinned field across a
    /// scheduling interval can end the handoff early. A different editor is
    /// never a reason to activate the old one again.
    private func ensurePinnedFocus(_ capture: ScribeContextSnapshot, alreadyFocused: Bool) async throws {
        let pid = capture.target.processIdentifier
        let foreground = frontmostProcessIdentifier()
        guard foreground == pid || foreground == transientControlProcessIdentifier else {
            throw ScribeContextError.targetChanged
        }
        try Task.checkCancellation()
        if !alreadyFocused || foreground != pid {
            try reader.restorePinnedTargetFocus(processIdentifier: pid)
            let clock = ContinuousClock()
            let deadline = clock.now.advanced(by: insertionFocusSettleDelay)
            let interval = Duration.milliseconds(16)
            while clock.now < deadline {
                try Task.checkCancellation()
                guard activeCaptures[capture.id]?.verificationToken == capture.verificationToken else {
                    throw ScribeContextError.captureCleared
                }
                guard reader.isTrusted else { throw ScribeContextError.accessibilityDenied }
                let front = frontmostProcessIdentifier()
                guard front == pid || front == transientControlProcessIdentifier else {
                    throw ScribeContextError.targetChanged
                }
                if front == pid {
                    do {
                        if try verifyInsertionAuthority(for: capture).alreadyFocused {
                            try await clock.sleep(for: interval)
                            break
                        }
                    } catch ScribeContextError.noFocusedTarget {
                        // WindowServer can report activation before AX has a field.
                    }
                }
                try await clock.sleep(until: min(deadline, clock.now.advanced(by: interval)))
            }
        }
        try Task.checkCancellation()
        guard frontmostProcessIdentifier() == pid,
              try verifyInsertionAuthority(for: capture).alreadyFocused,
              frontmostProcessIdentifier() == pid else { throw ScribeContextError.targetChanged }
    }

    func validateRecordingTarget(_ capture: ScribeContextSnapshot, allowingReviewFocus: Bool) throws {
        // Application-only captures have no pinned focus reader. Process
        // liveness alone cannot authorize opening the microphone.
        guard let foreground = frontmostProcessIdentifier(),
              foreground == capture.target.processIdentifier ||
                (allowingReviewFocus && foreground == transientControlProcessIdentifier),
              let active = activeCaptures[capture.id],
              try verifyTarget(for: capture, allowingTransientControlFocus: allowingReviewFocus) else {
            throw ScribeContextError.targetChanged
        }
        try validateCapability(for: capture.applicationTarget, allowNoneditable: active.mode == .application)
        guard frontmostProcessIdentifier() == foreground,
              foreground != capture.target.processIdentifier || active.fallbackFieldIsCurrent?() != false
        else { throw ScribeContextError.targetChanged }
    }

    private func verifyTarget(
        for capture: ScribeContextSnapshot,
        allowingTransientControlFocus: Bool
    ) throws -> Bool {
        guard let activeCapture = activeCaptures[capture.id],
              activeCapture.verificationToken == capture.verificationToken else {
            throw ScribeContextError.captureCleared
        }
        guard reader.isTrusted else {
            throw ScribeContextError.accessibilityDenied
        }

        guard processAuthority.verify(activeCapture.runtimeIdentity) else {
            throw ScribeContextError.targetChanged
        }
        if activeCapture.mode == .application {
            return true
        }

        let current = try readCurrentFocus(for: capture)
        let originalTargetIsFocused = current.target == capture.target
            && current.verificationToken == capture.verificationToken
            && current.recognitionSignature == capture.recognitionSignature
        let transientCadenceControlIsFocused = allowingTransientControlFocus
            && current.target.processIdentifier == transientControlProcessIdentifier
        guard originalTargetIsFocused || transientCadenceControlIsFocused else {
            throw ScribeContextError.targetChanged
        }
        return true
    }

    func insert(_ text: String, for capture: ScribeContextSnapshot) async throws -> Bool {
        try await insert(text, for: capture, preflight: nil)
    }

    func insert(_ text: String, for capture: ScribeContextSnapshot,
                selectedTextPreflight: @escaping @MainActor () async -> Bool,
                checkingProgress: (@MainActor (Int) async -> Bool)?) async throws -> Bool {
        try await insert(text, for: capture, preflight: selectedTextPreflight, checkingProgress: checkingProgress)
    }

    // Presentation uses captured metadata only. Live validation stays at the posting boundary.
    func cursorCopyReason(for capture: ScribeContextSnapshot) -> ScribeCursorCopyReason? {
        guard let active = activeCaptures[capture.id] else { return nil }
        return cursorCopyReason(for: active)
    }

    private func cursorCopyReason(for active: ActiveCapture) -> ScribeCursorCopyReason? {
        if active.cursorPolicyID != cursorPolicyID { return .settingChanged }
        if active.mode == .application && active.fallbackFieldIsCurrent == nil { return .missingField }
        return requiresOriginalCursor && active.cursor == nil ? .missingRange : nil
    }

    private func insert(_ text: String, for capture: ScribeContextSnapshot,
                        preflight: (@MainActor () async -> Bool)?,
                        checkingProgress: (@MainActor (Int) async -> Bool)? = nil) async throws -> Bool {
        let (activeCapture, alreadyFocused) = try verifyInsertionAuthority(for: capture)
        // The coordinator also fences its review action, but the captured
        // target itself must not authorize two overlapping or repeated posts.
        guard !insertionsInFlight.contains(capture.id),
              !insertionsAttempted.contains(capture.id) else {
            throw ScribeContextError.insertionUnconfirmed
        }
        guard cursorCopyReason(for: activeCapture) == nil else {
            throw ScribeContextError.cursorUnverified
        }
        insertionsInFlight.insert(capture.id)
        defer { insertionsInFlight.remove(capture.id) }
        if activeCapture.mode == .application {
            guard preflight == nil else { throw ScribeContextError.unsupportedSelection }
            try Task.checkCancellation()
            guard let targetAuthority, let foreground = frontmostProcessIdentifier() else {
                throw ScribeContextError.targetChanged
            }
            let pid = capture.target.processIdentifier
            if foreground != pid {
                // Only an explicit handoff from our own review can restore
                // focus. Never reactivate over an unrelated foreground app.
                // A process alone cannot tell us which window would receive
                // the handoff. Keep Copy and manual return available.
                guard activeCapture.fallbackFieldIsCurrent != nil,
                      foreground == transientControlProcessIdentifier,
                      processAuthority.verify(activeCapture.runtimeIdentity),
                      !Task.isCancelled, frontmostProcessIdentifier() == foreground,
                      targetAuthority.activate(capture.applicationTarget) else {
                    throw ScribeContextError.targetChanged
                }
                try await Task.sleep(for: insertionFocusSettleDelay)
                guard activeCaptures[capture.id]?.verificationToken == capture.verificationToken,
                      processAuthority.verify(activeCapture.runtimeIdentity),
                      activeCapture.fallbackFieldIsCurrent?() == true else {
                    throw ScribeContextError.targetChanged
                }
                // Require stability across an event-loop turn, as on the
                // pinned AX route. reservePosting checks again after awaits.
                await Task.yield()
            }
            guard frontmostProcessIdentifier() == pid,
                  activeCaptures[capture.id]?.verificationToken == capture.verificationToken else {
                throw ScribeContextError.targetChanged
            }
            guard processAuthority.verify(activeCapture.runtimeIdentity) else {
                throw ScribeContextError.targetChanged
            }
            do {
                try await targetAuthority.verify(capture.applicationTarget)
            } catch {
                throw ScribeContextError.targetChanged
            }
            let capability = try validateCapability(for: capture.applicationTarget)
            try Task.checkCancellation()
            try reservePosting(for: capture)
            try await postToVerifiedTarget(text, capture: capture, capability: capability)
            return true
        }
        let targetPID = capture.target.processIdentifier
        try await ensurePinnedFocus(capture, alreadyFocused: alreadyFocused)
        var capability = try validateCapability(for: capture.applicationTarget)

        if let preflight {
            guard await preflight() else { throw ScribeContextError.selectionChanged }
            try Task.checkCancellation()
            // The selection read suspends. Recheck the pinned identity and
            // permission immediately before emitting any replacement events.
            guard try verifyTarget(for: capture),
                  processAuthority.verify(activeCapture.runtimeIdentity) else {
                throw ScribeContextError.targetChanged
            }
            capability = try validateCapability(for: capture.applicationTarget)
        }

        // A selection or fact check can suspend. WindowServer may already
        // have changed applications while AX still exposes the prior field.
        guard reader.isTrusted else { throw ScribeContextError.accessibilityDenied }
        guard frontmostProcessIdentifier() == targetPID else {
            throw ScribeContextError.targetChanged
        }
        // Some editors report a successful AXSelectedText write while silently
        // ignoring it. Use the same Unicode event path as normal dictation once
        // the exact captured process has been restored and revalidated.
        try Task.checkCancellation()
        try reservePosting(for: capture)
        try await postToVerifiedTarget(text, capture: capture, capability: capability, checkingProgress: checkingProgress)
        return true
    }

    private func postToVerifiedTarget(
        _ text: String, capture: ScribeContextSnapshot, capability: DictationTargetCapabilityAssessment,
        checkingProgress: (@MainActor (Int) async -> Bool)? = nil
    ) async throws {
        let cursor = activeCaptures[capture.id]?.cursor
        let fallbackField = activeCaptures[capture.id]?.fallbackFieldIsCurrent
        var acknowledged = 0
        func cursorReached(_ posted: Int) async -> Bool {
            guard let cursor else { return true }
            return await cursor.awaitProgress(postedUTF16Count: posted, acknowledged: acknowledged) {
                self.activeCaptures[capture.id]?.cursorPolicyID == self.cursorPolicyID
                    && self.frontmostProcessIdentifier() == capture.target.processIdentifier
                    && (try? self.verifyTarget(for: capture)) == true
            }
        }
        try await textInsertion.insert(text, into: capture.applicationTarget, mode: capability.unicodeDeliveryMode) { [self] posted in
            if cursor != nil {
                guard await cursorReached(posted) else { throw ScribeContextError.insertionUnconfirmed }
                acknowledged = posted
            }
            // Range observation can suspend. Verify the target again afterwards.
            if let checkingProgress, !(await checkingProgress(posted)) {
                throw ScribeContextError.insertionUnconfirmed
            }
            // Never restore focus or rerun selected-text preflight here. The
            // initial prefix may already have replaced that selection.
            guard try verifyTarget(for: capture) else { throw ScribeContextError.targetChanged }
            let current = try validateCapability(for: capture.applicationTarget)
            guard current.permitsContinuation(from: capability) else {
                throw ScribeContextError.targetChanged
            }
            // A selection or permission check may have suspended after the
            // last observed cursor position. Never reuse a revoked reader.
            guard activeCaptures[capture.id]?.cursorPolicyID == cursorPolicyID else {
                throw ScribeContextError.targetChanged
            }
            if let cursor {
                guard cursor.matchesProgress(postedUTF16Count: posted),
                      try verifyTarget(for: capture) else { throw ScribeContextError.targetChanged }
            }
            guard fallbackField?() != false,
                  frontmostProcessIdentifier() == capture.target.processIdentifier else {
                throw ScribeContextError.targetChanged
            }
        }
        if cursor != nil, !(await cursorReached(text.utf16.count)) {
            throw ScribeContextError.insertionUnconfirmed
        }
        // Short drafts never reach a between-batches callback. A lost target
        // after any post has an uncertain outcome, even for a single scalar.
        guard !Task.isCancelled, activeCaptures[capture.id] != nil else {
            throw ScribeContextError.insertionUnconfirmed
        }
        guard let current = try? validateCapability(for: capture.applicationTarget),
              current.permitsContinuation(from: capability) else {
            throw ScribeContextError.insertionUnconfirmed
        }
        guard !Task.isCancelled, activeCaptures[capture.id]?.cursorPolicyID == cursorPolicyID,
              (try? verifyTarget(for: capture)) == true,
              cursor?.matchesInsertion(of: text) != false,
              fallbackField?() != false,
              frontmostProcessIdentifier() == capture.target.processIdentifier else {
            throw ScribeContextError.insertionUnconfirmed
        }
        // Record only the outcome of the existing opt-in cursor check. No
        // editor text or cursor coordinates enter session memory.
        activeCaptures[capture.id]?.observedFinalCursor = cursor != nil && !text.isEmpty
    }

    func observedInsertionProgress(for capture: ScribeContextSnapshot) -> Bool {
        guard let active = activeCaptures[capture.id], active.verificationToken == capture.verificationToken,
              active.cursorPolicyID == cursorPolicyID, active.cursor != nil else { return false }
        return active.observedFinalCursor
    }

    private func reservePosting(for capture: ScribeContextSnapshot) throws {
        // An action may be cancelled while focus restoration or selected-text
        // preflight is suspended. Refuse posting if its capture was cleared
        // during that work. Once posting begins, do not retry a possible prefix.
        guard activeCaptures[capture.id]?.verificationToken == capture.verificationToken else {
            throw ScribeContextError.captureCleared
        }
        guard insertionsInFlight.contains(capture.id),
              !insertionsAttempted.contains(capture.id) else {
            throw ScribeContextError.insertionUnconfirmed
        }
        guard let active = activeCaptures[capture.id], active.cursorPolicyID == cursorPolicyID,
              !requiresOriginalCursor || active.cursor?.isUnchanged == true else {
            throw ScribeContextError.cursorUnverified
        }
        // The application verifier can suspend, and AX calls can outlive
        // focus. All modes must still own the foreground before event one.
        guard try verifyTarget(for: capture),
              active.fallbackFieldIsCurrent?() != false,
              frontmostProcessIdentifier() == capture.target.processIdentifier,
              !Task.isCancelled else {
            throw ScribeContextError.targetChanged
        }
        insertionsAttempted.insert(capture.id)
    }

    private func verifyInsertionAuthority(
        for capture: ScribeContextSnapshot
    ) throws -> (capture: ActiveCapture, alreadyFocused: Bool) {
        guard let activeCapture = activeCaptures[capture.id],
              activeCapture.verificationToken == capture.verificationToken else {
            throw ScribeContextError.captureCleared
        }
        guard reader.isTrusted else {
            throw ScribeContextError.accessibilityDenied
        }

        guard processAuthority.verify(activeCapture.runtimeIdentity) else {
            throw ScribeContextError.targetChanged
        }
        if activeCapture.mode == .application {
            return (activeCapture, false)
        }

        let current = try readCurrentFocus(for: capture)
        let capturedTargetIsFocused = current.target == capture.target
            && current.verificationToken == capture.verificationToken
            && current.recognitionSignature == capture.recognitionSignature
        let cadenceReviewIsFocused = current.target.processIdentifier
            == transientControlProcessIdentifier
        guard capturedTargetIsFocused || cadenceReviewIsFocused,
              processAuthority.verify(activeCapture.runtimeIdentity) else {
            throw ScribeContextError.targetChanged
        }
        return (activeCapture, capturedTargetIsFocused)
    }

    private func readCurrentFocus(for capture: ScribeContextSnapshot) throws -> ScribeAccessibilityReadSnapshot {
        do {
            return try reader.readCurrentFocusSnapshot()
        } catch ScribeContextError.noFocusedTarget {
            // A different app may expose no focused AX element at all. The
            // live process identity still proves the original target changed.
            if let frontmost = frontmostProcessIdentifier(),
               frontmost != capture.target.processIdentifier {
                throw ScribeContextError.targetChanged
            }
            throw ScribeContextError.noFocusedTarget
        }
    }

    @discardableResult
    private func validateCapability(
        for capture: ApplicationTargetCapture, allowNoneditable: Bool = false
    ) throws -> DictationTargetCapabilityAssessment {
        let assessment = targetCapability.assessFocusedElement(for: capture)
        switch assessment {
        case .unknown(.accessibilityUnavailable):
            throw ScribeContextError.accessibilityDenied
        case .unknown(.fieldVerificationFailed):
            throw ScribeContextError.targetChanged
        case .editable, .unknown:
            // Unknown includes web editors such as Muse that expose an
            // AXButton with a cursor-text hint. It remains eligible for the
            // guarded Unicode path and never gains an automatic Return key.
            return assessment
        case .notEditable(.secureTextRole):
            throw ScribeContextError.secureField
        case .notEditable:
            if !allowNoneditable { throw ScribeContextError.unsupportedSelection }
            return assessment
        }
    }

    func clear(_ capture: ScribeContextSnapshot) {
        insertionsInFlight.remove(capture.id)
        insertionsAttempted.remove(capture.id)
        if let activeCapture = activeCaptures.removeValue(forKey: capture.id) {
            processAuthority.release(activeCapture.runtimeIdentity)
        }
        if activeCaptures.isEmpty { reader.clearPinnedTarget() }
    }

    func discardPreparedTarget() {
        preparedApplicationTarget = nil
        for active in activeCaptures.values { processAuthority.release(active.runtimeIdentity) }
        activeCaptures.removeAll()
        insertionsAttempted.removeAll()
        insertionsInFlight.removeAll()
        reader.clearPinnedTarget()
    }

    static func normalizedContext(_ text: String) throws -> String {
        let normalized = text.precomposedStringWithCanonicalMapping
            .trimmingCharacters(in: .whitespacesAndNewlines)
        guard !normalized.isEmpty else {
            throw ScribeContextError.noSelection
        }
        guard normalized.utf8.count <= maximumContextUTF8Bytes else {
            throw ScribeContextError.contextTooLarge
        }
        let containsUnsupportedControl = normalized.unicodeScalars.contains { scalar in
            scalar.value < 0x20 && scalar != "\n" && scalar != "\r" && scalar != "\t"
        }
        guard !containsUnsupportedControl else {
            throw ScribeContextError.invalidContent
        }
        return normalized
    }
}

@MainActor
final class SystemScribeAccessibilityReader: ScribeAccessibilityReading {
    private var pinnedElement: AXUIElement?
    private var pinnedWindow: AXUIElement?
    private var pinnedOwner: NSRunningApplication?

    var isTrusted: Bool { AXIsProcessTrusted() }

    func pinFocusedTarget() throws {
        guard isTrusted else {
            throw ScribeContextError.accessibilityDenied
        }
        let focusedElement: AXUIElement
        do {
            let system = AXUIElementCreateSystemWide()
            focusedElement = try copyElementAttribute(
                kAXFocusedUIElementAttribute as CFString,
                from: system
            )
        } catch {
            // Some WebKit/Electron editors briefly omit the system-wide
            // focused-element attribute even while their application remains
            // frontmost. Query that exact application as a fallback instead of
            // incorrectly reporting that Cadence cannot identify the target.
            guard let frontmost = NSWorkspace.shared.frontmostApplication,
                  frontmost.processIdentifier != ProcessInfo.processInfo.processIdentifier
            else {
                throw ScribeContextError.noFocusedTarget
            }
            focusedElement = try copyElementAttribute(
                kAXFocusedUIElementAttribute as CFString,
                from: AXUIElementCreateApplication(frontmost.processIdentifier)
            )
        }
        var pid: pid_t = 0
        guard AXUIElementGetPid(focusedElement, &pid) == .success, pid > 0,
              let owner = NSRunningApplication(processIdentifier: pid), !owner.isTerminated else {
            throw ScribeContextError.noFocusedTarget
        }
        pinnedOwner = owner
        pinnedElement = focusedElement
        pinnedWindow = (try? copyElementAttribute(kAXWindowAttribute as CFString, from: focusedElement))
            ?? focusedElement
    }

    func readPinnedSnapshot() throws -> ScribeAccessibilityReadSnapshot {
        guard isTrusted else { throw ScribeContextError.accessibilityDenied }
        guard let focusedElement = pinnedElement, let window = pinnedWindow else {
            throw ScribeContextError.noFocusedTarget
        }
        guard let pinnedOwner, !pinnedOwner.isTerminated else { throw ScribeContextError.targetChanged }
        let result = try snapshot(focusedElement: focusedElement, window: window)
        guard result.target.processIdentifier == pinnedOwner.processIdentifier,
              !pinnedOwner.isTerminated else { throw ScribeContextError.targetChanged }
        return result
    }

    func readCurrentFocusSnapshot() throws -> ScribeAccessibilityReadSnapshot {
        guard isTrusted else { throw ScribeContextError.accessibilityDenied }
        let (focusedElement, window) = try currentFocusedElementAndWindow()
        // Hashes in a snapshot are not proof that two AX objects are equal.
        // A Cadence review control may own transient focus in another process.
        if let pinnedOwner, let pinnedElement, let pinnedWindow {
            var pid: pid_t = 0
            guard !pinnedOwner.isTerminated,
                  AXUIElementGetPid(focusedElement, &pid) == .success else {
                throw ScribeContextError.targetChanged
            }
            guard pid == pinnedOwner.processIdentifier else {
                // Only a Cadence review control may yield back to the pinned
                // editor. Do not inspect another application's field path.
                guard pid == ProcessInfo.processInfo.processIdentifier else {
                    throw ScribeContextError.targetChanged
                }
                return ScribeAccessibilityReadSnapshot(
                    target: .init(processIdentifier: pid, bundleIdentifier: Bundle.main.bundleIdentifier),
                    verificationToken: "cadence-review"
                )
            }
            guard CFEqual(focusedElement, pinnedElement), CFEqual(window, pinnedWindow) else {
                throw ScribeContextError.targetChanged
            }
        }
        return try snapshot(
            focusedElement: focusedElement,
            window: window
        )
    }

    func pinnedCursorReader() -> (@MainActor () -> NSRange?)? {
        guard isTrusted, let pinnedElement else { return nil }
        return { SystemDictationTargetCapabilityService.cursorRange(in: pinnedElement) }
    }

    func readPinnedWindowFrame() -> CGRect? {
        guard isTrusted, let pinnedWindow else { return nil }
        return readWindowFrame(pinnedWindow)
    }

    private func snapshot(
        focusedElement: AXUIElement,
        window: AXUIElement
    ) throws -> ScribeAccessibilityReadSnapshot {
        var processIdentifier: pid_t = 0
        guard AXUIElementGetPid(focusedElement, &processIdentifier) == .success,
              processIdentifier > 0 else {
            throw ScribeContextError.noFocusedTarget
        }

        var windowOwner: pid_t = 0
        guard AXUIElementGetPid(window, &windowOwner) == .success, windowOwner == processIdentifier else {
            throw ScribeContextError.targetChanged
        }
        let bundleIdentifier = NSRunningApplication(processIdentifier: processIdentifier)?.bundleIdentifier
        let role = try copyStringAttribute(kAXRoleAttribute as CFString, from: focusedElement)
        let subrole = try copyStringAttribute(kAXSubroleAttribute as CFString, from: focusedElement)
        guard role != "AXSecureTextField", subrole != "AXSecureTextField" else {
            throw ScribeContextError.secureField
        }

        let path = try copyIdentifierAncestry(from: focusedElement, owner: processIdentifier)
        guard isTrusted else { throw ScribeContextError.accessibilityDenied }
        guard let signature = TargetRecognitionSignature(
            observedRole: role, subrole: subrole, identifierPath: path
        ) else { throw ScribeContextError.targetChanged }
        return ScribeAccessibilityReadSnapshot(
            target: ScribeTargetIdentity(
                processIdentifier: processIdentifier,
                bundleIdentifier: bundleIdentifier
            ),
            verificationToken: "\(processIdentifier):\(CFHash(window)):\(CFHash(focusedElement))",
            recognitionSignature: signature
        )
    }

    func restorePinnedTargetFocus(processIdentifier: pid_t) throws {
        guard isTrusted else { throw ScribeContextError.accessibilityDenied }
        guard let pinnedElement, let pinnedWindow else {
            throw ScribeContextError.noFocusedTarget
        }

        guard let owner = pinnedOwner, !owner.isTerminated, owner.processIdentifier == processIdentifier else {
            throw ScribeContextError.targetChanged
        }
        // Never raise an old window or force an editor back into focus.
        // The host may have selected another field while Cadence was key.
        let app = AXUIElementCreateApplication(processIdentifier)
        guard AXUIElementSetMessagingTimeout(app, 0.025) == .success,
              let field = try? copyElementAttribute(kAXFocusedUIElementAttribute as CFString, from: app),
              CFEqual(field, pinnedElement) else { throw ScribeContextError.targetChanged }
        if !CFEqual(pinnedWindow, pinnedElement) {
            guard let window = try? copyElementAttribute(kAXFocusedWindowAttribute as CFString, from: app),
                  CFEqual(window, pinnedWindow) else { throw ScribeContextError.targetChanged }
        }
        guard let front = NSWorkspace.shared.frontmostApplication?.processIdentifier,
              !owner.isTerminated, !Task.isCancelled else { throw ScribeContextError.targetChanged }
        if front == processIdentifier { return }
        guard front == ProcessInfo.processInfo.processIdentifier,
              let current = try? copyElementAttribute(kAXFocusedUIElementAttribute as CFString, from: app),
              CFEqual(current, pinnedElement), !owner.isTerminated, !Task.isCancelled,
              NSWorkspace.shared.frontmostApplication?.processIdentifier == front,
              owner.activate(options: []) else {
            throw ScribeContextError.targetChanged
        }
    }

    func clearPinnedTarget() {
        pinnedOwner = nil
        pinnedElement = nil
        pinnedWindow = nil
    }

    private func currentFocusedElementAndWindow() throws -> (AXUIElement, AXUIElement) {
        let focusedElement: AXUIElement
        do {
            focusedElement = try copyElementAttribute(
                kAXFocusedUIElementAttribute as CFString,
                from: AXUIElementCreateSystemWide()
            )
        } catch {
            // Some hosts expose focus on their application AX object while
            // the system-wide query is unavailable. Read only the app that is
            // frontmost *now*; querying the pinned app here could incorrectly
            // bless a target after the user switched to another application.
            guard let frontmost = NSWorkspace.shared.frontmostApplication,
                  frontmost.processIdentifier > 0 else {
                throw ScribeContextError.noFocusedTarget
            }
            focusedElement = try copyElementAttribute(
                kAXFocusedUIElementAttribute as CFString,
                from: AXUIElementCreateApplication(frontmost.processIdentifier)
            )
        }
        let window = (try? copyElementAttribute(kAXWindowAttribute as CFString, from: focusedElement))
            ?? focusedElement
        return (focusedElement, window)
    }

    private func copyIdentifierAncestry(from element: AXUIElement, owner: pid_t) throws -> [String?] {
        var identifiers: [String?] = []
        var visited: [AXUIElement] = []
        var current = element
        let application = AXUIElementCreateApplication(owner)
        for depth in 0..<TargetRecognitionSignature.maximumDepth {
            guard isTrusted else { throw ScribeContextError.accessibilityDenied }
            var pid: pid_t = 0
            guard !visited.contains(where: { CFEqual($0, current) }),
                  AXUIElementGetPid(current, &pid) == .success, pid == owner else {
                throw ScribeContextError.targetChanged
            }
            visited.append(current)
            identifiers.append(try copyStringAttribute(kAXIdentifierAttribute as CFString, from: current))
            guard !CFEqual(current, application), depth + 1 < TargetRecognitionSignature.maximumDepth,
                  let parent = try optionalAttribute(kAXParentAttribute as CFString, from: current) else { break }
            guard CFGetTypeID(parent) == AXUIElementGetTypeID() else {
                throw ScribeContextError.targetChanged
            }
            current = unsafeDowncast(parent, to: AXUIElement.self)
        }
        return identifiers
    }

    private func copyElementAttribute(
        _ attribute: CFString,
        from element: AXUIElement
    ) throws -> AXUIElement {
        var value: CFTypeRef?
        guard AXUIElementCopyAttributeValue(element, attribute, &value) == .success,
              let value, CFGetTypeID(value) == AXUIElementGetTypeID() else {
            throw ScribeContextError.noFocusedTarget
        }
        return unsafeDowncast(value, to: AXUIElement.self)
    }

    private func optionalAttribute(_ attribute: CFString, from element: AXUIElement) throws -> CFTypeRef? {
        var value: CFTypeRef?
        switch AXUIElementCopyAttributeValue(element, attribute, &value) {
        case .attributeUnsupported, .noValue: return nil
        case .success:
            guard let value else { throw ScribeContextError.targetChanged }
            return value
        case .apiDisabled: throw ScribeContextError.accessibilityDenied
        default: throw ScribeContextError.targetChanged
        }
    }

    private func copyStringAttribute(_ attribute: CFString, from element: AXUIElement) throws -> String? {
        guard let value = try optionalAttribute(attribute, from: element) else { return nil }
        guard let string = value as? String else { throw ScribeContextError.targetChanged }
        return string
    }

    private func readWindowFrame(_ window: AXUIElement) -> CGRect? {
        var positionValue: CFTypeRef?
        var sizeValue: CFTypeRef?
        guard AXUIElementCopyAttributeValue(window, kAXPositionAttribute as CFString,
                                            &positionValue) == .success,
              AXUIElementCopyAttributeValue(window, kAXSizeAttribute as CFString,
                                            &sizeValue) == .success,
              let positionValue, let sizeValue,
              CFGetTypeID(positionValue) == AXValueGetTypeID(),
              CFGetTypeID(sizeValue) == AXValueGetTypeID() else { return nil }
        let position = unsafeBitCast(positionValue, to: AXValue.self)
        let size = unsafeBitCast(sizeValue, to: AXValue.self)
        var origin = CGPoint.zero
        var dimensions = CGSize.zero
        guard AXValueGetValue(position, .cgPoint, &origin),
              AXValueGetValue(size, .cgSize, &dimensions),
              origin.x.isFinite, origin.y.isFinite,
              dimensions.width.isFinite, dimensions.height.isFinite,
              dimensions.width > 0, dimensions.height > 0 else { return nil }
        return CGRect(origin: origin, size: dimensions)
    }
}
