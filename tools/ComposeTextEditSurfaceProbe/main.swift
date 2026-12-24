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
@main
struct ComposeTextEditSurfaceProbe {
    private static let applicationURL = URL(fileURLWithPath: "/System/Applications/TextEdit.app")
        .standardizedFileURL.resolvingSymlinksInPath()
    private static let initialText = "SYNTHETIC TextEdit document for Cadence insertion verification.\n"
    private static let insertedText = "Nila, Friday is tentative."
    private static let replacementText = "SYNTHETIC revised."
    @MainActor private static var readbackDiagnostic = "none"

    private enum Failure: String, Error {
        case documentSwitch, heldDraft, wrongDocument, recoveryFailed, firstBinding, secondBinding, returnBinding, missingFact
        case blockedDesktop, accessibilityDenied, invalidFixture, wrongApplication
        case noFocusedEditor, cannotSetCaret, identityRejected
        case insertionRejected, selectedCaptureRejected, selectedReplacementRejected
        case insertionReadbackMismatch, replacementReadbackMismatch
    }

    @MainActor
    static func main() async {
        guard CommandLine.arguments.count == 2 else {
            print("status=invalid_arguments")
            exit(2)
        }
        do {
            try await run(documentURL: URL(fileURLWithPath: CommandLine.arguments[1]))
            print("status=passed identity=true insertion=true exact_readback=true selection=true exact_replacement=true recovery=true")
        } catch let failure as Failure {
            print("status=failed reason=\(failure.rawValue) readback=\(readbackDiagnostic)")
            exit(1)
        } catch let error as ScribeContextError {
            print("status=failed reason=\(error.rawValue)")
            exit(1)
        } catch {
            print("status=failed reason=platform category=\(type(of: error))")
            exit(1)
        }
    }

    @MainActor
    private static func run(documentURL: URL) async throws {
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
        let configuration = NSWorkspace.OpenConfiguration()
        configuration.createsNewApplicationInstance = true
        configuration.activates = true
        let app = try await NSWorkspace.shared.open(
            [document, sibling], withApplicationAt: applicationURL, configuration: configuration
        )
        defer { app.terminate() }
        guard app.bundleIdentifier == ScribeTextEditDocumentIdentityAdapter.bundleIdentifier,
              app.bundleURL?.standardizedFileURL.resolvingSymlinksInPath() == applicationURL else {
            throw Failure.wrongApplication
        }

        let (editor, otherEditor) = try await verifyRecovery(app: app, original: document, sibling: sibling)
        // A successful event post is only an attempt. TextEdit's own AX value
        // must reach the exact synthetic result and remain so after settling.
        try await waitForExactText(
            initialText + insertedText, in: editor, failure: .insertionReadbackMismatch
        )

        var selected = CFRange(location: initialText.utf16.count, length: insertedText.utf16.count)
        guard let selectedRange = AXValueCreate(.cfRange, &selected),
              AXUIElementSetAttributeValue(
                  editor, kAXSelectedTextRangeAttribute as CFString, selectedRange
              ) == .success else { throw Failure.cannotSetCaret }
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
              source.selectedText == insertedText,
              await controller.revalidateSelection(source) == .current else {
            throw Failure.selectedCaptureRejected
        }
        guard try await selectedService.insert(
            replacementText, for: selectedCapture,
            selectedTextPreflight: {
                await controller.revalidateSelection(source) == .current
            }
        ) else { throw Failure.selectedReplacementRejected }
        try await waitForExactText(
            initialText + replacementText, in: editor, failure: .replacementReadbackMismatch
        )
        guard text(kAXValueAttribute as CFString, from: otherEditor) == initialText else {
            throw Failure.wrongDocument
        }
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
              runtime.holdIfInterrupted(draft, capture: first) else { throw Failure.heldDraft }
        runtime.clear(actionID: action)
        service.clear(first)
        action = UUID()
        let second = try await bind(sibling, failure: .secondBinding)
        guard runtime.recover(actionID: action, capture: second) == nil,
              try runtime.inspect(actionID: action, capture: second).isEmpty else { throw Failure.wrongDocument }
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
        guard try service.verifyTarget(for: returned),
              try await service.insert(recovered.text, for: returned, selectedTextPreflight: {
                  (try? runtime.draftFacts(
                      for: request.spokenTranscript, actionID: action, capture: returned, destination: .legacyLocal
                  )) == recovered.facts
              }) else { throw Failure.insertionRejected }
        return (editor, otherEditor)
    }

    @MainActor
    private static func waitForExactText(
        _ expected: String, in editor: AXUIElement, failure: Failure
    ) async throws {
        for _ in 0..<80 {
            if text(kAXValueAttribute as CFString, from: editor) == expected {
                try await Task.sleep(for: .milliseconds(150))
                guard text(kAXValueAttribute as CFString, from: editor) == expected else {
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
            } else if expected.hasPrefix(observed) {
                readbackDiagnostic = "partialPrefix"
            } else if observed.hasPrefix(expected) {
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
    private static func waitForOwnedEditor(
        app: NSRunningApplication, document: URL
    ) async throws -> AXUIElement {
        let application = AXUIElementCreateApplication(app.processIdentifier)
        // Opening two windows creates transient focus changes. Wait for a
        // stable editor before starting an action, never retry a failed check.
        var stableEditor: AXUIElement?
        for _ in 0..<100 {
            if !app.isActive { _ = app.activate() }
            var windows: CFTypeRef?
            if stableEditor == nil, AXUIElementCopyAttributeValue(application, kAXWindowsAttribute as CFString, &windows) == .success,
               let owned = windows as? [AXUIElement],
               let target = owned.first(where: { window in
                   text(kAXDocumentAttribute as CFString, from: window).flatMap(URL.init(string:))?
                       .standardizedFileURL.resolvingSymlinksInPath() == document
               }) {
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

    private static func element(_ name: CFString, from parent: AXUIElement) -> AXUIElement? {
        var value: CFTypeRef?
        guard AXUIElementCopyAttributeValue(parent, name, &value) == .success,
              let value, CFGetTypeID(value) == AXUIElementGetTypeID() else { return nil }
        return unsafeDowncast(value, to: AXUIElement.self)
    }

    private static func text(_ name: CFString, from element: AXUIElement) -> String? {
        var value: CFTypeRef?
        guard AXUIElementCopyAttributeValue(element, name, &value) == .success else { return nil }
        return value as? String
    }
}

/// One disposable domain per process. Never read or alter the user's Keychain.
private final class EphemeralProbeKey: ScribePersistentMemorySecurityBackend, @unchecked Sendable {
    private let lock = NSLock()
    private var item: Data?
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
