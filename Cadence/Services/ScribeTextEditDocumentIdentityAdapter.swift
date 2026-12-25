import AppKit
import ApplicationServices
import CryptoKit
import Darwin
import Foundation
import OSLog

private let scribeTextEditIdentityLogger = Logger(
    subsystem: Bundle.main.bundleIdentifier ?? "Cadence", category: "ScribeTextEditIdentity"
)

/// The document identifier is a digest of a saved regular file's canonical
/// path, device, inode, and creation time. No path or document content leaves
/// this adapter. It is still metadata, not an encrypted secret.
struct ScribeTextEditDocumentObservation: Equatable, Sendable {
    let process: ApplicationProcessIdentity
    let windowIncarnation: UUID
    let navigationRevision: UUID
    let documentID: ScribeConversationStableID
}

/// A saved-document identity can originate only from TextEdit's focused editor,
/// never from search, navigation, or an unrelated window in the same process.
struct ScribeTextEditSurfaceSignature: Equatable, Sendable {
    let focusedRole: String?
    let editorBelongsToProcess: Bool
    let windowBelongsToProcess: Bool
    let editorWindowIsFocused: Bool

    var permitsDocumentIdentity: Bool {
        focusedRole == "AXTextArea"
            && editorBelongsToProcess
            && windowBelongsToProcess
            && editorWindowIsFocused
    }
}

/// A TextEdit window can continue displaying the old document after another
/// process replaces its file at the same path. Once its observed file identity
/// changes, the window cannot be rebound to that replacement's memory scope.
@MainActor
final class ScribeTextEditWindowIdentityFence {
    let documentID: ScribeConversationStableID
    let navigationRevision = UUID()
    private(set) var invalidated = false

    init(documentID: ScribeConversationStableID) {
        self.documentID = documentID
    }

    func accepts(_ currentDocument: ScribeConversationStableID?) -> Bool {
        guard !invalidated, let currentDocument else { return false }
        guard currentDocument == documentID else {
            invalidated = true
            return false
        }
        return true
    }
}

@MainActor
protocol ScribeTextEditDocumentIdentityReading {
    func capture(process: ApplicationProcessIdentity) -> ScribeTextEditDocumentObservation?
    func refresh(for binding: ScribeConversationActionBinding) -> ScribeTextEditDocumentObservation?
    func isSelectedInHost(_ binding: ScribeConversationActionBinding) -> Bool
}

extension ScribeTextEditDocumentIdentityReading {
    func isSelectedInHost(_ binding: ScribeConversationActionBinding) -> Bool {
        guard let current = capture(process: binding.process) else { return false }
        return current.process == binding.process && current.windowIncarnation == binding.windowIncarnation
            && current.navigationRevision == binding.navigationRevision
    }
}

/// A first native document integration. The app does not register it by
/// default; a caller must explicitly capture a binding before resolution.
/// Neither a title nor an unsaved document can establish a memory scope.
@MainActor
final class ScribeTextEditDocumentIdentityAdapter: ScribeConversationBindingCapturing, ScribeHostDocumentSelectionChecking {
    static let bundleIdentifier = ComposeTextEditApplicationIdentity.bundleIdentifier
    static let bundleURL = ComposeTextEditApplicationIdentity.bundleURL
    static let adapterID = ScribeConversationStableID(rawValue: "textedit-saved-document-v1")!

    static let preferenceRegistration = ScribeConversationAdapterRegistration(
        adapterID: adapterID,
        schemaVersion: 1,
        source: .nativeIntegration,
        hostBundleIdentifier: bundleIdentifier,
        applicationID: ScribeConversationStableID(rawValue: bundleIdentifier)!
    )
    let registration = preferenceRegistration

    private let reader: any ScribeTextEditDocumentIdentityReading
    private let localUserID: UInt32

    init(
        reader: (any ScribeTextEditDocumentIdentityReading)? = nil,
        localUserID: UInt32 = getuid()
    ) {
        self.reader = reader ?? SystemScribeTextEditDocumentIdentityReader()
        self.localUserID = localUserID
    }

    func captureBinding(actionID: UUID, process: ApplicationProcessIdentity) -> ScribeConversationActionBinding? {
        guard process.bundleIdentifier == Self.bundleIdentifier,
              process.bundleURL == Self.bundleURL,
              let observation = reader.capture(process: process),
              observation.process == process else { return nil }
        return ScribeConversationActionBinding(
            actionID: actionID, process: process,
            windowIncarnation: observation.windowIncarnation,
            tabIncarnation: nil,
            navigationRevision: observation.navigationRevision
        )
    }

    func isSelectedInHost(_ binding: ScribeConversationActionBinding) -> Bool {
        reader.isSelectedInHost(binding)
    }

    func evidence(for binding: ScribeConversationActionBinding) -> ScribeConversationIdentityEvidence? {
        guard binding.process.bundleIdentifier == Self.bundleIdentifier,
              binding.process.bundleURL == Self.bundleURL,
              binding.tabIncarnation == nil,
              let window = binding.windowIncarnation,
              let observation = reader.refresh(for: binding),
              observation.process == binding.process,
              observation.windowIncarnation == window,
              observation.navigationRevision == binding.navigationRevision,
              let account = ScribeConversationStableID(rawValue: "macos-uid-\(localUserID)") else {
            return nil
        }
        return .init(
            adapterID: registration.adapterID,
            schemaVersion: registration.schemaVersion,
            source: .nativeIntegration,
            binding: binding,
            confidence: .verifiedStableIdentifiers,
            privacyState: .regular,
            applicationID: registration.applicationID,
            accountID: account,
            workspaceID: .notApplicable,
            projectID: .notApplicable,
            conversationID: observation.documentID
        )
    }
}

/// Reads only Accessibility identity metadata. This source is instantiated
/// only when the adapter is explicitly used; it performs no background scan.
/// A pinned AX window is re-read on every identity check, so a navigation or
/// replacement file cannot reuse an earlier action's authority.
@MainActor
final class SystemScribeTextEditDocumentIdentityReader: ScribeTextEditDocumentIdentityReading {
    private struct WindowState {
        let process: ApplicationProcessIdentity
        let owner: NSRunningApplication
        let window: AXUIElement
        let editor: AXUIElement
        let incarnation: UUID
        let identityFence: ScribeTextEditWindowIdentityFence
    }

    private var windows: [WindowState] = []
    private let maximumWindows = 16
    private var retirementCursor = 0
    private let messageTimeout: Float = 0.025

    func capture(process: ApplicationProcessIdentity) -> ScribeTextEditDocumentObservation? {
        guard process.bundleIdentifier == ScribeTextEditDocumentIdentityAdapter.bundleIdentifier,
              let owner = verifiedApplication(process, requiresActive: true), AXIsProcessTrusted() else { return nil }
        let application = AXUIElementCreateApplication(process.processIdentifier)
        guard let editor = element(kAXFocusedUIElementAttribute as CFString, from: application),
              let window = element(kAXWindowAttribute as CFString, from: editor),
              let focusedWindow = element(kAXFocusedWindowAttribute as CFString, from: application),
              ScribeTextEditSurfaceSignature(
                  focusedRole: string(kAXRoleAttribute as CFString, from: editor),
                  editorBelongsToProcess: belongsToProcess(editor, process),
                  windowBelongsToProcess: belongsToProcess(window, process),
                  editorWindowIsFocused: CFEqual(window, focusedWindow)
              ).permitsDocumentIdentity else { return nil }

        // A transient inability to inspect a running process is not proof
        // of termination. Keep its replacement-file fences intact.
        windows.removeAll {
            $0.owner.isTerminated ||
                ($0.process.processIdentifier == process.processIdentifier && $0.process.launchDate != process.launchDate)
        }
        if let index = windows.firstIndex(where: {
            $0.process.processIdentifier == process.processIdentifier && CFEqual($0.window, window)
        }) {
            guard windows[index].identityFence.accepts(documentID(window: window, editor: editor)) else {
                return nil
            }
            let previous = windows[index]
            if previous.process != process || !CFEqual(previous.editor, editor) {
                // A new editor in the same window needs its own binding.
                // Never retarget a previous action's evidence in place.
                windows[index] = WindowState(process: process, owner: owner, window: window, editor: editor,
                    incarnation: UUID(), identityFence: previous.identityFence)
            }
            return observation(windows[index])
        }
        guard let documentID = documentID(window: window, editor: editor) else { return nil }
        // Eviction by age can make an invalidated, still-open window look
        // new. Absence from AXWindows alone is inconclusive (tabs, Spaces).
        if windows.count >= maximumWindows {
            guard retireInvalidWindow(in: process, application: application) else { return nil }
        }
        let state = WindowState(process: process, owner: owner, window: window, editor: editor,
                                incarnation: UUID(), identityFence: .init(documentID: documentID))
        windows.append(state)
        return observation(state)
    }

    /// Keep capacity checks off the usual capture path. At capacity, skip
    /// known-open windows and stop probing after one messaging interval.
    private func retireInvalidWindow(in process: ApplicationProcessIdentity, application: AXUIElement) -> Bool {
        let deadline = ContinuousClock.now.advanced(by: .milliseconds(25))
        guard let open = attribute(kAXWindowsAttribute as CFString, from: application) as? [AXUIElement],
              open.count <= 128 else { return false }
        for _ in windows.indices {
            guard ContinuousClock.now < deadline else { break }
            let index = retirementCursor % windows.count
            retirementCursor = (index + 1) % windows.count
            let candidate = windows[index]
            if candidate.process.processIdentifier == process.processIdentifier,
               open.contains(where: { CFEqual($0, candidate.window) }) { continue }
            let status = AXUIElementSetMessagingTimeout(candidate.window, messageTimeout)
            var role: CFTypeRef?
            let result = status == .success
                ? AXUIElementCopyAttributeValue(candidate.window, kAXRoleAttribute as CFString, &role)
                : status
            guard result == .invalidUIElement else { continue }
            windows.remove(at: index)
            return true
        }
        return false
    }

    func refresh(for binding: ScribeConversationActionBinding) -> ScribeTextEditDocumentObservation? {
        guard let incarnation = binding.windowIncarnation,
              binding.tabIncarnation == nil,
              let state = windows.first(where: { $0.incarnation == incarnation && $0.process == binding.process }),
              verifiedApplication(state.process, requiresActive: false) != nil, AXIsProcessTrusted(),
              windowIsStillOpen(state.window, in: state.process),
              belongsToProcess(state.window, state.process),
              belongsToProcess(state.editor, state.process),
              string(kAXRoleAttribute as CFString, from: state.editor) == "AXTextArea",
              let editorWindow = element(kAXWindowAttribute as CFString, from: state.editor),
              CFEqual(editorWindow, state.window),
              state.identityFence.accepts(documentID(window: state.window, editor: state.editor)) else { return nil }
        return observation(state)
    }

    // Query TextEdit's own selection even when a Cadence review control
    // is frontmost. Never activate the host or read document text.
    func isSelectedInHost(_ binding: ScribeConversationActionBinding) -> Bool {
        guard let state = windows.first(where: { $0.incarnation == binding.windowIncarnation }),
              state.process == binding.process, !state.identityFence.invalidated,
              state.identityFence.navigationRevision == binding.navigationRevision else { return false }
        let application = AXUIElementCreateApplication(state.process.processIdentifier)
        guard let window = element(kAXFocusedWindowAttribute as CFString, from: application),
              CFEqual(window, state.window),
              let editor = element(kAXFocusedUIElementAttribute as CFString, from: application),
              CFEqual(editor, state.editor) else { return false }
        return true
    }

    private func observation(_ state: WindowState) -> ScribeTextEditDocumentObservation {
        .init(process: state.process, windowIncarnation: state.incarnation,
              navigationRevision: state.identityFence.navigationRevision,
              documentID: state.identityFence.documentID)
    }

    private func verifiedApplication(_ process: ApplicationProcessIdentity, requiresActive: Bool) -> NSRunningApplication? {
        guard let launchDate = process.launchDate,
              process.bundleURL == ScribeTextEditDocumentIdentityAdapter.bundleURL,
              let app = NSRunningApplication(processIdentifier: process.processIdentifier),
              !app.isTerminated,
              !requiresActive || app.isActive,
              app.bundleIdentifier == process.bundleIdentifier,
              app.bundleURL?.standardizedFileURL.resolvingSymlinksInPath() == process.bundleURL,
              app.launchDate == launchDate else { return nil }
        return app
    }

    private func belongsToProcess(_ element: AXUIElement, _ process: ApplicationProcessIdentity) -> Bool {
        var pid: pid_t = 0
        return AXUIElementGetPid(element, &pid) == .success && pid == process.processIdentifier
    }

    private func windowIsStillOpen(_ window: AXUIElement, in process: ApplicationProcessIdentity) -> Bool {
        let application = AXUIElementCreateApplication(process.processIdentifier)
        guard let openWindows = attribute(kAXWindowsAttribute as CFString, from: application) as? [AXUIElement],
              openWindows.count <= 128 else { return false }
        return openWindows.contains { CFEqual($0, window) }
    }

    private func element(_ name: CFString, from parent: AXUIElement) -> AXUIElement? {
        guard let value = attribute(name, from: parent), CFGetTypeID(value) == AXUIElementGetTypeID() else { return nil }
        return unsafeDowncast(value, to: AXUIElement.self)
    }

    private func string(_ name: CFString, from element: AXUIElement) -> String? {
        attribute(name, from: element) as? String
    }

    private func attribute(_ name: CFString, from element: AXUIElement) -> CFTypeRef? {
        guard AXUIElementSetMessagingTimeout(element, messageTimeout) == .success else { return nil }
        var value: CFTypeRef?
        guard AXUIElementCopyAttributeValue(element, name, &value) == .success else { return nil }
        return value
    }

    private enum DocumentAttribute {
        case absent
        case value(String)
        case unavailable
    }

    private func documentAttribute(_ element: AXUIElement) -> DocumentAttribute {
        guard AXUIElementSetMessagingTimeout(element, messageTimeout) == .success else { return .unavailable }
        var result: CFTypeRef?
        switch AXUIElementCopyAttributeValue(element, kAXDocumentAttribute as CFString, &result) {
        case .attributeUnsupported, .noValue: return .absent
        case .success:
            guard let document = result as? String, !document.isEmpty else { return .unavailable }
            return .value(document)
        default: return .unavailable
        }
    }

    private func documentID(window: AXUIElement, editor: AXUIElement) -> ScribeConversationStableID? {
        // An unsupported attribute can be omitted. A timeout, denial or
        // malformed response cannot be treated as corroborating evidence.
        switch (documentAttribute(window), documentAttribute(editor)) {
        case let (.value(document), .absent), let (.absent, .value(document)):
            return Self.stableDocumentID(documentURLString: document)
        case let (.value(first), .value(second)):
            guard let identity = Self.stableDocumentID(documentURLString: first) else { return nil }
            if first.utf8.elementsEqual(second.utf8) { return identity }
            guard Self.stableDocumentID(documentURLString: second) == identity else { return nil }
            return identity
        default: return nil
        }
    }

    static func stableDocumentID(documentURLString: String) -> ScribeConversationStableID? {
        guard documentURLString.utf8.count <= 4_096,
              let url = URL(string: documentURLString), url.isFileURL,
              url.query == nil, url.fragment == nil, url.user == nil, url.password == nil, url.port == nil,
              url.host == nil || url.host == "localhost",
              url.path.hasPrefix("/"), !url.path.hasPrefix("//"), !url.path.utf8.contains(0),
              !documentURLString.lowercased().contains("%00"),
              !documentURLString.lowercased().contains("%2f") else { return nil }
        let file = url.standardizedFileURL.resolvingSymlinksInPath()
        // A file can still expose its inode and birth time after read access
        // has been withdrawn. Metadata alone cannot renew a memory binding.
        // Check permission without opening or downloading the document.
        guard !file.hasDirectoryPath,
              let attributes = try? FileManager.default.attributesOfItem(atPath: file.path),
              attributes[.type] as? FileAttributeType == .typeRegular,
              FileManager.default.isReadableFile(atPath: file.path),
              let device = attributes[.systemNumber] as? NSNumber,
              let inode = attributes[.systemFileNumber] as? NSNumber,
              let created = attributes[.creationDate] as? Date else { return nil }
        let components = [
            "textedit-file-v1", file.path, device.stringValue, inode.stringValue,
            String(created.timeIntervalSinceReferenceDate.bitPattern)
        ]
        var bytes = Data()
        for component in components {
            let value = Data(component.utf8)
            bytes.append(contentsOf: "\(value.count):".utf8)
            bytes.append(value)
        }
        let digest = SHA256.hash(data: bytes).map { String(format: "%02x", $0) }.joined()
        return ScribeConversationStableID(rawValue: digest)
    }
}
